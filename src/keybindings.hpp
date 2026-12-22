#pragma once

#include <algorithm>
#include <array>
#include <cctype>
#include <cstddef>
#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <string>
#include <string_view>

namespace d76 {

enum class KeyAction : std::size_t {
    MoveForward = 0,
    MoveBack,
    MoveLeft,
    MoveRight,
    Handbrake,
    Horn,
    EnterExit,
    LookBack,
    Fire,
    Aim,
    Reload,
    ThrillCam,
    PrevTarget,
    SwapWeapon,
    Map,
    Pause,
    Count
};

constexpr std::size_t kKeyActionCount = static_cast<std::size_t>(KeyAction::Count);

struct KeyBindings {
    std::array<int, kKeyActionCount> vk{};

    int &operator[](KeyAction a) noexcept { return vk[static_cast<std::size_t>(a)]; }
    int operator[](KeyAction a) const noexcept { return vk[static_cast<std::size_t>(a)]; }
    bool operator==(const KeyBindings &) const = default;
};

inline KeyBindings default_key_bindings() noexcept {
    KeyBindings b{};
    b[KeyAction::MoveForward] = 'W';
    b[KeyAction::MoveBack]    = 'S';
    b[KeyAction::MoveLeft]    = 'A';
    b[KeyAction::MoveRight]   = 'D';
    b[KeyAction::Handbrake]   = 0x20; // VK_SPACE
    b[KeyAction::Horn]        = 'H';
    b[KeyAction::EnterExit]   = 'F';
    b[KeyAction::LookBack]    = 'C';
    b[KeyAction::Fire]        = 0x01; // VK_LBUTTON
    b[KeyAction::Aim]         = 0x02; // VK_RBUTTON
    b[KeyAction::Reload]      = 'R';
    b[KeyAction::ThrillCam]   = 'V';
    b[KeyAction::PrevTarget]  = 'Q';
    b[KeyAction::SwapWeapon]  = 'X';
    b[KeyAction::Map]         = 'M';
    b[KeyAction::Pause]       = 0x1B; // VK_ESCAPE
    return b;
}

inline const char *key_action_ini_name(KeyAction a) noexcept {
    switch (a) {
    case KeyAction::MoveForward: return "MoveForward";
    case KeyAction::MoveBack:    return "MoveBack";
    case KeyAction::MoveLeft:    return "MoveLeft";
    case KeyAction::MoveRight:   return "MoveRight";
    case KeyAction::Handbrake:   return "Handbrake";
    case KeyAction::Horn:        return "Horn";
    case KeyAction::EnterExit:   return "EnterExit";
    case KeyAction::LookBack:    return "LookBack";
    case KeyAction::Fire:        return "Fire";
    case KeyAction::Aim:         return "Aim";
    case KeyAction::Reload:      return "Reload";
    case KeyAction::ThrillCam:   return "ThrillCam";
    case KeyAction::PrevTarget:  return "PrevTarget";
    case KeyAction::SwapWeapon:  return "SwapWeapon";
    case KeyAction::Map:         return "Map";
    case KeyAction::Pause:       return "Pause";
    default:                     return "";
    }
}

inline const wchar_t *key_action_label(KeyAction a) noexcept {
    switch (a) {
    case KeyAction::MoveForward: return L"Gas / Walk Forward:";
    case KeyAction::MoveBack:    return L"Brake / Walk Back:";
    case KeyAction::MoveLeft:    return L"Steer / Walk Left:";
    case KeyAction::MoveRight:   return L"Steer / Walk Right:";
    case KeyAction::Handbrake:   return L"Handbrake:";
    case KeyAction::Horn:        return L"Horn:";
    case KeyAction::EnterExit:   return L"Enter / Exit Vehicle:";
    case KeyAction::LookBack:    return L"Look Behind:";
    case KeyAction::Fire:        return L"Fire Weapon:";
    case KeyAction::Aim:         return L"Aim / Lock-On:";
    case KeyAction::Reload:      return L"Reload / Profile:";
    case KeyAction::ThrillCam:   return L"Thrill Cam / Slow-Mo:";
    case KeyAction::PrevTarget:  return L"Next Target / Prev:";
    case KeyAction::SwapWeapon:  return L"Swap Weapon / Next:";
    case KeyAction::Map:         return L"Map:";
    case KeyAction::Pause:       return L"Pause / Skip:";
    default:                     return L"";
    }
}

struct VkNameEntry {
    int vk;
    const char *ini_name;
    const wchar_t *display_name;
};

inline constexpr VkNameEntry kVkNameTable[] = {
    {0x01, "LMB",        L"Left Click"},
    {0x02, "RMB",        L"Right Click"},
    {0x04, "MMB",        L"Middle Click"},
    {0x05, "Mouse4",     L"Mouse 4"},
    {0x06, "Mouse5",     L"Mouse 5"},
    {0x08, "Backspace",  L"Backspace"},
    {0x09, "Tab",        L"Tab"},
    {0x0D, "Enter",      L"Enter"},
    {0x10, "Shift",      L"Shift"},
    {0x11, "Ctrl",       L"Ctrl"},
    {0x12, "Alt",        L"Alt"},
    {0x14, "CapsLock",   L"Caps Lock"},
    {0x1B, "Escape",     L"Esc"},
    {0x20, "Space",      L"Space"},
    {0x21, "PageUp",     L"Page Up"},
    {0x22, "PageDown",   L"Page Down"},
    {0x23, "End",        L"End"},
    {0x24, "Home",       L"Home"},
    {0x25, "Left",       L"Left Arrow"},
    {0x26, "Up",         L"Up Arrow"},
    {0x27, "Right",      L"Right Arrow"},
    {0x28, "Down",       L"Down Arrow"},
    {0x2D, "Insert",     L"Insert"},
    {0x2E, "Delete",     L"Delete"},
    {0x60, "Num0",       L"Num 0"},
    {0x61, "Num1",       L"Num 1"},
    {0x62, "Num2",       L"Num 2"},
    {0x63, "Num3",       L"Num 3"},
    {0x64, "Num4",       L"Num 4"},
    {0x65, "Num5",       L"Num 5"},
    {0x66, "Num6",       L"Num 6"},
    {0x67, "Num7",       L"Num 7"},
    {0x68, "Num8",       L"Num 8"},
    {0x69, "Num9",       L"Num 9"},
    {0x6A, "NumMul",     L"Num *"},
    {0x6B, "NumAdd",     L"Num +"},
    {0x6D, "NumSub",     L"Num -"},
    {0x6E, "NumDec",     L"Num ."},
    {0x6F, "NumDiv",     L"Num /"},
    {0x70, "F1",         L"F1"},
    {0x71, "F2",         L"F2"},
    {0x72, "F3",         L"F3"},
    {0x73, "F4",         L"F4"},
    {0x74, "F5",         L"F5"},
    {0x75, "F6",         L"F6"},
    {0x76, "F7",         L"F7"},
    {0x77, "F8",         L"F8"},
    {0x78, "F9",         L"F9"},
    {0x79, "F10",        L"F10"},
    {0x7A, "F11",        L"F11"},
    {0x7B, "F12",        L"F12"},
    {0xA0, "LShift",     L"Left Shift"},
    {0xA1, "RShift",     L"Right Shift"},
    {0xA2, "LCtrl",      L"Left Ctrl"},
    {0xA3, "RCtrl",      L"Right Ctrl"},
    {0xA4, "LAlt",       L"Left Alt"},
    {0xA5, "RAlt",       L"Right Alt"},
    {0xBA, "Semicolon",  L";"},
    {0xBB, "Equals",     L"="},
    {0xBC, "Comma",      L","},
    {0xBD, "Minus",      L"-"},
    {0xBE, "Period",     L"."},
    {0xBF, "Slash",      L"/"},
    {0xC0, "Grave",      L"`"},
    {0xDB, "LBracket",   L"["},
    {0xDC, "Backslash",  L"\\"},
    {0xDD, "RBracket",   L"]"},
    {0xDE, "Apostrophe", L"'"},
};

inline std::string vk_to_ini_name(int vk) {
    if (vk <= 0) return "None";
    if ((vk >= 'A' && vk <= 'Z') || (vk >= '0' && vk <= '9')) {
        return std::string(1, static_cast<char>(vk));
    }
    for (const auto &e : kVkNameTable) {
        if (e.vk == vk) return e.ini_name;
    }
    char buf[16]{};
    std::snprintf(buf, sizeof(buf), "VK_0x%02X", vk & 0xFF);
    return buf;
}

inline std::wstring vk_to_display_name(int vk) {
    if (vk <= 0) return L"Unbound";
    if ((vk >= 'A' && vk <= 'Z') || (vk >= '0' && vk <= '9')) {
        return std::wstring(1, static_cast<wchar_t>(vk));
    }
    for (const auto &e : kVkNameTable) {
        if (e.vk == vk) return e.display_name;
    }
    wchar_t buf[16]{};
    std::swprintf(buf, 16, L"Key 0x%02X", vk & 0xFF);
    return buf;
}

inline int ini_name_to_vk(std::string_view raw, int fallback = 0) {
    while (!raw.empty() && std::isspace(static_cast<unsigned char>(raw.front()))) raw.remove_prefix(1);
    while (!raw.empty() && std::isspace(static_cast<unsigned char>(raw.back()))) raw.remove_suffix(1);
    if (raw.empty()) return fallback;
    if (raw.size() == 1) {
        const unsigned char c = static_cast<unsigned char>(std::toupper(static_cast<unsigned char>(raw[0])));
        if ((c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')) return static_cast<int>(c);
    }
    std::string low(raw);
    std::transform(low.begin(), low.end(), low.begin(),
                   [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
    if (low == "none" || low == "unbound") return 0;
    if (low == "esc") return 0x1B;
    if (low == "return") return 0x0D;
    for (const auto &e : kVkNameTable) {
        std::string ename(e.ini_name);
        std::transform(ename.begin(), ename.end(), ename.begin(),
                       [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
        if (low == ename) return e.vk;
    }
    if (low.rfind("vk_0x", 0) == 0 || low.rfind("0x", 0) == 0) {
        const char *hex = low.c_str() + (low[0] == 'v' ? 5 : 2);
        char *end = nullptr;
        const unsigned long parsed = std::strtoul(hex, &end, 16);
        if (end != hex && *end == '\0' && parsed >= 1ul && parsed <= 254ul)
            return static_cast<int>(parsed);
    }
    return fallback;
}

inline bool key_bindings_contains(const KeyBindings &b, int vk) noexcept {
    for (int bound : b.vk) {
        if (bound == vk) return true;
    }
    return false;
}

inline bool load_keyboard_section(const std::filesystem::path &ini_path, KeyBindings &out) {
    std::ifstream in(ini_path);
    if (!in.is_open()) return false;
    std::string line, section;
    while (std::getline(in, line)) {
        auto trim = [](std::string s) {
            while (!s.empty() && std::isspace(static_cast<unsigned char>(s.front()))) s.erase(s.begin());
            while (!s.empty() && std::isspace(static_cast<unsigned char>(s.back()))) s.pop_back();
            return s;
        };
        const std::string t = trim(line);
        if (t.empty() || t[0] == ';' || t[0] == '#') continue;
        if (t.front() == '[' && t.back() == ']') {
            section = trim(t.substr(1, t.size() - 2));
            std::transform(section.begin(), section.end(), section.begin(),
                           [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
            continue;
        }
        if (section != "keyboard") continue;
        const auto eq = t.find('=');
        if (eq == std::string::npos) continue;
        std::string k = trim(t.substr(0, eq));
        std::transform(k.begin(), k.end(), k.begin(),
                       [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
        const std::string v = trim(t.substr(eq + 1));
        for (std::size_t i = 0; i < kKeyActionCount; ++i) {
            const auto action = static_cast<KeyAction>(i);
            std::string expected(key_action_ini_name(action));
            std::transform(expected.begin(), expected.end(), expected.begin(),
                           [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
            if (k == expected) {
                const int parsed = ini_name_to_vk(v, out[action]);
                if (parsed >= 0 && parsed <= 254) out[action] = parsed;
                break;
            }
        }
    }
    return true;
}

} // namespace d76
