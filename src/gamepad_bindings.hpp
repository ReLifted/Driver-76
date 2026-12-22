#pragma once

#include <algorithm>
#include <array>
#include <cctype>
#include <cstddef>
#include <cstdint>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <string>
#include <string_view>

namespace d76 {

enum class PadButton : std::uint8_t {
    None = 0,
    A,
    B,
    X,
    Y,
    LB,
    RB,
    LT,
    RT,
    LS,
    RS,
    Back,
    Start,
    DpadUp,
    DpadDown,
    DpadLeft,
    DpadRight,
    Count
};

constexpr std::size_t kPadButtonCount = static_cast<std::size_t>(PadButton::Count);

enum class PadAction : std::size_t {
    Accelerate = 0,
    Brake,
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

constexpr std::size_t kPadActionCount = static_cast<std::size_t>(PadAction::Count);

struct GamepadBindings {
    std::array<PadButton, kPadActionCount> buttons{};

    PadButton &operator[](PadAction a) noexcept { return buttons[static_cast<std::size_t>(a)]; }
    PadButton operator[](PadAction a) const noexcept { return buttons[static_cast<std::size_t>(a)]; }
    bool operator==(const GamepadBindings &) const = default;
};

inline GamepadBindings default_gamepad_bindings(bool modern_triggers = false) noexcept {
    GamepadBindings b{};
    if (modern_triggers) {
        b[PadAction::Accelerate] = PadButton::RT;
        b[PadAction::Brake]      = PadButton::LT;
        b[PadAction::Reload]     = PadButton::X;
    } else {
        b[PadAction::Accelerate] = PadButton::A;
        b[PadAction::Brake]      = PadButton::X;
        b[PadAction::Reload]     = PadButton::RS;
    }
    b[PadAction::Handbrake]  = PadButton::B;
    b[PadAction::Horn]       = PadButton::LS;
    b[PadAction::EnterExit]  = PadButton::Y;
    b[PadAction::LookBack]   = PadButton::DpadDown;
    b[PadAction::Fire]       = PadButton::RB;
    b[PadAction::Aim]        = PadButton::LB;
    b[PadAction::ThrillCam]  = PadButton::DpadUp;
    b[PadAction::PrevTarget] = PadButton::DpadLeft;
    b[PadAction::SwapWeapon] = PadButton::DpadRight;
    b[PadAction::Map]        = PadButton::Back;
    b[PadAction::Pause]      = PadButton::Start;
    return b;
}

inline const char *pad_action_ini_name(PadAction a) noexcept {
    switch (a) {
    case PadAction::Accelerate: return "Accelerate";
    case PadAction::Brake:      return "Brake";
    case PadAction::Handbrake:  return "Handbrake";
    case PadAction::Horn:       return "Horn";
    case PadAction::EnterExit:  return "EnterExit";
    case PadAction::LookBack:   return "LookBack";
    case PadAction::Fire:       return "Fire";
    case PadAction::Aim:        return "Aim";
    case PadAction::Reload:     return "Reload";
    case PadAction::ThrillCam:  return "ThrillCam";
    case PadAction::PrevTarget: return "PrevTarget";
    case PadAction::SwapWeapon: return "SwapWeapon";
    case PadAction::Map:        return "Map";
    case PadAction::Pause:      return "Pause";
    default:                    return "";
    }
}

inline const wchar_t *pad_action_label(PadAction a) noexcept {
    switch (a) {
    case PadAction::Accelerate: return L"Gas / Confirm (Cross):";
    case PadAction::Brake:      return L"Brake / Back (Square):";
    case PadAction::Handbrake:  return L"Handbrake (Circle):";
    case PadAction::Horn:       return L"Horn:";
    case PadAction::EnterExit:  return L"Enter / Exit (Triangle):";
    case PadAction::LookBack:   return L"Look Behind:";
    case PadAction::Fire:       return L"Fire Weapon (R):";
    case PadAction::Aim:        return L"Aim / Lock-On (L):";
    case PadAction::Reload:     return L"Reload / Profile:";
    case PadAction::ThrillCam:  return L"Thrill Cam / Slow-Mo:";
    case PadAction::PrevTarget: return L"Next Target / Prev:";
    case PadAction::SwapWeapon: return L"Swap Weapon / Next:";
    case PadAction::Map:        return L"Map (Select):";
    case PadAction::Pause:      return L"Pause / Skip (Start):";
    default:                    return L"";
    }
}

struct PadButtonNameEntry {
    PadButton button;
    const char *ini_name;
    const wchar_t *display_name;
};

inline constexpr PadButtonNameEntry kPadButtonNameTable[] = {
    {PadButton::None,      "None",      L"Unbound"},
    {PadButton::A,         "A",         L"A / Cross"},
    {PadButton::B,         "B",         L"B / Circle"},
    {PadButton::X,         "X",         L"X / Square"},
    {PadButton::Y,         "Y",         L"Y / Triangle"},
    {PadButton::LB,        "LB",        L"LB / L1"},
    {PadButton::RB,        "RB",        L"RB / R1"},
    {PadButton::LT,        "LT",        L"LT / L2"},
    {PadButton::RT,        "RT",        L"RT / R2"},
    {PadButton::LS,        "LS",        L"L3 (Left Stick)"},
    {PadButton::RS,        "RS",        L"R3 (Right Stick)"},
    {PadButton::Back,      "Back",      L"Back / Select"},
    {PadButton::Start,     "Start",     L"Start / Menu"},
    {PadButton::DpadUp,    "DpadUp",    L"D-Pad Up"},
    {PadButton::DpadDown,  "DpadDown",  L"D-Pad Down"},
    {PadButton::DpadLeft,  "DpadLeft",  L"D-Pad Left"},
    {PadButton::DpadRight, "DpadRight", L"D-Pad Right"},
};

inline const char *pad_button_to_ini_name(PadButton b) noexcept {
    for (const auto &e : kPadButtonNameTable) {
        if (e.button == b) return e.ini_name;
    }
    return "None";
}

inline const wchar_t *pad_button_to_display_name(PadButton b) noexcept {
    for (const auto &e : kPadButtonNameTable) {
        if (e.button == b) return e.display_name;
    }
    return L"Unbound";
}

inline PadButton ini_name_to_pad_button(std::string_view raw, PadButton fallback = PadButton::None) {
    while (!raw.empty() && std::isspace(static_cast<unsigned char>(raw.front()))) raw.remove_prefix(1);
    while (!raw.empty() && std::isspace(static_cast<unsigned char>(raw.back()))) raw.remove_suffix(1);
    if (raw.empty()) return fallback;
    std::string low(raw);
    std::transform(low.begin(), low.end(), low.begin(),
                   [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
    if (low == "none" || low == "unbound") return PadButton::None;
    if (low == "cross") return PadButton::A;
    if (low == "circle") return PadButton::B;
    if (low == "square") return PadButton::X;
    if (low == "triangle") return PadButton::Y;
    if (low == "l1") return PadButton::LB;
    if (low == "r1") return PadButton::RB;
    if (low == "l2") return PadButton::LT;
    if (low == "r2") return PadButton::RT;
    if (low == "l3") return PadButton::LS;
    if (low == "r3") return PadButton::RS;
    if (low == "select" || low == "view") return PadButton::Back;
    if (low == "menu" || low == "options") return PadButton::Start;
    if (low == "up") return PadButton::DpadUp;
    if (low == "down") return PadButton::DpadDown;
    if (low == "left") return PadButton::DpadLeft;
    if (low == "right") return PadButton::DpadRight;
    for (const auto &e : kPadButtonNameTable) {
        std::string ename(e.ini_name);
        std::transform(ename.begin(), ename.end(), ename.begin(),
                       [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
        if (low == ename) return e.button;
    }
    return fallback;
}

inline bool gamepad_bindings_contains(const GamepadBindings &b, PadButton btn) noexcept {
    if (btn == PadButton::None) return false;
    for (PadButton bound : b.buttons) {
        if (bound == btn) return true;
    }
    return false;
}

inline bool pad_button_pressed(PadButton btn, std::uint16_t buttons, std::uint8_t lt, std::uint8_t rt) noexcept {
    switch (btn) {
    case PadButton::A:         return (buttons & 0x1000u) != 0u;
    case PadButton::B:         return (buttons & 0x2000u) != 0u;
    case PadButton::X:         return (buttons & 0x4000u) != 0u;
    case PadButton::Y:         return (buttons & 0x8000u) != 0u;
    case PadButton::LB:        return (buttons & 0x0100u) != 0u;
    case PadButton::RB:        return (buttons & 0x0200u) != 0u;
    case PadButton::LS:        return (buttons & 0x0040u) != 0u;
    case PadButton::RS:        return (buttons & 0x0080u) != 0u;
    case PadButton::Back:      return (buttons & 0x0020u) != 0u;
    case PadButton::Start:     return (buttons & 0x0010u) != 0u;
    case PadButton::DpadUp:    return (buttons & 0x0001u) != 0u;
    case PadButton::DpadDown:  return (buttons & 0x0002u) != 0u;
    case PadButton::DpadLeft:  return (buttons & 0x0004u) != 0u;
    case PadButton::DpadRight: return (buttons & 0x0008u) != 0u;
    case PadButton::LT:        return lt > 64u;
    case PadButton::RT:        return rt > 64u;
    default:                   return false;
    }
}

inline bool load_gamepad_section(const std::filesystem::path &ini_path, GamepadBindings &out, int *deadzone_pct = nullptr) {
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
        const auto eq = t.find('=');
        if (eq == std::string::npos) continue;
        std::string k = trim(t.substr(0, eq));
        std::transform(k.begin(), k.end(), k.begin(),
                       [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
        const std::string v = trim(t.substr(eq + 1));
        if (section == "controls" && deadzone_pct != nullptr && k == "gamepaddeadzone") {
            char *end = nullptr;
            const long parsed = std::strtol(v.c_str(), &end, 10);
            if (end != v.c_str() && *end == '\0') {
                *deadzone_pct = static_cast<int>(std::clamp(parsed, 0L, 50L));
            }
            continue;
        }
        if (section != "gamepad") continue;
        if (deadzone_pct != nullptr && k == "deadzone") {
            char *end = nullptr;
            const long parsed = std::strtol(v.c_str(), &end, 10);
            if (end != v.c_str() && *end == '\0') {
                *deadzone_pct = static_cast<int>(std::clamp(parsed, 0L, 50L));
            }
            continue;
        }
        for (std::size_t i = 0; i < kPadActionCount; ++i) {
            const auto action = static_cast<PadAction>(i);
            std::string expected(pad_action_ini_name(action));
            std::transform(expected.begin(), expected.end(), expected.begin(),
                           [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
            if (k == expected) {
                out[action] = ini_name_to_pad_button(v, out[action]);
                break;
            }
        }
    }
    return true;
}

} // namespace d76
