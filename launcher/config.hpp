#pragma once

#include "../src/keybindings.hpp"

#include <filesystem>
#include <string>

namespace d76 {

struct LauncherSettings {
    // Display
    bool fullscreen = true;
    std::string resolution_mode = "Desktop"; // Desktop | Custom | PSP
    int width = 1920;
    int height = 1080;
    std::string upscale_filter = "Bilinear"; // Bilinear | Nearest | FSR | DLSS
    bool vsync = false;
    int adapter = -1;
    int monitor = -1; // -1 = Primary Monitor, 0..N = specific display index
    bool show_fps = false;

    // Rendering
    std::string internal_resolution_mode = "Desktop"; // Desktop | Custom | Scale | PSP
    int internal_scale = 2;
    int internal_width = 1920;
    int internal_height = 1080;
    int msaa = 1;
    bool smaa = false;
    int anisotropic_filtering = 16;

    // Timing (0 = Unlimited)
    int frame_rate = 0;

    // Controls
    int mouse_sensitivity = 12;
    bool invert_camera_y = false;
    bool modern_gamepad_triggers = false; // false = Native PSP 1:1 (default), true = RT/LT Gas/Brake
    bool show_controls_overlay = false;   // On-screen contextual PC controls & PSP prompt translator
    std::string button_prompts = "auto";  // auto | keyboard | xbox | playstation | original
    KeyBindings key_bindings = default_key_bindings();

    // Launcher-only preferences (saved in launcher.ini)
    std::string language = "en"; // en | es | fr | de | it
    std::string profile_name = "Player";
    std::string last_iso_path;
    std::string active_save_slot; // "" = Default (SAVEDATA), or folder slug in SAVEDATA_SLOTS
};

LauncherSettings default_settings();

bool load_pspnative_ini(const std::filesystem::path &path, LauncherSettings &settings);
bool save_pspnative_ini(const std::filesystem::path &path, const LauncherSettings &settings);

bool load_launcher_ini(const std::filesystem::path &path, LauncherSettings &settings);
bool save_launcher_ini(const std::filesystem::path &path, const LauncherSettings &settings);

} // namespace d76
