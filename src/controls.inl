// Driver '76 customizable PC keyboard/mouse bindings loaded from [Keyboard] in
// PSPNative.ini. Defaults:
//   WASD steer/move and gas/brake, Space = Handbrake (Circle, separated from Horn),
//   H = Horn (dedicated BUTTON_LEFT_THUMB), F = Enter/Exit (Triangle), R = Reload
//   (Square), LMB = Fire (R), RMB = Aim/Lock-On (L), C / MMB = Look Behind,
//   V = Thrill Cam, Q / X / Wheel = Target/Weapon/Track, M / Tab = Map, Esc = Pause.
// Mouse movement and gamepad right stick drive on-foot camera look natively.
static std::atomic<bool> g_d76_horn_down{false};
static std::atomic<bool> g_d76_veh_reload_down{false};
static std::atomic<bool> g_d76_pad_is_sony{false};
static std::atomic<std::int64_t> g_d76_wheel_left_until_ms{0};
static std::atomic<std::int64_t> g_d76_wheel_right_until_ms{0};

inline void d76_on_mouse_wheel(int delta) noexcept {
    const std::int64_t until = d76_steady_ms() + 120;
    if (delta > 0) g_d76_wheel_left_until_ms.store(until, std::memory_order_relaxed);
    else if (delta < 0) g_d76_wheel_right_until_ms.store(until, std::memory_order_relaxed);
    d76_notify_prompt_device(0u);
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

struct D76GamepadConfig {
    d76::GamepadBindings bindings{};
    int deadzone_pct = 24;
};

inline const D76GamepadConfig &d76_gamepad_config() {
    static const D76GamepadConfig gcfg = [] {
        const auto &cfg = vcs_configuration();
        D76GamepadConfig out{};
        out.bindings = d76::default_gamepad_bindings(cfg.controls.modern_control_scheme);
        out.deadzone_pct = 24;
        if (!cfg.source_path.empty()) {
            d76::load_gamepad_section(cfg.source_path, out.bindings, &out.deadzone_pct);
        } else if (!cfg.executable_directory.empty()) {
            d76::load_gamepad_section(cfg.executable_directory / "PSPNative.ini", out.bindings, &out.deadzone_pct);
        }
        return out;
    }();
    return gcfg;
}

inline void d76_apply_gamepad_bindings(HostInputState &input, std::uint16_t buttons, std::uint8_t lt, std::uint8_t rt,
                                       bool driving, bool &horn_down, bool &veh_reload_down) {
    const auto &gp = d76_gamepad_config().bindings;
    const bool in_vehicle = driving || (d76_controls_overlay_context() == 2);
    auto down = [&](d76::PadAction a) noexcept -> bool {
        return d76::pad_button_pressed(gp[a], buttons, lt, rt);
    };

    const bool accel = down(d76::PadAction::Accelerate);
    const bool brake = down(d76::PadAction::Brake);
    const bool reload = down(d76::PadAction::Reload);
    const bool hb = down(d76::PadAction::Handbrake);
    const bool car = down(d76::PadAction::EnterExit);
    const bool fire = down(d76::PadAction::Fire);
    const bool aim = down(d76::PadAction::Aim);

    if (accel) {
        input.buttons |= kPspCross;
        if (in_vehicle) input.accelerate = true;
    }
    if (brake) {
        input.buttons |= kPspSquare;
        if (in_vehicle) input.brake = true;
    }
    if (hb)                               input.buttons |= kPspCircle;
    if (car)                              input.buttons |= kPspTriangle;
    if (fire)                             input.buttons |= kPspRTrigger;
    if (aim)                              input.buttons |= kPspLTrigger;
    const bool default_horn_chord = gp[d76::PadAction::Horn] == d76::PadButton::LS &&
        gp[d76::PadAction::Handbrake] == d76::PadButton::B &&
        (gp[d76::PadAction::Accelerate] == d76::PadButton::A || !d76::gamepad_bindings_contains(gp, d76::PadButton::A));
    if (down(d76::PadAction::Horn) || (default_horn_chord &&
        d76::pad_button_pressed(d76::PadButton::A, buttons, lt, rt) &&
        d76::pad_button_pressed(d76::PadButton::B, buttons, lt, rt))) {
        horn_down = true;
    }
    if (reload) {
        if (in_vehicle) veh_reload_down = true;
        else            input.buttons |= kPspSquare;
    }
    if (down(d76::PadAction::ThrillCam))  input.buttons |= kPspUp;
    if (down(d76::PadAction::LookBack))   input.buttons |= kPspDown;
    if (down(d76::PadAction::PrevTarget)) input.buttons |= kPspLeft;
    if (down(d76::PadAction::SwapWeapon)) input.buttons |= kPspRight;
    if (down(d76::PadAction::Map))        input.buttons |= kPspSelect;
    if (down(d76::PadAction::Pause))      input.buttons |= kPspStart;

    if (buttons != 0u || lt > 64u || rt > 64u) {
        d76_notify_prompt_device(g_d76_pad_is_sony.load(std::memory_order_relaxed) ? 2u : 1u);
        std::uint32_t pad_mask = d76_controls_live_mask();
        if (accel)     pad_mask |= (1u << 0u);
        if (brake)     pad_mask |= (1u << 1u);
        if (hb)        pad_mask |= (1u << 2u);
        if (fire)      pad_mask |= (1u << 3u);
        if (aim)       pad_mask |= (1u << 4u);
        if (reload)    pad_mask |= (1u << 5u);
        if (car)       pad_mask |= (1u << 6u);
        if (horn_down) pad_mask |= (1u << 7u);
        d76_note_live_input(d76_controls_in_combat() || fire || aim, pad_mask);
    }

    // Preserved fallbacks when the physical button is not assigned elsewhere:
    // - Native PSP mode keeps L2/LT = L and R2/RT = R.
    // - Modern Triggers mode keeps A = confirm in menus / on foot and B = back.
    auto fallback = [&](d76::PadButton btn, std::uint32_t psp_btn, bool allow = true) noexcept {
        if (allow && !d76::gamepad_bindings_contains(gp, btn) && d76::pad_button_pressed(btn, buttons, lt, rt)) {
            input.buttons |= psp_btn;
        }
    };
    const bool modern = vcs_configuration().controls.modern_control_scheme;
    fallback(d76::PadButton::LT, kPspLTrigger, !modern && gp[d76::PadAction::Aim] == d76::PadButton::LB);
    fallback(d76::PadButton::RT, kPspRTrigger, !modern && gp[d76::PadAction::Fire] == d76::PadButton::RB);
    fallback(d76::PadButton::A, kPspCross, !in_vehicle && modern && gp[d76::PadAction::Accelerate] == d76::PadButton::RT);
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

    if (live_mask != 0u || input.buttons != 0u ||
        pressed(d76::KeyAction::MoveLeft) || pressed(d76::KeyAction::MoveRight)) {
        d76_notify_prompt_device(0u);
    }
}

constexpr KeyBinding kKeyBindings[] = {{0, 0}};
constexpr KeyBinding kMouseBindings[] = {{0, 0}};
