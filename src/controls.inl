// Driver '76 customizable PC keyboard/mouse bindings loaded from [Keyboard] in
// PSPNative.ini. Defaults:
//   WASD steer/move and gas/brake, Space = Handbrake (Circle, separated from Horn),
//   H = Horn (dedicated BUTTON_LEFT_THUMB), F = Enter/Exit (Triangle), R = Reload
//   (Square), LMB = Fire (R), RMB = Aim/Lock-On (L), C / MMB = Look Behind,
//   V = Thrill Cam, Q / X / Wheel = Target/Weapon/Track, M / Tab = Map, Esc = Pause.
// Mouse movement and gamepad right stick drive on-foot camera look natively.
static std::atomic<bool> g_d76_horn_down{false};

inline const d76::KeyBindings &d76_key_bindings() {
    static const d76::KeyBindings bindings = [] {
        d76::KeyBindings kb = d76::default_key_bindings();
        const auto &cfg = vcs_configuration();
        if (!cfg.source_path.empty()) {
            d76::load_keyboard_section(cfg.source_path, kb);
        } else if (!cfg.executable_directory.empty()) {
            d76::load_keyboard_section(cfg.executable_directory / "PSPNative.ini", kb);
        }
        return kb;
    }();
    return bindings;
}

inline void d76_apply_keyboard_bindings(HostInputState &input, bool &horn_down) {
    const auto &kb = d76_key_bindings();
    auto is_down = [](int vk) noexcept -> bool {
        return vk > 0 && (GetAsyncKeyState(vk) & 0x8000) != 0;
    };
    auto pressed = [&](d76::KeyAction a) -> bool {
        return is_down(kb[a]);
    };

    if (pressed(d76::KeyAction::Handbrake))  input.buttons |= kPspCircle;
    if (pressed(d76::KeyAction::Horn))       horn_down = true;
    if (pressed(d76::KeyAction::EnterExit))  input.buttons |= kPspTriangle;
    if (pressed(d76::KeyAction::Reload))     input.buttons |= kPspSquare;
    if (pressed(d76::KeyAction::Fire))       input.buttons |= kPspRTrigger;
    if (pressed(d76::KeyAction::Aim))        input.buttons |= kPspLTrigger;
    if (pressed(d76::KeyAction::LookBack))   input.buttons |= kPspDown;
    if (pressed(d76::KeyAction::ThrillCam))  input.buttons |= kPspUp;
    if (pressed(d76::KeyAction::PrevTarget)) input.buttons |= kPspLeft;
    if (pressed(d76::KeyAction::SwapWeapon)) input.buttons |= kPspRight;
    if (pressed(d76::KeyAction::Map))        input.buttons |= kPspSelect;
    if (pressed(d76::KeyAction::Pause))      input.buttons |= kPspStart;

    // Secondary menu & convenience bindings (skipped if the user bound that key elsewhere).
    auto fallback = [&](int vk, std::uint32_t btn) {
        if (!d76::key_bindings_contains(kb, vk) && is_down(vk)) input.buttons |= btn;
    };
    fallback(VK_RETURN,  kPspCross);
    fallback(VK_BACK,    kPspCircle);
    fallback(VK_TAB,     kPspSelect);
    fallback(VK_MBUTTON, kPspDown);
    fallback(VK_UP,      kPspUp);
    fallback(VK_DOWN,    kPspDown);
    fallback(VK_LEFT,    kPspLeft);
    fallback(VK_RIGHT,   kPspRight);
}

constexpr KeyBinding kKeyBindings[] = {{0, 0}};
constexpr KeyBinding kMouseBindings[] = {{0, 0}};
