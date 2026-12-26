#include "config.hpp"

#include <algorithm>
#include <cctype>
#include <fstream>
#include <map>
#include <sstream>
#include <vector>

namespace d76 {
namespace {

std::string trim(std::string s) {
    auto is_space = [](unsigned char c) { return std::isspace(c) != 0; };
    while (!s.empty() && is_space(static_cast<unsigned char>(s.front()))) s.erase(s.begin());
    while (!s.empty() && is_space(static_cast<unsigned char>(s.back()))) s.pop_back();
    return s;
}

std::string lower_copy(std::string s) {
    std::transform(s.begin(), s.end(), s.begin(),
                   [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
    return s;
}

bool parse_bool(const std::string &v, bool fallback) {
    const auto low = lower_copy(trim(v));
    if (low == "true" || low == "1" || low == "yes" || low == "on") return true;
    if (low == "false" || low == "0" || low == "no" || low == "off") return false;
    return fallback;
}

int parse_int(const std::string &v, int fallback) {
    try {
        std::size_t pos = 0;
        const int parsed = std::stoi(trim(v), &pos);
        return pos > 0 ? parsed : fallback;
    } catch (...) {
        return fallback;
    }
}

std::string bool_str(bool b) { return b ? "true" : "false"; }

using SectionMap = std::map<std::string, std::map<std::string, std::string>>;

bool update_ini_file(const std::filesystem::path &path, const SectionMap &updates) {
    std::vector<std::string> lines;
    if (std::ifstream in(path); in.is_open()) {
        std::string line;
        while (std::getline(in, line)) {
            if (!line.empty() && line.back() == '\r') line.pop_back();
            lines.push_back(line);
        }
    }

    // Track which (section, key) pairs were updated in place.
    std::map<std::string, std::map<std::string, bool>> written;
    for (const auto &[sec, kv] : updates)
        for (const auto &[k, _] : kv)
            written[sec][k] = false;

    std::string current_section;
    for (auto &line : lines) {
        const auto t = trim(line);
        if (t.empty() || t[0] == ';' || t[0] == '#') continue;
        if (t.front() == '[' && t.back() == ']') {
            current_section = trim(t.substr(1, t.size() - 2));
            continue;
        }
        const auto eq = t.find('=');
        if (eq == std::string::npos) continue;
        const auto key = trim(t.substr(0, eq));
        auto sit = updates.find(current_section);
        if (sit == updates.end()) continue;
        auto kit = sit->second.find(key);
        if (kit == sit->second.end()) continue;
        line = key + "=" + kit->second;
        written[current_section][key] = true;
    }

    // Insert missing keys into existing sections, or append new sections.
    for (const auto &[sec, kv] : updates) {
        std::vector<std::pair<std::string, std::string>> missing;
        for (const auto &[k, v] : kv) {
            if (!written[sec][k]) missing.emplace_back(k, v);
        }
        if (missing.empty()) continue;

        std::size_t insert_pos = lines.size();
        bool found_section = false;
        std::string scan_sec;
        for (std::size_t i = 0; i < lines.size(); ++i) {
            const auto t = trim(lines[i]);
            if (t.size() >= 2 && t.front() == '[' && t.back() == ']') {
                if (found_section) {
                    insert_pos = i;
                    break;
                }
                scan_sec = trim(t.substr(1, t.size() - 2));
                if (scan_sec == sec) found_section = true;
            }
        }
        if (found_section) {
            // Insert before trailing blank lines of that section.
            while (insert_pos > 0 && trim(lines[insert_pos - 1]).empty()) --insert_pos;
            std::vector<std::string> add;
            for (const auto &[k, v] : missing) add.push_back(k + "=" + v);
            lines.insert(lines.begin() + static_cast<std::ptrdiff_t>(insert_pos), add.begin(), add.end());
        } else {
            if (!lines.empty() && !trim(lines.back()).empty()) lines.emplace_back();
            lines.push_back("[" + sec + "]");
            for (const auto &[k, v] : missing) lines.push_back(k + "=" + v);
        }
    }

    std::error_code ec;
    if (path.has_parent_path()) std::filesystem::create_directories(path.parent_path(), ec);
    const auto tmp = path.parent_path() / (path.filename().string() + ".tmp");
    {
        std::ofstream out(tmp, std::ios::binary | std::ios::trunc);
        if (!out) return false;
        for (const auto &line : lines) out << line << "\r\n";
    }
    std::filesystem::rename(tmp, path, ec);
    if (ec) {
        std::filesystem::copy_file(tmp, path, std::filesystem::copy_options::overwrite_existing, ec);
        std::filesystem::remove(tmp, ec);
    }
    return !ec;
}

} // namespace

LauncherSettings default_settings() {
    return LauncherSettings{};
}

bool load_pspnative_ini(const std::filesystem::path &path, LauncherSettings &s) {
    std::ifstream in(path);
    if (!in.is_open()) return false;
    std::string line, section;
    while (std::getline(in, line)) {
        const auto t = trim(line);
        if (t.empty() || t[0] == ';' || t[0] == '#') continue;
        if (t.front() == '[' && t.back() == ']') {
            section = trim(t.substr(1, t.size() - 2));
            continue;
        }
        const auto eq = t.find('=');
        if (eq == std::string::npos) continue;
        const auto k = trim(t.substr(0, eq));
        const auto v = trim(t.substr(eq + 1));

        if (section == "Display") {
            if (k == "Fullscreen") s.fullscreen = parse_bool(v, s.fullscreen);
            else if (k == "ResolutionMode") s.resolution_mode = v;
            else if (k == "Width") s.width = std::clamp(parse_int(v, s.width), 320, 16384);
            else if (k == "Height") s.height = std::clamp(parse_int(v, s.height), 180, 16384);
            else if (k == "UpscaleFilter") s.upscale_filter = v;
            else if (k == "VSync") s.vsync = parse_bool(v, s.vsync);
            else if (k == "Adapter") s.adapter = parse_int(v, s.adapter);
            else if (k == "Monitor") s.monitor = std::clamp(parse_int(v, s.monitor), -1, 64);
            else if (k == "ShowFPS") s.show_fps = parse_bool(v, s.show_fps);
        } else if (section == "Rendering") {
            if (k == "InternalResolutionMode") s.internal_resolution_mode = v;
            else if (k == "InternalScale") s.internal_scale = std::clamp(parse_int(v, s.internal_scale), 1, 8);
            else if (k == "InternalWidth") s.internal_width = std::clamp(parse_int(v, s.internal_width), 480, 16384);
            else if (k == "InternalHeight") s.internal_height = std::clamp(parse_int(v, s.internal_height), 272, 16384);
            else if (k == "MSAA") s.msaa = std::clamp(parse_int(v, s.msaa), 1, 8);
            else if (k == "SMAA") s.smaa = parse_bool(v, s.smaa);
            else if (k == "AnisotropicFiltering") s.anisotropic_filtering = std::clamp(parse_int(v, s.anisotropic_filtering), 1, 16);
        } else if (section == "Timing") {
            if (k == "FrameRate") {
                const std::string low = lower_copy(trim(v));
                if (low == "0" || low == "unlimited" || low == "uncapped" || low == "off") {
                    s.frame_rate = 0;
                } else {
                    s.frame_rate = std::clamp(parse_int(v, s.frame_rate), 30, 240);
                }
            }
        } else if (section == "Controls") {
            if (k == "MouseSensitivity") s.mouse_sensitivity = std::clamp(parse_int(v, s.mouse_sensitivity), 1, 50);
            else if (k == "InvertCameraY") s.invert_camera_y = parse_bool(v, s.invert_camera_y);
            else if (k == "ModernControlScheme") s.modern_gamepad_triggers = parse_bool(v, s.modern_gamepad_triggers);
            else if (k == "ControlsOverlay") s.show_controls_overlay = parse_bool(v, s.show_controls_overlay);
            else if (k == "ButtonPrompts") {
                const auto low = lower_copy(v);
                if (low == "auto" || low == "keyboard" || low == "xbox" ||
                    low == "playstation" || low == "original") {
                    s.button_prompts = low;
                }
            }
        } else if (section == "Keyboard") {
            for (std::size_t i = 0; i < kKeyActionCount; ++i) {
                const auto action = static_cast<KeyAction>(i);
                if (lower_copy(k) == lower_copy(key_action_ini_name(action))) {
                    const int parsed = ini_name_to_vk(v, s.key_bindings[action]);
                    if (parsed >= 0 && parsed <= 254) s.key_bindings[action] = parsed;
                    break;
                }
            }
        }
    }
    return true;
}

bool save_pspnative_ini(const std::filesystem::path &path, const LauncherSettings &s) {
    SectionMap updates;
    updates["Display"] = {
        {"Enabled", "true"},
        {"ResolutionMode", s.resolution_mode},
        {"Width", std::to_string(s.width)},
        {"Height", std::to_string(s.height)},
        {"Fullscreen", bool_str(s.fullscreen)},
        {"UpscaleFilter", s.upscale_filter},
        {"VSync", bool_str(s.vsync)},
        {"Adapter", std::to_string(s.adapter)},
        {"Monitor", std::to_string(s.monitor)},
        {"ShowFPS", bool_str(s.show_fps)},
    };
    updates["Rendering"] = {
        {"Backend", "DirectX12"},
        {"HardwareTransform", "true"},
        {"DX12GEColor", "true"},
        {"InternalResolutionMode", s.internal_resolution_mode},
        {"InternalScale", std::to_string(s.internal_scale)},
        {"InternalWidth", std::to_string(s.internal_width)},
        {"InternalHeight", std::to_string(s.internal_height)},
        {"MSAA", std::to_string(s.msaa)},
        {"SMAA", bool_str(s.smaa)},
        {"AnisotropicFiltering", std::to_string(s.anisotropic_filtering)},
    };
    updates["Timing"] = {
        {"FrameRate", std::to_string(s.frame_rate)},
    };
    updates["Audio"] = {
        {"Enabled", "true"},
        {"Volume", "100"},
    };
    updates["Controls"] = {
        {"MouseSensitivity", std::to_string(s.mouse_sensitivity)},
        {"InvertCameraY", bool_str(s.invert_camera_y)},
        {"ModernControlScheme", bool_str(s.modern_gamepad_triggers)},
        {"ControlsOverlay", bool_str(s.show_controls_overlay)},
        {"ButtonPrompts", s.button_prompts.empty() ? "auto" : s.button_prompts},
    };
    auto &kb_sec = updates["Keyboard"];
    for (std::size_t i = 0; i < kKeyActionCount; ++i) {
        const auto action = static_cast<KeyAction>(i);
        kb_sec[key_action_ini_name(action)] = vk_to_ini_name(s.key_bindings[action]);
    }
    return update_ini_file(path, updates);
}

bool load_launcher_ini(const std::filesystem::path &path, LauncherSettings &s) {
    std::ifstream in(path);
    if (!in.is_open()) return false;
    std::string line, section;
    while (std::getline(in, line)) {
        const auto t = trim(line);
        if (t.empty() || t[0] == ';' || t[0] == '#') continue;
        if (t.front() == '[' && t.back() == ']') {
            section = trim(t.substr(1, t.size() - 2));
            continue;
        }
        const auto eq = t.find('=');
        if (eq == std::string::npos) continue;
        const auto k = trim(t.substr(0, eq));
        const auto v = trim(t.substr(eq + 1));
        if (section == "Launcher") {
            if (k == "Language" && (v == "en" || v == "es" || v == "fr" || v == "de" || v == "it"))
                s.language = v;
            else if (k == "ProfileName" && !v.empty() && v.size() <= 19)
                s.profile_name = v;
            else if (k == "LastIsoPath")
                s.last_iso_path = v;
            else if (k == "SaveSlot")
                s.active_save_slot = v;
        }
    }
    return true;
}

bool save_launcher_ini(const std::filesystem::path &path, const LauncherSettings &s) {
    SectionMap updates;
    updates["Launcher"] = {
        {"Language", s.language},
        {"ProfileName", s.profile_name.empty() ? "Player" : s.profile_name},
        {"LastIsoPath", s.last_iso_path},
        {"SaveSlot", s.active_save_slot},
    };
    return update_ini_file(path, updates);
}

} // namespace d76
