// Driver '76 customizable PC keyboard/mouse bindings loaded from [Keyboard] in
// PSPNative.ini. Defaults:
//   WASD steer/move and gas/brake, Space = Handbrake (Circle, separated from Horn),
//   H = Horn (dedicated BUTTON_LEFT_THUMB), F = Enter/Exit (Triangle), R = Reload
//   (Square), LMB = Fire (R), RMB = Aim/Lock-On (L), C / MMB = Look Behind,
//   V = Thrill Cam, Q / X / Wheel = Target/Weapon/Track, M / Tab = Map, Esc = Pause.
// Mouse movement and gamepad right stick drive on-foot camera look natively.
static std::atomic<bool> g_d76_horn_down{false};
static std::atomic<bool> g_d76_veh_reload_down{false};
static std::atomic<std::int64_t> g_d76_wheel_left_until_ms{0};
static std::atomic<std::int64_t> g_d76_wheel_right_until_ms{0};

inline void d76_on_mouse_wheel(int delta) noexcept {
    const std::int64_t until = d76_steady_ms() + 120;
    if (delta > 0) g_d76_wheel_left_until_ms.store(until, std::memory_order_relaxed);
    else if (delta < 0) g_d76_wheel_right_until_ms.store(until, std::memory_order_relaxed);
}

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

inline void d76_apply_keyboard_bindings(HostInputState &input, bool &horn_down, bool &veh_reload_down) {
    const auto &kb = d76_key_bindings();
    auto is_down = [](int vk) noexcept -> bool {
        return vk > 0 && (GetAsyncKeyState(vk) & 0x8000) != 0;
    };
    auto pressed = [&](d76::KeyAction a) -> bool {
        return is_down(kb[a]);
    };

    const std::int64_t now_ms = d76_steady_ms();
    const bool in_vehicle = (d76_controls_overlay_context() == 2);
    const bool fire_down = pressed(d76::KeyAction::Fire);
    const bool aim_down = pressed(d76::KeyAction::Aim);
    const bool reload_down = pressed(d76::KeyAction::Reload);
    const bool hb_down = pressed(d76::KeyAction::Handbrake);
    const bool car_down = pressed(d76::KeyAction::EnterExit);
    const bool fwd_down = pressed(d76::KeyAction::MoveForward);
    const bool back_down = pressed(d76::KeyAction::MoveBack);

    static std::int64_t s_veh_fire_lock_until_ms = 0;

    if (hb_down)                             input.buttons |= kPspCircle;
    if (pressed(d76::KeyAction::Horn))       horn_down = true;
    if (car_down)                            input.buttons |= kPspTriangle;
    if (reload_down) {
        if (in_vehicle) veh_reload_down = true; // Dedicated Vehicle_Reload (does not brake!)
        else            input.buttons |= kPspSquare;
    }
    if (fire_down) {
        input.buttons |= kPspRTrigger;
        if (in_vehicle) {
            // Auto-engage Vehicle_LockOn when firing from a vehicle so LMB alone
            // leans out, locks onto targets, and holds lock during burst clicks.
            input.buttons |= kPspLTrigger;
            s_veh_fire_lock_until_ms = now_ms + 350;
        }
    } else if (in_vehicle && now_ms < s_veh_fire_lock_until_ms) {
        input.buttons |= kPspLTrigger;
    }
    if (aim_down)                            input.buttons |= kPspLTrigger;
    if (pressed(d76::KeyAction::LookBack))   input.buttons |= kPspDown;
    if (pressed(d76::KeyAction::ThrillCam))  input.buttons |= kPspUp;
    if (pressed(d76::KeyAction::PrevTarget) || now_ms < g_d76_wheel_left_until_ms.load(std::memory_order_relaxed))
        input.buttons |= kPspLeft;
    if (pressed(d76::KeyAction::SwapWeapon) || now_ms < g_d76_wheel_right_until_ms.load(std::memory_order_relaxed))
        input.buttons |= kPspRight;
    if (pressed(d76::KeyAction::Map))        input.buttons |= kPspSelect;
    if (pressed(d76::KeyAction::Pause))      input.buttons |= kPspStart;

    const bool combat_now = fire_down || aim_down || (in_vehicle && now_ms < s_veh_fire_lock_until_ms);
    std::uint32_t live_mask = 0u;
    if (fwd_down)    live_mask |= (1u << 0u);
    if (back_down)   live_mask |= (1u << 1u);
    if (hb_down)     live_mask |= (1u << 2u);
    if (fire_down)   live_mask |= (1u << 3u);
    if (aim_down)    live_mask |= (1u << 4u);
    if (reload_down) live_mask |= (1u << 5u);
    if (car_down)    live_mask |= (1u << 6u);
    if (horn_down)   live_mask |= (1u << 7u);
    d76_note_live_input(combat_now, live_mask);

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
