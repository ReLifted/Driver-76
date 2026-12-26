// Driver '76 native PC mouse & right-stick camera controller.
// Provides direct raw-mouse camera look for:
//   - On-foot third-person camera (CCharacterCamera::Update at L_08A12EAC)
//   - In-vehicle chase & bonnet cameras (CChaseCamera_LookAround at L_08A13F88 / L_08A10690)
// Raw Win32 WM_INPUT deltas are accumulated atomically without the nonlinear
// gamepad stick curve so mouse look feels crisp and 1:1 on PC.

#include <cmath>
#include <fstream>

namespace {

struct D76CameraState {
    std::atomic<std::int32_t> raw_mouse_dx{0};
    std::atomic<std::int32_t> raw_mouse_dy{0};
    std::atomic<float> pad_rx{0.0f};
    std::atomic<float> pad_ry{0.0f};
    std::atomic<bool> vehicle_driving_input{false};
    std::atomic<bool> has_pad_input{false};

    // Context timestamps (milliseconds since epoch) for the contextual PC controls overlay.
    std::atomic<std::int64_t> last_onfoot_ms{0};
    std::atomic<std::int64_t> last_vehicle_ms{0};
    std::atomic<std::int64_t> last_savedata_ms{0};
    std::atomic<std::int64_t> last_combat_ms{0};
    std::atomic<bool> combat_active{false};
    std::atomic<std::uint32_t> live_action_mask{0};
    std::atomic<bool> overlay_user_toggled{false};
    std::atomic<bool> fps_overlay_user_toggled{false};
    // Active prompt device (0 = Keyboard+Mouse, 1 = Xbox/non-Sony, 2 = PlayStation/Sony).
    std::atomic<std::uint8_t> prompt_device{0};
    std::atomic<std::uint32_t> prompt_device_gen{1};

    // Live frame performance metrics for the Performance [F3] overlay.
    std::atomic<std::uint64_t> perf_frame_count{0};
    std::atomic<std::uint64_t> perf_interval_ns{0};
    std::atomic<std::uint64_t> perf_cpu_draw_ns{0};
    std::atomic<std::uint64_t> perf_gpu_ns{0};
    std::atomic<std::uint32_t> perf_width{480};
    std::atomic<std::uint32_t> perf_height{272};

    // Accessed on the guest simulation thread inside CChaseCamera / CCharacterCamera.
    float veh_yaw{0.0f};   // radians, [-pi, pi]
    float veh_pitch{0.0f}; // radians, [-0.22, 0.55]
    std::chrono::steady_clock::time_point last_consume{};
    std::chrono::steady_clock::time_point last_veh_move{};
    std::chrono::steady_clock::time_point last_veh_step{};
};

D76CameraState &d76_camera_state() noexcept {
    static D76CameraState s;
    return s;
}

inline std::int64_t d76_steady_ms() noexcept {
    return std::chrono::duration_cast<std::chrono::milliseconds>(
               std::chrono::steady_clock::now().time_since_epoch())
        .count();
}

inline void d76_consume_raw_mouse(float &dx, float &dy, bool &had_stale_gap) noexcept {
    D76CameraState &s = d76_camera_state();
    const std::int32_t rdx = s.raw_mouse_dx.exchange(0, std::memory_order_relaxed);
    const std::int32_t rdy = s.raw_mouse_dy.exchange(0, std::memory_order_relaxed);
    const auto now = std::chrono::steady_clock::now();
    had_stale_gap = (s.last_consume.time_since_epoch().count() == 0) ||
                    (now - s.last_consume > std::chrono::milliseconds(150));
    s.last_consume = now;
    if (had_stale_gap) {
        dx = 0.0f;
        dy = 0.0f;
        return;
    }
    // Guard against huge single-frame spikes (e.g. RDP/DPI transitions).
    dx = static_cast<float>(std::clamp(rdx, -400, 400));
    dy = static_cast<float>(std::clamp(rdy, -400, 400));
}

inline float d76_wrap_pi(float angle) noexcept {
    constexpr float kPi = 3.14159265358979323846f;
    constexpr float kTwoPi = 6.28318530717958647692f;
    while (angle > kPi) angle -= kTwoPi;
    while (angle < -kPi) angle += kTwoPi;
    return angle;
}

inline float d76_wrap_360(float deg) noexcept {
    while (deg >= 360.0f) deg -= 360.0f;
    while (deg < 0.0f) deg += 360.0f;
    return deg;
}

} // namespace

inline void d76_update_cursor_clip(HWND window, bool capture) noexcept {
    if (!capture || window == nullptr) {
        ClipCursor(nullptr);
        return;
    }
    RECT client{};
    if (!GetClientRect(window, &client)) return;
    if (client.right <= client.left || client.bottom <= client.top) return;
    POINT tl{client.left, client.top};
    POINT br{client.right, client.bottom};
    ClientToScreen(window, &tl);
    ClientToScreen(window, &br);
    RECT screen_rect{tl.x, tl.y, br.x, br.y};
    ClipCursor(&screen_rect);
}

inline void d76_camera_on_raw_mouse(std::int32_t dx, std::int32_t dy, bool focused) noexcept {
    if (!focused) return;
    D76CameraState &s = d76_camera_state();
    s.raw_mouse_dx.fetch_add(dx, std::memory_order_relaxed);
    s.raw_mouse_dy.fetch_add(dy, std::memory_order_relaxed);
    if (std::abs(dx) + std::abs(dy) >= 6) {
        if (s.prompt_device.exchange(0u, std::memory_order_relaxed) != 0u) {
            s.prompt_device_gen.fetch_add(1u, std::memory_order_release);
        }
    }
}

inline void d76_notify_prompt_device(std::uint8_t device) noexcept {
    D76CameraState &s = d76_camera_state();
    if (s.prompt_device.exchange(device, std::memory_order_relaxed) != device) {
        s.prompt_device_gen.fetch_add(1u, std::memory_order_release);
    }
}

std::uint8_t d76_button_prompts_mode() noexcept {
    // 0 = auto, 1 = keyboard, 2 = xbox, 3 = playstation, 4 = original
    static const std::uint8_t mode = []() -> std::uint8_t {
        if (const char *env = std::getenv("DRIVER76_BUTTON_PROMPTS"); env && *env) {
            return static_cast<std::uint8_t>(d76::parse_prompt_mode(env));
        }
        const VcsConfiguration &cfg = vcs_configuration();
        std::filesystem::path ini_path;
        if (cfg.initialized && !cfg.source_path.empty()) {
            ini_path = cfg.source_path;
        } else if (cfg.initialized && !cfg.executable_directory.empty()) {
            ini_path = cfg.executable_directory / "PSPNative.ini";
        }
        if (!ini_path.empty()) {
            std::ifstream in(ini_path);
            std::string line, section;
            while (std::getline(in, line)) {
                while (!line.empty() && std::isspace(static_cast<unsigned char>(line.front()))) line.erase(line.begin());
                while (!line.empty() && std::isspace(static_cast<unsigned char>(line.back()))) line.pop_back();
                if (line.empty() || line[0] == ';' || line[0] == '#') continue;
                if (line.front() == '[' && line.back() == ']') {
                    section = line.substr(1, line.size() - 2);
                    std::transform(section.begin(), section.end(), section.begin(),
                                   [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
                    continue;
                }
                if (section != "controls") continue;
                const auto eq = line.find('=');
                if (eq == std::string::npos) continue;
                std::string k = line.substr(0, eq);
                std::string v = line.substr(eq + 1);
                while (!k.empty() && std::isspace(static_cast<unsigned char>(k.back()))) k.pop_back();
                std::transform(k.begin(), k.end(), k.begin(), [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
                if (k == "buttonprompts" || k == "promptstyle" || k == "iconosbotones") {
                    return static_cast<std::uint8_t>(d76::parse_prompt_mode(v));
                }
            }
        }
        return 0u;
    }();
    return mode;
}

std::uint8_t d76_active_prompt_style() noexcept {
    // Returns 0 = Keyboard+Mouse, 1 = Xbox/non-Sony, 2 = PlayStation/Sony (original PSP icons)
    const std::uint8_t mode = d76_button_prompts_mode();
    if (mode == 1u) return 0u;
    if (mode == 2u) return 1u;
    if (mode == 3u || mode == 4u) return 2u;
    return d76_camera_state().prompt_device.load(std::memory_order_relaxed);
}

std::uint32_t d76_prompt_device_generation() noexcept {
    return d76_camera_state().prompt_device_gen.load(std::memory_order_acquire);
}

inline void d76_camera_on_focus_lost() noexcept {
    D76CameraState &s = d76_camera_state();
    s.raw_mouse_dx.store(0, std::memory_order_relaxed);
    s.raw_mouse_dy.store(0, std::memory_order_relaxed);
}

inline void d76_camera_set_pad_state(float rx, float ry, bool driving_input) noexcept {
    D76CameraState &s = d76_camera_state();
    s.pad_rx.store(std::clamp(rx, -1.0f, 1.0f), std::memory_order_relaxed);
    s.pad_ry.store(std::clamp(ry, -1.0f, 1.0f), std::memory_order_relaxed);
    s.vehicle_driving_input.store(driving_input, std::memory_order_relaxed);
}

void d76_apply_character_camera(float &target_yaw, float &target_pitch,
                                float &curr_yaw, float &curr_pitch) noexcept {
    d76_camera_state().last_onfoot_ms.store(d76_steady_ms(), std::memory_order_relaxed);
    float dx = 0.0f;
    float dy = 0.0f;
    bool stale = false;
    d76_consume_raw_mouse(dx, dy, stale);

    D76CameraState &s = d76_camera_state();
    const ControlsConfiguration &controls = vcs_configuration().controls;
    const float sens = static_cast<float>(std::clamp<std::uint32_t>(controls.mouse_sensitivity, 1u, 50u));
    const float y_sign = controls.invert_camera_y ? -1.0f : 1.0f;

    // Mouse: direct 1:1 angular delta (degrees). Sensitivity 12 -> 0.18 deg/count.
    const float deg_per_count = sens * 0.015f;
    float yaw_delta = -dx * deg_per_count;
    float pitch_delta = dy * deg_per_count * y_sign;

    // Gamepad right stick: smooth angular rate (degrees/frame).
    const float prx = s.pad_rx.load(std::memory_order_relaxed);
    const float pry = s.pad_ry.load(std::memory_order_relaxed);
    if (prx != 0.0f || pry != 0.0f) {
        yaw_delta += -prx * 2.4f;
        // Pad ry > 0 = stick up -> look up -> more negative pitch (when not inverted).
        pitch_delta += -pry * 1.8f * y_sign;
    }

    if (yaw_delta != 0.0f) {
        target_yaw = d76_wrap_360(target_yaw + yaw_delta);
        curr_yaw = d76_wrap_360(curr_yaw + yaw_delta);
    }
    if (pitch_delta != 0.0f) {
        target_pitch = std::clamp(target_pitch + pitch_delta, -40.0f, 20.0f);
        curr_pitch = std::clamp(curr_pitch + pitch_delta, -40.0f, 20.0f);
    }
}

void d76_reset_vehicle_camera() noexcept {
    D76CameraState &s = d76_camera_state();
    s.raw_mouse_dx.store(0, std::memory_order_relaxed);
    s.raw_mouse_dy.store(0, std::memory_order_relaxed);
    s.veh_yaw = 0.0f;
    s.veh_pitch = 0.0f;
    const auto now = std::chrono::steady_clock::now();
    s.last_consume = now;
    s.last_veh_move = now;
    s.last_veh_step = now;
}

std::uint32_t d76_update_vehicle_camera_yaw(std::uint32_t game_angle_bits) noexcept {
    d76_camera_state().last_vehicle_ms.store(d76_steady_ms(), std::memory_order_relaxed);
    float dx = 0.0f;
    float dy = 0.0f;
    bool stale = false;
    d76_consume_raw_mouse(dx, dy, stale);

    D76CameraState &s = d76_camera_state();
    const auto now = std::chrono::steady_clock::now();
    float dt = 1.0f / 60.0f;
    if (s.last_veh_step.time_since_epoch().count() != 0) {
        dt = std::chrono::duration<float>(now - s.last_veh_step).count();
        dt = std::clamp(dt, 0.001f, 0.1f);
    }
    s.last_veh_step = now;

    const float game_angle = __builtin_bit_cast(float, game_angle_bits);
    // Respect the game's own Look Back / directional look input (e.g. C / MMB / D-pad Down).
    if (std::fabs(game_angle) > 0.01f) {
        s.veh_yaw = 0.0f;
        s.veh_pitch = 0.0f;
        s.last_veh_move = now;
        return game_angle_bits;
    }

    const ControlsConfiguration &controls = vcs_configuration().controls;
    const float sens = static_cast<float>(std::clamp<std::uint32_t>(controls.mouse_sensitivity, 1u, 50u));
    const float y_sign = controls.invert_camera_y ? -1.0f : 1.0f;

    // Sensitivity 12 -> ~0.0031 rad/count (~0.18 deg/count, matching on-foot feel).
    const float rad_per_count = sens * 0.00026f;
    const float prx = s.pad_rx.load(std::memory_order_relaxed);
    const float pry = s.pad_ry.load(std::memory_order_relaxed);

    const bool moved = (dx != 0.0f || dy != 0.0f || prx != 0.0f || pry != 0.0f);
    const bool aiming_or_firing = s.combat_active.load(std::memory_order_relaxed);
    if (moved) {
        s.veh_yaw = d76_wrap_pi(s.veh_yaw - dx * rad_per_count - prx * 2.4f * dt);
        s.veh_pitch = std::clamp(
            s.veh_pitch + dy * rad_per_count * y_sign - pry * 1.4f * dt * y_sign,
            -0.22f, 0.55f);
        s.last_veh_move = now;
    } else if (aiming_or_firing) {
        // Never fight the player's camera angle while aiming or shooting from a vehicle.
        s.last_veh_move = now;
    } else if (s.vehicle_driving_input.load(std::memory_order_relaxed)) {
        // Gently auto-recenter behind the vehicle after 1.6s of idle mouse while driving.
        const float idle_s = std::chrono::duration<float>(now - s.last_veh_move).count();
        if (idle_s > 1.6f) {
            const float decay = std::exp(-3.5f * dt);
            s.veh_yaw *= decay;
            s.veh_pitch *= decay;
            if (std::fabs(s.veh_yaw) < 0.002f) s.veh_yaw = 0.0f;
            if (std::fabs(s.veh_pitch) < 0.002f) s.veh_pitch = 0.0f;
        }
    }

    return __builtin_bit_cast(std::uint32_t, s.veh_yaw);
}

float d76_vehicle_camera_pitch() noexcept {
    return d76_camera_state().veh_pitch;
}

void d76_note_savedata_activity() noexcept {
    d76_camera_state().last_savedata_ms.store(d76_steady_ms(), std::memory_order_relaxed);
}

void d76_note_live_input(bool combat_now, std::uint32_t action_mask) noexcept {
    D76CameraState &s = d76_camera_state();
    s.combat_active.store(combat_now, std::memory_order_relaxed);
    s.live_action_mask.store(action_mask, std::memory_order_relaxed);
    if (combat_now) {
        s.last_combat_ms.store(d76_steady_ms(), std::memory_order_relaxed);
    }
}

bool d76_controls_in_combat() noexcept {
    const D76CameraState &s = d76_camera_state();
    if (s.combat_active.load(std::memory_order_relaxed)) return true;
    const std::int64_t last = s.last_combat_ms.load(std::memory_order_relaxed);
    return last > 0 && (d76_steady_ms() - last) < 2500;
}

std::uint32_t d76_controls_live_mask() noexcept {
    return d76_camera_state().live_action_mask.load(std::memory_order_relaxed);
}

float d76_realtime_step_30hz(float step_at_30hz) noexcept {
    const std::uint64_t interval_ns =
        d76_camera_state().perf_interval_ns.load(std::memory_order_relaxed);
    if (interval_ns == 0u) return step_at_30hz;
    const float dt_s = std::clamp(static_cast<float>(interval_ns) * 1e-9f, 0.0005f, 0.1f);
    return step_at_30hz * (dt_s * 30.0f);
}

void d76_controls_overlay_toggle() noexcept {
    auto &flag = d76_camera_state().overlay_user_toggled;
    flag.store(!flag.load(std::memory_order_relaxed), std::memory_order_relaxed);
}

void d76_fps_overlay_toggle() noexcept {
    auto &flag = d76_camera_state().fps_overlay_user_toggled;
    flag.store(!flag.load(std::memory_order_relaxed), std::memory_order_relaxed);
}

bool d76_fps_overlay_toggled() noexcept {
    return d76_camera_state().fps_overlay_user_toggled.load(std::memory_order_relaxed);
}

void d76_perf_record_frame(std::uint64_t interval_ns, std::uint64_t cpu_draw_ns,
                           std::uint64_t gpu_ns, std::uint32_t width,
                           std::uint32_t height) noexcept {
    D76CameraState &s = d76_camera_state();
    s.perf_interval_ns.store(interval_ns, std::memory_order_relaxed);
    s.perf_cpu_draw_ns.store(cpu_draw_ns, std::memory_order_relaxed);
    s.perf_gpu_ns.store(gpu_ns, std::memory_order_relaxed);
    if (width != 0u && height != 0u) {
        s.perf_width.store(width, std::memory_order_relaxed);
        s.perf_height.store(height, std::memory_order_relaxed);
    }
    s.perf_frame_count.fetch_add(1u, std::memory_order_relaxed);
}

void d76_perf_snapshot(std::uint64_t &frame_count, double &interval_ms,
                       double &cpu_draw_ms, double &gpu_ms,
                       std::uint32_t &width, std::uint32_t &height) noexcept {
    const D76CameraState &s = d76_camera_state();
    frame_count = s.perf_frame_count.load(std::memory_order_relaxed);
    interval_ms = static_cast<double>(s.perf_interval_ns.load(std::memory_order_relaxed)) / 1e6;
    cpu_draw_ms = static_cast<double>(s.perf_cpu_draw_ns.load(std::memory_order_relaxed)) / 1e6;
    gpu_ms = static_cast<double>(s.perf_gpu_ns.load(std::memory_order_relaxed)) / 1e6;
    width = s.perf_width.load(std::memory_order_relaxed);
    height = s.perf_height.load(std::memory_order_relaxed);
}

int d76_controls_overlay_context() noexcept {
    const D76CameraState &s = d76_camera_state();
    const std::int64_t now = d76_steady_ms();
    const std::int64_t sd = s.last_savedata_ms.load(std::memory_order_relaxed);
    if (sd != 0 && now - sd <= 1200) return 3; // Save / Load profile screen
    const std::int64_t veh = s.last_vehicle_ms.load(std::memory_order_relaxed);
    const std::int64_t foot = s.last_onfoot_ms.load(std::memory_order_relaxed);
    const bool veh_active = (veh != 0 && now - veh <= 350);
    const bool foot_active = (foot != 0 && now - foot <= 350);
    if (veh_active && (!foot_active || veh >= foot)) return 2; // In vehicle
    if (foot_active) return 1;                                 // On foot
    return 0;                                                  // Menus / Title / Pause
}

bool d76_controls_overlay_visible() noexcept {
    static const bool initial_enabled = []() {
        if (const char *env = std::getenv("DRIVER76_CONTROLS_OVERLAY")) {
            return std::strcmp(env, "1") == 0 || std::strcmp(env, "true") == 0 || std::strcmp(env, "TRUE") == 0;
        }
        const VcsConfiguration &cfg = vcs_configuration();
        if (cfg.initialized && !cfg.source_path.empty()) {
            std::ifstream in(cfg.source_path);
            std::string line, section;
            while (std::getline(in, line)) {
                while (!line.empty() && std::isspace(static_cast<unsigned char>(line.front()))) line.erase(line.begin());
                while (!line.empty() && std::isspace(static_cast<unsigned char>(line.back()))) line.pop_back();
                if (line.empty() || line[0] == ';' || line[0] == '#') continue;
                if (line.front() == '[' && line.back() == ']') {
                    section = line.substr(1, line.size() - 2);
                    std::transform(section.begin(), section.end(), section.begin(),
                                   [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
                    continue;
                }
                if (section != "controls") continue;
                const auto eq = line.find('=');
                if (eq == std::string::npos) continue;
                std::string k = line.substr(0, eq);
                std::string v = line.substr(eq + 1);
                while (!k.empty() && std::isspace(static_cast<unsigned char>(k.back()))) k.pop_back();
                while (!v.empty() && std::isspace(static_cast<unsigned char>(v.front()))) v.erase(v.begin());
                std::transform(k.begin(), k.end(), k.begin(), [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
                std::transform(v.begin(), v.end(), v.begin(), [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
                if (k == "controlsoverlay") {
                    return v == "true" || v == "1" || v == "yes" || v == "on";
                }
            }
        }
        return false;
    }();
    return initial_enabled ^ d76_camera_state().overlay_user_toggled.load(std::memory_order_relaxed);
}
