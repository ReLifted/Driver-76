#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <commctrl.h>
#include <commdlg.h>
#include <dwmapi.h>
#include <dxgi.h>
#include <shellapi.h>

#include "config.hpp"
#include "disc_setup.hpp"
#include "save_slots.hpp"
#include "../src/achievements.hpp"
#include "../src/monitors.hpp"

#include <algorithm>
#include <atomic>
#include <filesystem>
#include <fstream>
#include <memory>
#include <string>
#include "relifted.h"
#include <thread>
#include <vector>

namespace {

constexpr wchar_t kAppTitle[] = L"Driver '76 ReLifted";
constexpr wchar_t kClassName[] = L"Driver76ReLiftedLauncherWnd";
constexpr int IDI_APP_ICON = 1;
constexpr int IDB_HEADER_LOGO = 101;

constexpr UINT WM_EXTRACT_PROGRESS = WM_APP + 10;
constexpr UINT WM_EXTRACT_DONE     = WM_APP + 11;
constexpr UINT WM_VERIFY_DONE      = WM_APP + 12;

enum ControlId : int {
    IDC_TABS = 100,

    // Tab 0: Play & Disc
    IDC_DISC_STATUS = 200,
    IDC_BTN_SELECT_ISO,
    IDC_BTN_VERIFY,
    IDC_BTN_OPEN_SAVES,
    IDC_PROGRESS,
    IDC_PROGRESS_LABEL,
    IDC_COMBO_SAVE_SLOT,
    IDC_BTN_NEW_SAVE,
    IDC_BTN_DUP_SAVE,
    IDC_BTN_DEL_SAVE,
    IDC_LABEL_SAVE_INFO,
    IDC_COMBO_LANGUAGE,
    IDC_EDIT_PROFILE,

    // Tab 1: Graphics
    IDC_COMBO_DISPLAY_MODE = 300,
    IDC_COMBO_MONITOR,
    IDC_COMBO_OUT_RES,
    IDC_COMBO_INT_RES,
    IDC_COMBO_UPSCALE,
    IDC_COMBO_MSAA,
    IDC_COMBO_AF,
    IDC_COMBO_FPS,
    IDC_COMBO_GPU,
    IDC_CHK_SMAA,
    IDC_CHK_VSYNC,
    IDC_CHK_SHOW_FPS,

    // Tab 2: Audio
    IDC_CHK_AUDIO_ENABLED = 400,
    IDC_SLIDER_VOLUME,
    IDC_LABEL_VOLUME_VAL,
    IDC_BTN_VOL_MINUS,
    IDC_BTN_VOL_PLUS,

    // Tab 3: Controls
    IDC_COMBO_GAMEPAD_MODE = 500,
    IDC_SLIDER_MOUSE_SENS,
    IDC_LABEL_MOUSE_VAL,
    IDC_BTN_SENS_MINUS,
    IDC_BTN_SENS_PLUS,
    IDC_CHK_INVERT_Y,
    IDC_CHK_CONTROLS_OVERLAY,
    IDC_BTN_RESET_KEYS = 510,
    IDC_LABEL_CONTROLS_TIP = 511,
    IDC_BTN_KEY_BASE = 520,

    // Tab 4: Achievements
    IDC_ACH_HEADER = 560,
    IDC_ACH_BTN_REFRESH,
    IDC_ACH_PROGRESS,
    IDC_ACH_STATS,
    IDC_ACH_LIST,

    // Bottom bar
    IDC_BTN_SAVE = 600,
    IDC_BTN_RESET,
    IDC_BTN_PLAY,
};

struct ResolutionPreset {
    const wchar_t *label;
    const char *mode;
    int width;
    int height;
    int scale;
};

constexpr ResolutionPreset kOutputResPresets[] = {
    {L"Desktop (Native)",   "Desktop", 1920, 1080, 0},
    {L"3840 x 2160 (4K)",   "Custom",  3840, 2160, 0},
    {L"2560 x 1440 (1440p)","Custom",  2560, 1440, 0},
    {L"1920 x 1080 (1080p)","Custom",  1920, 1080, 0},
    {L"1280 x 720 (720p)",  "Custom",  1280,  720, 0},
    {L"480 x 272 (PSP)",    "PSP",      480,  272, 0},
};

constexpr ResolutionPreset kInternalResPresets[] = {
    {L"Desktop (Native)",   "Desktop", 1920, 1080, 2},
    {L"3840 x 2160 (4K)",   "Custom",  3840, 2160, 2},
    {L"2560 x 1440 (1440p)","Custom",  2560, 1440, 2},
    {L"1920 x 1080 (1080p)","Custom",  1920, 1080, 2},
    {L"4x PSP (1920x1088)", "Scale",   1920, 1088, 4},
    {L"2x PSP (960x544)",   "Scale",    960,  544, 2},
    {L"PSP Native (480x272)","PSP",     480,  272, 1},
};

constexpr const wchar_t *kUpscaleLabels[] = {L"Bilinear", L"Nearest", L"FSR (AMD FidelityFX)", L"DLSS (RTX / FSR fallback)"};
constexpr const char    *kUpscaleValues[] = {"Bilinear",  "Nearest",  "FSR",                   "DLSS"};

constexpr const wchar_t *kMsaaLabels[] = {L"Off (1x)", L"2x MSAA", L"4x MSAA", L"8x MSAA"};
constexpr int            kMsaaValues[] = {1, 2, 4, 8};

constexpr const wchar_t *kAfLabels[] = {L"Off (1x)", L"4x", L"8x", L"16x"};
constexpr int            kAfValues[] = {1, 4, 8, 16};

constexpr const wchar_t *kFpsLabels[] = {
    L"Unlimited (Default)",
    L"60 FPS",
    L"120 FPS",
    L"240 FPS",
    L"30 FPS (PSP Original)",
};
constexpr int            kFpsValues[] = {0, 60, 120, 240, 30};

constexpr const wchar_t *kLangLabels[] = {L"English (en)", L"Spanish (es)", L"French (fr)", L"German (de)", L"Italian (it)"};
constexpr const char    *kLangValues[] = {"en", "es", "fr", "de", "it"};

std::wstring utf8_to_wide(const std::string &s) {
    if (s.empty()) return {};
    const int n = MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), nullptr, 0);
    std::wstring w(static_cast<std::size_t>(n), L'\0');
    MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), w.data(), n);
    return w;
}

std::string wide_to_utf8(const std::wstring &w) {
    if (w.empty()) return {};
    const int n = WideCharToMultiByte(CP_UTF8, 0, w.data(), static_cast<int>(w.size()), nullptr, 0, nullptr, nullptr);
    std::string s(static_cast<std::size_t>(n), '\0');
    WideCharToMultiByte(CP_UTF8, 0, w.data(), static_cast<int>(w.size()), s.data(), n, nullptr, nullptr);
    return s;
}

std::filesystem::path executable_dir() {
    std::wstring buf(MAX_PATH, L'\0');
    DWORD n = 0;
    while ((n = GetModuleFileNameW(nullptr, buf.data(), static_cast<DWORD>(buf.size()))) == buf.size()) {
        buf.resize(buf.size() * 2);
    }
    buf.resize(n);
    return std::filesystem::path(buf).parent_path();
}

std::vector<std::wstring> enumerate_monitor_labels() {
    std::vector<std::wstring> out;
    out.push_back(L"Primary Monitor (Default)");
    const auto mons = d76::enumerate_monitors();
    for (std::size_t i = 0; i < mons.size(); ++i) {
        out.push_back(d76::format_monitor_label(i, mons[i]));
    }
    return out;
}

std::vector<std::wstring> enumerate_gpus() {
    std::vector<std::wstring> out;
    out.push_back(L"Auto (Fastest GPU)");
    IDXGIFactory1 *factory = nullptr;
    if (SUCCEEDED(CreateDXGIFactory1(__uuidof(IDXGIFactory1), reinterpret_cast<void **>(&factory))) && factory) {
        IDXGIAdapter1 *adapter = nullptr;
        for (UINT idx = 0; factory->EnumAdapters1(idx, &adapter) != DXGI_ERROR_NOT_FOUND; ++idx) {
            DXGI_ADAPTER_DESC1 desc{};
            if (SUCCEEDED(adapter->GetDesc1(&desc))) {
                std::wstring label = std::to_wstring(idx) + L": " + desc.Description;
                out.push_back(std::move(label));
            }
            adapter->Release();
        }
        factory->Release();
    }
    return out;
}

struct RuntimePaths {
    std::filesystem::path root_dir;
    std::filesystem::path data_dir;      // holds disc/, movies/, audio/
    std::filesystem::path bin_dir;       // holds driver76.exe (or PSPNative.exe), PSPNative.ini, SAVEDATA/
    std::filesystem::path game_exe;
    std::filesystem::path profile_json;
    std::filesystem::path pspnative_ini;
    std::filesystem::path launcher_ini;
};

RuntimePaths resolve_runtime_paths() {
    RuntimePaths p;
    p.root_dir = executable_dir();

    // Layout 1 (portable & installed release): <root>\Driver 76 ReLifted.exe + <root>\data\driver76.exe
    const auto portable_data = p.root_dir / "data";
    const auto portable_exe  = portable_data / "driver76.exe";
    const auto portable_alt  = portable_data / "PSPNative.exe";
    if (std::filesystem::is_regular_file(portable_exe) || std::filesystem::is_regular_file(portable_alt)) {
        p.data_dir = portable_data;
        p.bin_dir  = portable_data;
        p.game_exe = std::filesystem::is_regular_file(portable_exe) ? portable_exe : portable_alt;
        p.profile_json = portable_data / "profiles" / "ULES00740.json";
        p.pspnative_ini = portable_data / "PSPNative.ini";
        p.launcher_ini  = portable_data / "launcher.ini";
        return p;
    }

    // Layout 2 (source repo development): <repo>\build\native\bin\PSPNative.exe + <repo>\build\disc\...
    auto repo = p.root_dir;
    for (int up = 0; up < 4; ++up) {
        if (std::filesystem::is_regular_file(repo / "profiles" / "ULES00740.json")) break;
        if (repo.has_parent_path()) repo = repo.parent_path();
    }
    p.data_dir = repo / "build";
    p.bin_dir  = repo / "build" / "native" / "bin";
    p.game_exe = p.bin_dir / "PSPNative.exe";
    p.profile_json = repo / "profiles" / "ULES00740.json";
    p.pspnative_ini = p.bin_dir / "PSPNative.ini";
    p.launcher_ini  = p.bin_dir / "launcher.ini";
    return p;
}

struct ProgressPayload {
    int percent = 0;
    std::wstring message;
};

struct WorkResult {
    bool ok = false;
    std::wstring message;
    d76::DiscStatus status;
};

struct AppState {
    HWND hwnd = nullptr;
    HFONT font_ui = nullptr;
    HFONT font_bold = nullptr;
    HFONT font_title = nullptr;
    HFONT font_mono = nullptr;
    HBRUSH brush_bg = nullptr;
    HBRUSH brush_panel = nullptr;
    HBITMAP logo_bmp = nullptr;
    int logo_w = 0;
    int logo_h = 0;

    RuntimePaths paths;
    d76::DiscProfile profile;
    bool profile_loaded = false;
    d76::DiscStatus disc_status;
    d76::LauncherSettings settings;
    std::vector<std::wstring> gpus;
    std::vector<std::wstring> monitors;
    std::vector<d76::SaveSlot> save_slots;
    d76::AchievementStore active_achievements;
    d76::SaveProgress active_save_progress;

    int active_tab = 0;
    int rebinding_idx = -1;
    static constexpr int kTabCount = 5;
    std::vector<HWND> tab_controls[kTabCount];
    std::atomic<bool> busy{false};
    std::thread worker;
};

AppState *g_app = nullptr;

int scale_dpi(HWND hwnd, int px) {
    const UINT dpi = hwnd ? GetDpiForWindow(hwnd) : 96u;
    return MulDiv(px, static_cast<int>(dpi), 96);
}

void set_font(HWND ctrl, HFONT font) {
    SendMessageW(ctrl, WM_SETFONT, reinterpret_cast<WPARAM>(font), TRUE);
}

HWND add_ctrl(AppState &app, int tab, const wchar_t *cls, const wchar_t *text,
              DWORD style, int x, int y, int w, int h, int id = 0, DWORD ex = 0, HFONT font = nullptr) {
    HWND c = CreateWindowExW(ex, cls, text, WS_CHILD | WS_VISIBLE | style,
                             scale_dpi(app.hwnd, x), scale_dpi(app.hwnd, y),
                             scale_dpi(app.hwnd, w), scale_dpi(app.hwnd, h),
                             app.hwnd, reinterpret_cast<HMENU>(static_cast<INT_PTR>(id)),
                             GetModuleHandleW(nullptr), nullptr);
    set_font(c, font ? font : app.font_ui);
    if (tab >= 0 && tab < AppState::kTabCount) app.tab_controls[tab].push_back(c);
    return c;
}

constexpr wchar_t kDefaultControlsTip[] =
    L"Mouse & Right Stick move camera on foot & in vehicles (click window to lock cursor, Alt+Tab to unlock). Gamepad: L3 or A+B = Horn.";

void refresh_keybind_buttons(AppState &app) {
    for (int i = 0; i < static_cast<int>(d76::kKeyActionCount); ++i) {
        const auto action = static_cast<d76::KeyAction>(i);
        const std::wstring text = (app.rebinding_idx == i)
            ? L"[ Press a key... ]"
            : d76::vk_to_display_name(app.settings.key_bindings[action]);
        SetDlgItemTextW(app.hwnd, IDC_BTN_KEY_BASE + i, text.c_str());
    }
}

void cancel_rebind(AppState &app, const wchar_t *tip = kDefaultControlsTip) {
    if (app.rebinding_idx < 0) return;
    app.rebinding_idx = -1;
    refresh_keybind_buttons(app);
    if (tip) SetDlgItemTextW(app.hwnd, IDC_LABEL_CONTROLS_TIP, tip);
}

void finish_rebind(AppState &app, int vk) {
    if (app.rebinding_idx < 0 || vk <= 0 || vk > 254) return;
    const int idx = app.rebinding_idx;
    const int prev_vk = app.settings.key_bindings.vk[static_cast<std::size_t>(idx)];
    int swapped_idx = -1;
    for (int j = 0; j < static_cast<int>(d76::kKeyActionCount); ++j) {
        if (j != idx && app.settings.key_bindings.vk[static_cast<std::size_t>(j)] == vk) {
            app.settings.key_bindings.vk[static_cast<std::size_t>(j)] = prev_vk;
            swapped_idx = j;
            break;
        }
    }
    app.settings.key_bindings.vk[static_cast<std::size_t>(idx)] = vk;
    app.rebinding_idx = -1;
    refresh_keybind_buttons(app);

    std::wstring label = d76::key_action_label(static_cast<d76::KeyAction>(idx));
    if (!label.empty() && label.back() == L':') label.pop_back();
    std::wstring msg = L"Bound " + label + L" to " + d76::vk_to_display_name(vk);
    if (swapped_idx >= 0) {
        std::wstring other = d76::key_action_label(static_cast<d76::KeyAction>(swapped_idx));
        if (!other.empty() && other.back() == L':') other.pop_back();
        msg += L" (swapped with " + other + L")";
    }
    msg += L".";
    SetDlgItemTextW(app.hwnd, IDC_LABEL_CONTROLS_TIP, msg.c_str());
}

int resolve_vk_from_keymsg(WPARAM wParam, LPARAM lParam) {
    const int vk = static_cast<int>(wParam);
    const UINT scancode = static_cast<UINT>((lParam >> 16) & 0xFFu);
    const bool extended = (lParam & (1LL << 24)) != 0;
    if (vk == VK_SHIFT) {
        const UINT mapped = MapVirtualKeyW(scancode, MAPVK_VSC_TO_VK_EX);
        return mapped ? static_cast<int>(mapped) : VK_LSHIFT;
    }
    if (vk == VK_CONTROL) return extended ? VK_RCONTROL : VK_LCONTROL;
    if (vk == VK_MENU)    return extended ? VK_RMENU : VK_LMENU;
    return vk;
}

void show_tab(AppState &app, int tab) {
    if (tab != 3 && app.rebinding_idx >= 0) cancel_rebind(app);
    app.active_tab = tab;
    for (int t = 0; t < AppState::kTabCount; ++t) {
        const int cmd = (t == tab) ? SW_SHOW : SW_HIDE;
        for (HWND c : app.tab_controls[t]) ShowWindow(c, cmd);
    }
    InvalidateRect(app.hwnd, nullptr, TRUE);
}

void apply_settings_to_ui(AppState &app) {
    const auto &s = app.settings;

    // Language
    int lang_idx = 0;
    for (int i = 0; i < 5; ++i) {
        if (s.language == kLangValues[i]) { lang_idx = i; break; }
    }
    SendDlgItemMessageW(app.hwnd, IDC_COMBO_LANGUAGE, CB_SETCURSEL, lang_idx, 0);
    SetDlgItemTextW(app.hwnd, IDC_EDIT_PROFILE, utf8_to_wide(s.profile_name).c_str());

    // Display mode & monitor
    SendDlgItemMessageW(app.hwnd, IDC_COMBO_DISPLAY_MODE, CB_SETCURSEL, s.fullscreen ? 0 : 1, 0);
    const int mon_idx = (s.monitor >= 0 && static_cast<std::size_t>(s.monitor + 1) < app.monitors.size()) ? (s.monitor + 1) : 0;
    SendDlgItemMessageW(app.hwnd, IDC_COMBO_MONITOR, CB_SETCURSEL, mon_idx, 0);

    // Output resolution
    int out_idx = 0;
    for (int i = 0; i < static_cast<int>(std::size(kOutputResPresets)); ++i) {
        const auto &r = kOutputResPresets[i];
        if (s.resolution_mode == r.mode && (s.resolution_mode != "Custom" || (s.width == r.width && s.height == r.height))) {
            out_idx = i;
            break;
        }
    }
    SendDlgItemMessageW(app.hwnd, IDC_COMBO_OUT_RES, CB_SETCURSEL, out_idx, 0);

    // Internal resolution
    int int_idx = 0;
    for (int i = 0; i < static_cast<int>(std::size(kInternalResPresets)); ++i) {
        const auto &r = kInternalResPresets[i];
        if (s.internal_resolution_mode == r.mode &&
            ((s.internal_resolution_mode == "Custom" && s.internal_width == r.width && s.internal_height == r.height) ||
             (s.internal_resolution_mode == "Scale" && s.internal_scale == r.scale) ||
             (s.internal_resolution_mode == "Desktop") ||
             (s.internal_resolution_mode == "PSP"))) {
            int_idx = i;
            break;
        }
    }
    SendDlgItemMessageW(app.hwnd, IDC_COMBO_INT_RES, CB_SETCURSEL, int_idx, 0);

    // Upscale filter
    int up_idx = 0;
    for (int i = 0; i < static_cast<int>(std::size(kUpscaleValues)); ++i) {
        if (s.upscale_filter == kUpscaleValues[i]) { up_idx = i; break; }
    }
    SendDlgItemMessageW(app.hwnd, IDC_COMBO_UPSCALE, CB_SETCURSEL, up_idx, 0);

    // MSAA
    int msaa_idx = 0;
    for (int i = 0; i < static_cast<int>(std::size(kMsaaValues)); ++i) {
        if (s.msaa == kMsaaValues[i]) { msaa_idx = i; break; }
    }
    SendDlgItemMessageW(app.hwnd, IDC_COMBO_MSAA, CB_SETCURSEL, msaa_idx, 0);

    // Anisotropic filtering
    int af_idx = 0;
    for (int i = 0; i < static_cast<int>(std::size(kAfValues)); ++i) {
        if (s.anisotropic_filtering == kAfValues[i]) { af_idx = i; break; }
    }
    SendDlgItemMessageW(app.hwnd, IDC_COMBO_AF, CB_SETCURSEL, af_idx, 0);

    // FPS
    int fps_idx = 0;
    for (int i = 0; i < static_cast<int>(std::size(kFpsValues)); ++i) {
        if (s.frame_rate == kFpsValues[i]) { fps_idx = i; break; }
    }
    SendDlgItemMessageW(app.hwnd, IDC_COMBO_FPS, CB_SETCURSEL, fps_idx, 0);

    // GPU adapter
    int gpu_idx = (s.adapter >= 0 && static_cast<std::size_t>(s.adapter + 1) < app.gpus.size()) ? (s.adapter + 1) : 0;
    SendDlgItemMessageW(app.hwnd, IDC_COMBO_GPU, CB_SETCURSEL, gpu_idx, 0);

    CheckDlgButton(app.hwnd, IDC_CHK_SMAA, s.smaa ? BST_CHECKED : BST_UNCHECKED);
    CheckDlgButton(app.hwnd, IDC_CHK_VSYNC, s.vsync ? BST_CHECKED : BST_UNCHECKED);
    CheckDlgButton(app.hwnd, IDC_CHK_SHOW_FPS, s.show_fps ? BST_CHECKED : BST_UNCHECKED);

    // Audio
    CheckDlgButton(app.hwnd, IDC_CHK_AUDIO_ENABLED, s.audio_enabled ? BST_CHECKED : BST_UNCHECKED);
    SendDlgItemMessageW(app.hwnd, IDC_SLIDER_VOLUME, TBM_SETPOS, TRUE, s.audio_volume);
    SetDlgItemTextW(app.hwnd, IDC_LABEL_VOLUME_VAL, (std::to_wstring(s.audio_volume) + L"%").c_str());

    // Controls
    app.rebinding_idx = -1;
    refresh_keybind_buttons(app);
    SetDlgItemTextW(app.hwnd, IDC_LABEL_CONTROLS_TIP, kDefaultControlsTip);
    SendDlgItemMessageW(app.hwnd, IDC_COMBO_GAMEPAD_MODE, CB_SETCURSEL, s.modern_gamepad_triggers ? 1 : 0, 0);
    SendDlgItemMessageW(app.hwnd, IDC_SLIDER_MOUSE_SENS, TBM_SETPOS, TRUE, s.mouse_sensitivity);
    SetDlgItemTextW(app.hwnd, IDC_LABEL_MOUSE_VAL, std::to_wstring(s.mouse_sensitivity).c_str());
    CheckDlgButton(app.hwnd, IDC_CHK_INVERT_Y, s.invert_camera_y ? BST_CHECKED : BST_UNCHECKED);
    CheckDlgButton(app.hwnd, IDC_CHK_CONTROLS_OVERLAY, s.show_controls_overlay ? BST_CHECKED : BST_UNCHECKED);
}

void read_settings_from_ui(AppState &app) {
    auto &s = app.settings;

    const int lang_idx = static_cast<int>(SendDlgItemMessageW(app.hwnd, IDC_COMBO_LANGUAGE, CB_GETCURSEL, 0, 0));
    if (lang_idx >= 0 && lang_idx < 5) s.language = kLangValues[lang_idx];

    wchar_t name_buf[64]{};
    GetDlgItemTextW(app.hwnd, IDC_EDIT_PROFILE, name_buf, 64);
    std::string prof = wide_to_utf8(name_buf);
    while (!prof.empty() && std::isspace(static_cast<unsigned char>(prof.front()))) prof.erase(prof.begin());
    while (!prof.empty() && std::isspace(static_cast<unsigned char>(prof.back()))) prof.pop_back();
    if (prof.empty()) prof = "Player";
    if (prof.size() > 19) prof.resize(19);
    s.profile_name = prof;

    s.fullscreen = (SendDlgItemMessageW(app.hwnd, IDC_COMBO_DISPLAY_MODE, CB_GETCURSEL, 0, 0) == 0);
    const int mon_idx = static_cast<int>(SendDlgItemMessageW(app.hwnd, IDC_COMBO_MONITOR, CB_GETCURSEL, 0, 0));
    s.monitor = (mon_idx > 0) ? (mon_idx - 1) : -1;

    const int out_idx = static_cast<int>(SendDlgItemMessageW(app.hwnd, IDC_COMBO_OUT_RES, CB_GETCURSEL, 0, 0));
    if (out_idx >= 0 && out_idx < static_cast<int>(std::size(kOutputResPresets))) {
        s.resolution_mode = kOutputResPresets[out_idx].mode;
        s.width = kOutputResPresets[out_idx].width;
        s.height = kOutputResPresets[out_idx].height;
    }

    const int int_idx = static_cast<int>(SendDlgItemMessageW(app.hwnd, IDC_COMBO_INT_RES, CB_GETCURSEL, 0, 0));
    if (int_idx >= 0 && int_idx < static_cast<int>(std::size(kInternalResPresets))) {
        s.internal_resolution_mode = kInternalResPresets[int_idx].mode;
        s.internal_width = kInternalResPresets[int_idx].width;
        s.internal_height = kInternalResPresets[int_idx].height;
        s.internal_scale = kInternalResPresets[int_idx].scale;
    }

    const int up_idx = static_cast<int>(SendDlgItemMessageW(app.hwnd, IDC_COMBO_UPSCALE, CB_GETCURSEL, 0, 0));
    if (up_idx >= 0 && up_idx < static_cast<int>(std::size(kUpscaleValues))) s.upscale_filter = kUpscaleValues[up_idx];

    const int msaa_idx = static_cast<int>(SendDlgItemMessageW(app.hwnd, IDC_COMBO_MSAA, CB_GETCURSEL, 0, 0));
    if (msaa_idx >= 0 && msaa_idx < static_cast<int>(std::size(kMsaaValues))) s.msaa = kMsaaValues[msaa_idx];

    const int af_idx = static_cast<int>(SendDlgItemMessageW(app.hwnd, IDC_COMBO_AF, CB_GETCURSEL, 0, 0));
    if (af_idx >= 0 && af_idx < static_cast<int>(std::size(kAfValues))) s.anisotropic_filtering = kAfValues[af_idx];

    const int fps_idx = static_cast<int>(SendDlgItemMessageW(app.hwnd, IDC_COMBO_FPS, CB_GETCURSEL, 0, 0));
    if (fps_idx >= 0 && fps_idx < static_cast<int>(std::size(kFpsValues))) s.frame_rate = kFpsValues[fps_idx];

    const int gpu_idx = static_cast<int>(SendDlgItemMessageW(app.hwnd, IDC_COMBO_GPU, CB_GETCURSEL, 0, 0));
    s.adapter = (gpu_idx > 0) ? (gpu_idx - 1) : -1;

    s.smaa = (IsDlgButtonChecked(app.hwnd, IDC_CHK_SMAA) == BST_CHECKED);
    s.vsync = (IsDlgButtonChecked(app.hwnd, IDC_CHK_VSYNC) == BST_CHECKED);
    s.show_fps = (IsDlgButtonChecked(app.hwnd, IDC_CHK_SHOW_FPS) == BST_CHECKED);

    s.audio_enabled = (IsDlgButtonChecked(app.hwnd, IDC_CHK_AUDIO_ENABLED) == BST_CHECKED);
    s.audio_volume = static_cast<int>(SendDlgItemMessageW(app.hwnd, IDC_SLIDER_VOLUME, TBM_GETPOS, 0, 0));

    s.modern_gamepad_triggers = (SendDlgItemMessageW(app.hwnd, IDC_COMBO_GAMEPAD_MODE, CB_GETCURSEL, 0, 0) == 1);
    s.mouse_sensitivity = static_cast<int>(SendDlgItemMessageW(app.hwnd, IDC_SLIDER_MOUSE_SENS, TBM_GETPOS, 0, 0));
    s.invert_camera_y = (IsDlgButtonChecked(app.hwnd, IDC_CHK_INVERT_Y) == BST_CHECKED);
    s.show_controls_overlay = (IsDlgButtonChecked(app.hwnd, IDC_CHK_CONTROLS_OVERLAY) == BST_CHECKED);
}

void save_all_settings(AppState &app) {
    read_settings_from_ui(app);
    if (!app.settings.active_save_slot.empty()) {
        d76::update_save_slot_profile_name(app.paths.bin_dir, app.settings.active_save_slot, app.settings.profile_name);
        for (auto &slot : app.save_slots) {
            if (slot.id == app.settings.active_save_slot) {
                slot.profile_name = app.settings.profile_name;
                break;
            }
        }
    }
    d76::save_pspnative_ini(app.paths.pspnative_ini, app.settings);
    d76::save_launcher_ini(app.paths.launcher_ini, app.settings);
}

const d76::SaveSlot *active_save_slot(const AppState &app) {
    if (app.save_slots.empty()) return nullptr;
    for (const auto &slot : app.save_slots) {
        if (slot.id == app.settings.active_save_slot) return &slot;
    }
    return &app.save_slots.front();
}

void refresh_achievements_ui(AppState &app, bool resync_disk) {
    const d76::SaveSlot *slot = active_save_slot(app);
    if (slot && resync_disk) {
        d76::sync_achievements_for_save_root(slot->path, app.active_achievements, app.active_save_progress);
    } else if (!slot) {
        app.active_achievements = d76::AchievementStore{};
        app.active_save_progress = d76::SaveProgress{};
    }

    const int lang_idx = d76::language_code_to_index(app.settings.language);
    const std::size_t unlocked = app.active_achievements.unlocked_count();
    const int pct = static_cast<int>((unlocked * 100u) / d76::kAchievementCount);

    const std::wstring slot_label = slot ? utf8_to_wide(slot->display_name) : L"Default";
    const std::wstring hdr = L"Playthrough: " + slot_label + L"   |   " +
                             std::to_wstring(unlocked) + L" / " +
                             std::to_wstring(d76::kAchievementCount) +
                             L" Unlocked (" + std::to_wstring(pct) + L"%)";
    SetDlgItemTextW(app.hwnd, IDC_ACH_HEADER, hdr.c_str());
    SendDlgItemMessageW(app.hwnd, IDC_ACH_PROGRESS, PBM_SETPOS, pct, 0);

    std::wstring stats_text;
    const auto &p = app.active_save_progress;
    if (p.valid) {
        stats_text = L"Profile: " + utf8_to_wide(p.profile_name) +
                     L"  |  Story: " + std::to_wstring(p.story_missions_completed) + L"/" +
                     std::to_wstring(d76::kTotalStoryMissions) +
                     L" (Ch " + std::to_wstring(p.current_chapter) + L")" +
                     L"  |  Side Jobs: " + std::to_wstring(p.side_missions_completed) +
                     L"  |  Stars: " + std::to_wstring(p.stars_collected) + L"/" +
                     std::to_wstring(d76::kTotalStars) +
                     L"  |  Garage: " + std::to_wstring(p.garage_vehicles) +
                     L"  |  Cash: $" + std::to_wstring(p.cash);
    } else {
        stats_text = L"No saved progress yet in this playthrough. Create a profile or load an existing save to sync achievements.";
    }
    SetDlgItemTextW(app.hwnd, IDC_ACH_STATS, stats_text.c_str());

    HWND lv = GetDlgItem(app.hwnd, IDC_ACH_LIST);
    if (!lv) return;
    SendMessageW(lv, WM_SETREDRAW, FALSE, 0);
    ListView_DeleteAllItems(lv);

    for (std::size_t i = 0u; i < d76::kAchievementCount; ++i) {
        const auto id = static_cast<d76::AchievementId>(i);
        const auto &def = d76::achievement_def(id);
        const auto &st = app.active_achievements.entries[i];

        std::wstring col_status = st.unlocked ? L"Unlocked" : L"Locked";
        std::wstring col_title = utf8_to_wide(d76::achievement_title(id, lang_idx));
        std::wstring col_desc = utf8_to_wide(d76::achievement_desc(id, lang_idx));
        std::wstring col_prog;
        if (st.unlocked) {
            std::string ts = st.unlocked_at;
            if (ts.size() >= 16u) ts.resize(16u); // "YYYY-MM-DD HH:MM"
            col_prog = ts.empty() ? L"Completed" : utf8_to_wide(ts);
        } else {
            const std::uint32_t cur = std::min(d76::achievement_current_value(id, p), def.target);
            if (id == d76::AchievementId::Cash10000) {
                col_prog = L"$" + std::to_wstring(cur) + L" / $" + std::to_wstring(def.target);
            } else {
                col_prog = std::to_wstring(cur) + L" / " + std::to_wstring(def.target);
            }
        }

        LVITEMW item{};
        item.mask = LVIF_TEXT;
        item.iItem = static_cast<int>(i);
        item.iSubItem = 0;
        item.pszText = col_status.data();
        ListView_InsertItem(lv, &item);
        ListView_SetItemText(lv, static_cast<int>(i), 1, col_title.data());
        ListView_SetItemText(lv, static_cast<int>(i), 2, col_desc.data());
        ListView_SetItemText(lv, static_cast<int>(i), 3, col_prog.data());
    }
    SendMessageW(lv, WM_SETREDRAW, TRUE, 0);
    InvalidateRect(lv, nullptr, TRUE);
}

void update_save_slot_info_ui(AppState &app) {
    const d76::SaveSlot *slot = active_save_slot(app);
    if (!slot) return;
    refresh_achievements_ui(app, true);
    const std::wstring rel = slot->is_default
        ? L"SAVEDATA"
        : (L"SAVEDATA_SLOTS\\" + utf8_to_wide(slot->id));
    const std::size_t ach_n = app.active_achievements.unlocked_count();
    std::wstring info = L"Folder: " + rel + L"   |   " + utf8_to_wide(slot->last_modified_label) +
                        L"   |   Achievements: " + std::to_wstring(ach_n) + L"/" +
                        std::to_wstring(d76::kAchievementCount);
    SetDlgItemTextW(app.hwnd, IDC_LABEL_SAVE_INFO, info.c_str());
    EnableWindow(GetDlgItem(app.hwnd, IDC_BTN_DEL_SAVE), !app.busy.load() && !slot->is_default);
}

void refresh_save_slots_ui(AppState &app, bool sync_profile_edit) {
    app.save_slots = d76::list_save_slots(app.paths.bin_dir, app.settings.profile_name);
    HWND cb = GetDlgItem(app.hwnd, IDC_COMBO_SAVE_SLOT);
    if (!cb) return;
    SendMessageW(cb, CB_RESETCONTENT, 0, 0);
    int selected = 0;
    bool found = false;
    for (int i = 0; i < static_cast<int>(app.save_slots.size()); ++i) {
        const std::wstring label = utf8_to_wide(d76::format_save_slot_combo_label(app.save_slots[static_cast<std::size_t>(i)]));
        SendMessageW(cb, CB_ADDSTRING, 0, reinterpret_cast<LPARAM>(label.c_str()));
        if (app.save_slots[static_cast<std::size_t>(i)].id == app.settings.active_save_slot) {
            selected = i;
            found = true;
        }
    }
    if (!found) {
        app.settings.active_save_slot.clear();
        selected = 0;
    }
    SendMessageW(cb, CB_SETCURSEL, selected, 0);
    if (sync_profile_edit && !app.save_slots.empty()) {
        const auto &slot = app.save_slots[static_cast<std::size_t>(selected)];
        if (!slot.is_default && !slot.profile_name.empty()) {
            app.settings.profile_name = slot.profile_name;
            SetDlgItemTextW(app.hwnd, IDC_EDIT_PROFILE, utf8_to_wide(slot.profile_name).c_str());
        }
    }
    update_save_slot_info_ui(app);
}

struct NamePromptState {
    HWND edit = nullptr;
    bool accepted = false;
    std::wstring result;
    bool closed = false;
};

LRESULT CALLBACK name_prompt_wndproc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam) {
    auto *st = reinterpret_cast<NamePromptState *>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    switch (msg) {
    case WM_COMMAND: {
        const int id = LOWORD(wParam);
        if (st && (id == IDOK || id == IDCANCEL)) {
            if (id == IDOK) {
                wchar_t buf[128]{};
                GetWindowTextW(st->edit, buf, 128);
                st->result = buf;
                st->accepted = true;
            }
            st->closed = true;
            DestroyWindow(hwnd);
            return 0;
        }
        break;
    }
    case WM_CLOSE:
        if (st) st->closed = true;
        DestroyWindow(hwnd);
        return 0;
    }
    return DefWindowProcW(hwnd, msg, wParam, lParam);
}

bool prompt_playthrough_name(AppState &app, const wchar_t *title, const wchar_t *prompt,
                             const std::wstring &initial_text, std::string &out_name) {
    static bool registered = false;
    constexpr wchar_t kPromptClass[] = L"Driver76SavePromptDlg";
    HINSTANCE hInst = GetModuleHandleW(nullptr);
    if (!registered) {
        WNDCLASSEXW wc{};
        wc.cbSize = sizeof(wc);
        wc.lpfnWndProc = name_prompt_wndproc;
        wc.hInstance = hInst;
        wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
        wc.hbrBackground = reinterpret_cast<HBRUSH>(COLOR_WINDOW + 1);
        wc.lpszClassName = kPromptClass;
        RegisterClassExW(&wc);
        registered = true;
    }

    const int w = scale_dpi(app.hwnd, 360);
    const int h = scale_dpi(app.hwnd, 150);
    RECT pr{};
    GetWindowRect(app.hwnd, &pr);
    const int x = pr.left + ((pr.right - pr.left) - w) / 2;
    const int y = pr.top + ((pr.bottom - pr.top) - h) / 2;

    NamePromptState st{};
    HWND dlg = CreateWindowExW(WS_EX_DLGMODALFRAME, kPromptClass, title,
                               WS_POPUP | WS_CAPTION | WS_SYSMENU | WS_VISIBLE,
                               x, y, w, h, app.hwnd, nullptr, hInst, nullptr);
    if (!dlg) return false;
    SetWindowLongPtrW(dlg, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(&st));
    const BOOL dark_bar = TRUE;
    DwmSetWindowAttribute(dlg, 20, &dark_bar, sizeof(dark_bar));

    HWND lbl = CreateWindowExW(0, L"STATIC", prompt, WS_CHILD | WS_VISIBLE,
                               scale_dpi(app.hwnd, 16), scale_dpi(app.hwnd, 14),
                               scale_dpi(app.hwnd, 316), scale_dpi(app.hwnd, 20),
                               dlg, nullptr, hInst, nullptr);
    set_font(lbl, app.font_ui);

    st.edit = CreateWindowExW(WS_EX_CLIENTEDGE, L"EDIT", initial_text.c_str(),
                              WS_CHILD | WS_VISIBLE | WS_TABSTOP | ES_AUTOHSCROLL,
                              scale_dpi(app.hwnd, 16), scale_dpi(app.hwnd, 40),
                              scale_dpi(app.hwnd, 316), scale_dpi(app.hwnd, 24),
                              dlg, reinterpret_cast<HMENU>(static_cast<INT_PTR>(1001)), hInst, nullptr);
    set_font(st.edit, app.font_ui);
    SendMessageW(st.edit, EM_SETLIMITTEXT, 32, 0);
    SendMessageW(st.edit, EM_SETSEL, 0, -1);

    HWND btn_ok = CreateWindowExW(0, L"BUTTON", L"OK", WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_DEFPUSHBUTTON,
                                  scale_dpi(app.hwnd, 166), scale_dpi(app.hwnd, 78),
                                  scale_dpi(app.hwnd, 78), scale_dpi(app.hwnd, 26),
                                  dlg, reinterpret_cast<HMENU>(static_cast<INT_PTR>(IDOK)), hInst, nullptr);
    set_font(btn_ok, app.font_bold);

    HWND btn_cancel = CreateWindowExW(0, L"BUTTON", L"Cancel", WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_PUSHBUTTON,
                                      scale_dpi(app.hwnd, 254), scale_dpi(app.hwnd, 78),
                                      scale_dpi(app.hwnd, 78), scale_dpi(app.hwnd, 26),
                                      dlg, reinterpret_cast<HMENU>(static_cast<INT_PTR>(IDCANCEL)), hInst, nullptr);
    set_font(btn_cancel, app.font_ui);

    EnableWindow(app.hwnd, FALSE);
    SetFocus(st.edit);

    MSG msg{};
    while (!st.closed && GetMessageW(&msg, nullptr, 0, 0) > 0) {
        if (msg.message == WM_KEYDOWN && msg.wParam == VK_ESCAPE) {
            SendMessageW(dlg, WM_COMMAND, IDCANCEL, 0);
            continue;
        }
        if (msg.message == WM_KEYDOWN && msg.wParam == VK_RETURN) {
            SendMessageW(dlg, WM_COMMAND, IDOK, 0);
            continue;
        }
        if (!IsDialogMessageW(dlg, &msg)) {
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
    }
    EnableWindow(app.hwnd, TRUE);
    SetForegroundWindow(app.hwnd);

    if (!st.accepted) return false;
    std::string utf8 = wide_to_utf8(st.result);
    while (!utf8.empty() && std::isspace(static_cast<unsigned char>(utf8.front()))) utf8.erase(utf8.begin());
    while (!utf8.empty() && std::isspace(static_cast<unsigned char>(utf8.back()))) utf8.pop_back();
    if (utf8.empty()) return false;
    out_name = std::move(utf8);
    return true;
}

std::wstring read_last_runtime_error_line(const std::filesystem::path &bin_dir) {
    const auto crash_path = bin_dir / "PSPNative_crash.txt";
    std::error_code ec;
    if (std::filesystem::is_regular_file(crash_path, ec) && std::filesystem::file_size(crash_path, ec) > 0) {
        std::ifstream in(crash_path);
        std::string line, out;
        int count = 0;
        while (std::getline(in, line) && count < 4) {
            if (!line.empty() && line.back() == '\r') line.pop_back();
            if (!line.empty()) {
                if (!out.empty()) out += "\n";
                out += line;
                ++count;
            }
        }
        if (!out.empty()) return utf8_to_wide(out);
    }
    const auto log_path = bin_dir / "PSPNative.log";
    if (std::filesystem::is_regular_file(log_path, ec)) {
        std::ifstream in(log_path);
        std::string line, last_err;
        while (std::getline(in, line)) {
            if (!line.empty() && line.back() == '\r') line.pop_back();
            if (line.find("runtime stop:") != std::string::npos ||
                line.find("exception:") != std::string::npos ||
                line.find("terminate:") != std::string::npos) {
                last_err = line;
            }
        }
        if (!last_err.empty()) {
            if (last_err.find("Display window closed by the user") != std::string::npos) return {};
            return utf8_to_wide(last_err);
        }
    }
    return {};
}

void set_busy(AppState &app, bool busy) {
    app.busy.store(busy);
    EnableWindow(GetDlgItem(app.hwnd, IDC_BTN_SELECT_ISO), !busy);
    EnableWindow(GetDlgItem(app.hwnd, IDC_BTN_VERIFY), !busy);
    EnableWindow(GetDlgItem(app.hwnd, IDC_COMBO_SAVE_SLOT), !busy);
    EnableWindow(GetDlgItem(app.hwnd, IDC_BTN_NEW_SAVE), !busy);
    EnableWindow(GetDlgItem(app.hwnd, IDC_BTN_DUP_SAVE), !busy);
    const d76::SaveSlot *slot = active_save_slot(app);
    EnableWindow(GetDlgItem(app.hwnd, IDC_BTN_DEL_SAVE), !busy && slot && !slot->is_default);
    EnableWindow(GetDlgItem(app.hwnd, IDC_BTN_PLAY), !busy);
    EnableWindow(GetDlgItem(app.hwnd, IDC_BTN_SAVE), !busy);
    EnableWindow(GetDlgItem(app.hwnd, IDC_BTN_RESET), !busy);
}

void refresh_disc_status_ui(AppState &app) {
    if (!app.profile_loaded) {
        SetDlgItemTextW(app.hwnd, IDC_DISC_STATUS, L"Missing disc profile (data\\profiles\\ULES00740.json).");
        return;
    }
    SetDlgItemTextW(app.hwnd, IDC_DISC_STATUS, utf8_to_wide(app.disc_status.summary).c_str());
    InvalidateRect(app.hwnd, nullptr, TRUE);
}

void start_iso_extraction(AppState &app, const std::filesystem::path &iso_path) {
    if (app.busy.load() || !app.profile_loaded) return;
    if (app.worker.joinable()) app.worker.join();
    set_busy(app, true);
    SendDlgItemMessageW(app.hwnd, IDC_PROGRESS, PBM_SETPOS, 0, 0);
    SetDlgItemTextW(app.hwnd, IDC_PROGRESS_LABEL, L"Starting ISO verification...");

    app.settings.last_iso_path = wide_to_utf8(iso_path.wstring());
    d76::save_launcher_ini(app.paths.launcher_ini, app.settings);

    const HWND hwnd = app.hwnd;
    const auto data_dir = app.paths.data_dir;
    const auto profile = app.profile;
    app.worker = std::thread([hwnd, iso_path, data_dir, profile]() {
        std::string err;
        const bool ok = d76::extract_iso_to_data(
            iso_path, data_dir, profile,
            [hwnd](int pct, const std::string &msg) {
                auto *p = new ProgressPayload{pct, utf8_to_wide(msg)};
                PostMessageW(hwnd, WM_EXTRACT_PROGRESS, 0, reinterpret_cast<LPARAM>(p));
            },
            err);
        auto *res = new WorkResult{};
        res->ok = ok;
        res->message = ok ? L"Driver '76 ULES-00740 v1.01 verified and extracted. Ready to play!"
                          : utf8_to_wide(err);
        res->status = d76::inspect_disc_data(data_dir, profile, false);
        PostMessageW(hwnd, WM_EXTRACT_DONE, 0, reinterpret_cast<LPARAM>(res));
    });
}

void prompt_select_iso(AppState &app) {
    if (app.busy.load()) return;
    wchar_t file_buf[4096]{};
    OPENFILENAMEW ofn{};
    ofn.lStructSize = sizeof(ofn);
    ofn.hwndOwner = app.hwnd;
    ofn.lpstrFilter = L"PSP Disc Images (*.iso)\0*.iso\0All Files (*.*)\0*.*\0";
    ofn.lpstrFile = file_buf;
    ofn.nMaxFile = static_cast<DWORD>(std::size(file_buf));
    ofn.lpstrTitle = L"Select your Driver '76 European PSP ISO (ULES-00740 v1.01)";
    ofn.Flags = OFN_FILEMUSTEXIST | OFN_PATHMUSTEXIST | OFN_HIDEREADONLY;
    if (GetOpenFileNameW(&ofn)) {
        start_iso_extraction(app, std::filesystem::path(file_buf));
    }
}

void start_verify_copy(AppState &app) {
    if (app.busy.load() || !app.profile_loaded) return;
    if (app.worker.joinable()) app.worker.join();
    set_busy(app, true);
    SetDlgItemTextW(app.hwnd, IDC_PROGRESS_LABEL, L"Verifying SHA-256 checksums of extracted files...");
    SendDlgItemMessageW(app.hwnd, IDC_PROGRESS, PBM_SETPOS, 35, 0);

    const HWND hwnd = app.hwnd;
    const auto data_dir = app.paths.data_dir;
    const auto profile = app.profile;
    app.worker = std::thread([hwnd, data_dir, profile]() {
        auto *res = new WorkResult{};
        res->status = d76::inspect_disc_data(data_dir, profile, true);
        res->ok = res->status.ready;
        res->message = res->ok
            ? L"All 15 disc files (SHA-256), 52 PMF movies, and 161 ATRAC3 tracks verified OK."
            : utf8_to_wide(res->status.summary);
        PostMessageW(hwnd, WM_VERIFY_DONE, 0, reinterpret_cast<LPARAM>(res));
    });
}

bool launch_game_process(AppState &app, bool hide_launcher, bool wait_for_game = false) {
    save_all_settings(app);
    if (!std::filesystem::is_regular_file(app.paths.game_exe)) {
        MessageBoxW(app.hwnd,
                    L"Game runtime executable (data\\driver76.exe) was not found.\nMake sure you extracted the full release folder.",
                    kAppTitle, MB_OK | MB_ICONERROR);
        return false;
    }
    if (!app.disc_status.ready) {
        const int choice = MessageBoxW(
            app.hwnd,
            L"Your Driver '76 European PSP ISO (ULES-00740 v1.01) has not been imported yet.\n\nSelect your ISO now?",
            kAppTitle, MB_YESNO | MB_ICONINFORMATION);
        if (choice == IDYES) prompt_select_iso(app);
        return false;
    }

    const auto boot_bin = app.paths.data_dir / "disc" / "PSP_GAME" / "SYSDIR" / "BOOT.BIN";
    const auto disc_dir = app.paths.data_dir / "disc";
    if (!std::filesystem::is_regular_file(boot_bin)) {
        MessageBoxW(app.hwnd, L"BOOT.BIN is missing from data\\disc. Select your ISO to re-extract.",
                    kAppTitle, MB_OK | MB_ICONERROR);
        return false;
    }

    SetEnvironmentVariableW(L"DRIVER76_LANGUAGE", utf8_to_wide(app.settings.language).c_str());
    SetEnvironmentVariableW(L"DRIVER76_PROFILE_NAME", utf8_to_wide(app.settings.profile_name).c_str());
    SetEnvironmentVariableW(L"DRIVER76_CONTROLS_OVERLAY", app.settings.show_controls_overlay ? L"1" : L"0");
    SetEnvironmentVariableW(L"DRIVER76_MONITOR", std::to_wstring(app.settings.monitor).c_str());
    if (const d76::SaveSlot *slot = active_save_slot(app)) {
        std::error_code ec;
        std::filesystem::create_directories(slot->path, ec);
        SetEnvironmentVariableW(L"DRIVER76_SAVEDATA_DIR", slot->path.c_str());
    } else {
        SetEnvironmentVariableW(L"DRIVER76_SAVEDATA_DIR", nullptr);
    }

    // Clear stale crash dump from an earlier session so we only report new crashes.
    {
        std::error_code ec;
        std::filesystem::remove(app.paths.bin_dir / "PSPNative_crash.txt", ec);
    }

    std::wstring cmd = L"\"" + app.paths.game_exe.wstring() + L"\" \"" +
                       boot_bin.wstring() + L"\" \"" + disc_dir.wstring() + L"\"";
    STARTUPINFOW si{};
    si.cb = sizeof(si);
    PROCESS_INFORMATION pi{};
    if (!CreateProcessW(app.paths.game_exe.c_str(), cmd.data(), nullptr, nullptr, FALSE,
                        0, nullptr, app.paths.bin_dir.c_str(), &si, &pi)) {
        MessageBoxW(app.hwnd, L"Failed to launch Driver '76 runtime.", kAppTitle, MB_OK | MB_ICONERROR);
        return false;
    }
    CloseHandle(pi.hThread);
    if (hide_launcher && app.hwnd) {
        ShowWindow(app.hwnd, SW_HIDE);
        WaitForSingleObject(pi.hProcess, INFINITE);
        DWORD exit_code = 0;
        GetExitCodeProcess(pi.hProcess, &exit_code);
        CloseHandle(pi.hProcess);
        refresh_save_slots_ui(app, false);
        ShowWindow(app.hwnd, SW_SHOW);
        SetForegroundWindow(app.hwnd);
        if (exit_code != 0) {
            const std::wstring err_line = read_last_runtime_error_line(app.paths.bin_dir);
            if (!err_line.empty() || exit_code != 4) {
                std::wstring msg = L"Driver '76 exited unexpectedly (code " + std::to_wstring(exit_code) + L").";
                if (!err_line.empty()) msg += L"\n\n" + err_line;
                msg += L"\n\nDetails were written to PSPNative.log in the game folder.";
                MessageBoxW(app.hwnd, msg.c_str(), kAppTitle, MB_OK | MB_ICONWARNING);
            }
        }
    } else {
        // Keep the shared launcher attached to this exact game session.
        if (wait_for_game) WaitForSingleObject(pi.hProcess, INFINITE);
        CloseHandle(pi.hProcess);
    }
    return true;
}

void create_ui(AppState &app) {
    // Tabs
    HWND tabs = CreateWindowExW(0, WC_TABCONTROLW, L"", WS_CHILD | WS_VISIBLE | WS_CLIPSIBLINGS,
                                scale_dpi(app.hwnd, 16), scale_dpi(app.hwnd, 82),
                                scale_dpi(app.hwnd, 668), scale_dpi(app.hwnd, 416),
                                app.hwnd, reinterpret_cast<HMENU>(static_cast<INT_PTR>(IDC_TABS)),
                                GetModuleHandleW(nullptr), nullptr);
    set_font(tabs, app.font_ui);

    const wchar_t *tab_names[] = {
        L"  Play & Disc  ", L"  Graphics  ", L"  Audio  ", L"  Controls  ", L"  Achievements  "
    };
    for (int i = 0; i < AppState::kTabCount; ++i) {
        TCITEMW tie{};
        tie.mask = TCIF_TEXT;
        tie.pszText = const_cast<wchar_t *>(tab_names[i]);
        TabCtrl_InsertItem(tabs, i, &tie);
    }

    // ---- Tab 0: Play & Disc ----
    add_ctrl(app, 0, L"STATIC", L"Game Copy (ULES-00740 v1.01 Europe)", 0, 34, 122, 340, 20, 0, 0, app.font_bold);
    add_ctrl(app, 0, L"STATIC", L"", SS_LEFT, 34, 146, 628, 38, IDC_DISC_STATUS);
    add_ctrl(app, 0, L"BUTTON", L"Select ISO...", BS_PUSHBUTTON, 34, 192, 140, 32, IDC_BTN_SELECT_ISO);
    add_ctrl(app, 0, L"BUTTON", L"Verify Copy", BS_PUSHBUTTON, 184, 192, 130, 32, IDC_BTN_VERIFY);
    add_ctrl(app, 0, L"BUTTON", L"Open Saves Folder", BS_PUSHBUTTON, 324, 192, 155, 32, IDC_BTN_OPEN_SAVES);

    HWND prog = add_ctrl(app, 0, PROGRESS_CLASSW, L"", PBS_SMOOTH, 34, 236, 628, 18, IDC_PROGRESS);
    SendMessageW(prog, PBM_SETRANGE, 0, MAKELPARAM(0, 100));
    add_ctrl(app, 0, L"STATIC", L"Ready.", 0, 34, 260, 628, 20, IDC_PROGRESS_LABEL);

    add_ctrl(app, 0, L"STATIC", L"Save Game / Playthrough", 0, 34, 286, 280, 20, 0, 0, app.font_bold);
    add_ctrl(app, 0, L"COMBOBOX", L"", CBS_DROPDOWNLIST | WS_VSCROLL, 34, 310, 340, 180, IDC_COMBO_SAVE_SLOT);
    add_ctrl(app, 0, L"BUTTON", L"New...", BS_PUSHBUTTON, 382, 309, 86, 26, IDC_BTN_NEW_SAVE);
    add_ctrl(app, 0, L"BUTTON", L"Duplicate", BS_PUSHBUTTON, 474, 309, 92, 26, IDC_BTN_DUP_SAVE);
    add_ctrl(app, 0, L"BUTTON", L"Delete", BS_PUSHBUTTON, 572, 309, 90, 26, IDC_BTN_DEL_SAVE);
    add_ctrl(app, 0, L"STATIC", L"", 0, 34, 340, 628, 18, IDC_LABEL_SAVE_INFO);

    add_ctrl(app, 0, L"STATIC", L"Game Preferences", 0, 34, 368, 250, 20, 0, 0, app.font_bold);
    add_ctrl(app, 0, L"STATIC", L"In-Game Language:", 0, 34, 396, 145, 22);
    HWND cb_lang = add_ctrl(app, 0, L"COMBOBOX", L"", CBS_DROPDOWNLIST | WS_VSCROLL, 184, 392, 210, 180, IDC_COMBO_LANGUAGE);
    for (const wchar_t *l : kLangLabels) SendMessageW(cb_lang, CB_ADDSTRING, 0, reinterpret_cast<LPARAM>(l));

    add_ctrl(app, 0, L"STATIC", L"Profile Name:", 0, 34, 430, 145, 22);
    HWND ed_prof = add_ctrl(app, 0, L"EDIT", L"Player", ES_AUTOHSCROLL | WS_BORDER, 184, 426, 210, 24, IDC_EDIT_PROFILE);
    SendMessageW(ed_prof, EM_SETLIMITTEXT, 19, 0);

    add_ctrl(app, 0, L"STATIC",
             L"Each playthrough keeps its own isolated save folder. Your ISO is verified read-only and never modified.",
             0, 34, 460, 628, 30);

    // ---- Tab 1: Graphics ----
    auto add_row_combo = [&](int row, const wchar_t *label, int id) -> HWND {
        const int y = 124 + row * 34;
        add_ctrl(app, 1, L"STATIC", label, 0, 34, y + 4, 175, 22);
        return add_ctrl(app, 1, L"COMBOBOX", L"", CBS_DROPDOWNLIST | WS_VSCROLL, 214, y, 250, 200, id);
    };

    HWND cb_mode = add_row_combo(0, L"Display Mode:", IDC_COMBO_DISPLAY_MODE);
    SendMessageW(cb_mode, CB_ADDSTRING, 0, reinterpret_cast<LPARAM>(L"Borderless Fullscreen"));
    SendMessageW(cb_mode, CB_ADDSTRING, 0, reinterpret_cast<LPARAM>(L"Windowed"));

    HWND cb_mon = add_row_combo(1, L"Display Monitor:", IDC_COMBO_MONITOR);
    for (const auto &m : app.monitors) SendMessageW(cb_mon, CB_ADDSTRING, 0, reinterpret_cast<LPARAM>(m.c_str()));

    HWND cb_out = add_row_combo(2, L"Output Resolution:", IDC_COMBO_OUT_RES);
    for (const auto &r : kOutputResPresets) SendMessageW(cb_out, CB_ADDSTRING, 0, reinterpret_cast<LPARAM>(r.label));

    HWND cb_int = add_row_combo(3, L"Internal 3D Resolution:", IDC_COMBO_INT_RES);
    for (const auto &r : kInternalResPresets) SendMessageW(cb_int, CB_ADDSTRING, 0, reinterpret_cast<LPARAM>(r.label));

    HWND cb_up = add_row_combo(4, L"Upscale Filter:", IDC_COMBO_UPSCALE);
    for (const wchar_t *l : kUpscaleLabels) SendMessageW(cb_up, CB_ADDSTRING, 0, reinterpret_cast<LPARAM>(l));

    HWND cb_msaa = add_row_combo(5, L"Multisampling (MSAA):", IDC_COMBO_MSAA);
    for (const wchar_t *l : kMsaaLabels) SendMessageW(cb_msaa, CB_ADDSTRING, 0, reinterpret_cast<LPARAM>(l));

    HWND cb_af = add_row_combo(6, L"Anisotropic Filtering:", IDC_COMBO_AF);
    for (const wchar_t *l : kAfLabels) SendMessageW(cb_af, CB_ADDSTRING, 0, reinterpret_cast<LPARAM>(l));

    HWND cb_fps = add_row_combo(7, L"Target Frame Rate:", IDC_COMBO_FPS);
    for (const wchar_t *l : kFpsLabels) SendMessageW(cb_fps, CB_ADDSTRING, 0, reinterpret_cast<LPARAM>(l));

    HWND cb_gpu = add_row_combo(8, L"DirectX 12 GPU:", IDC_COMBO_GPU);
    for (const auto &g : app.gpus) SendMessageW(cb_gpu, CB_ADDSTRING, 0, reinterpret_cast<LPARAM>(g.c_str()));

    add_ctrl(app, 1, L"BUTTON", L"SMAA Anti-Aliasing", BS_AUTOCHECKBOX, 490, 128, 175, 24, IDC_CHK_SMAA);
    add_ctrl(app, 1, L"BUTTON", L"V-Sync (No Tearing)", BS_AUTOCHECKBOX, 490, 162, 175, 24, IDC_CHK_VSYNC);
    add_ctrl(app, 1, L"BUTTON", L"Show FPS Overlay", BS_AUTOCHECKBOX, 490, 196, 175, 24, IDC_CHK_SHOW_FPS);

    // ---- Tab 2: Audio ----
    add_ctrl(app, 2, L"STATIC", L"Audio Output", 0, 34, 124, 240, 20, 0, 0, app.font_bold);
    add_ctrl(app, 2, L"BUTTON", L"Enable Game Audio (Music, Voices & SFX)", BS_AUTOCHECKBOX, 34, 154, 340, 24, IDC_CHK_AUDIO_ENABLED);
    add_ctrl(app, 2, L"STATIC", L"Master Volume:", 0, 34, 198, 114, 22);
    add_ctrl(app, 2, L"BUTTON", L"-", BS_PUSHBUTTON, 154, 194, 26, 24, IDC_BTN_VOL_MINUS, 0, app.font_bold);
    HWND sl_vol = add_ctrl(app, 2, TRACKBAR_CLASSW, L"", TBS_HORZ | TBS_AUTOTICKS, 186, 192, 300, 30, IDC_SLIDER_VOLUME);
    SendMessageW(sl_vol, TBM_SETRANGE, TRUE, MAKELPARAM(0, 100));
    SendMessageW(sl_vol, TBM_SETLINESIZE, 0, 1);
    SendMessageW(sl_vol, TBM_SETPAGESIZE, 0, 1);
    SendMessageW(sl_vol, TBM_SETTICFREQ, 10, 0);
    add_ctrl(app, 2, L"BUTTON", L"+", BS_PUSHBUTTON, 492, 194, 26, 24, IDC_BTN_VOL_PLUS, 0, app.font_bold);
    add_ctrl(app, 2, L"STATIC", L"100%", 0, 528, 198, 56, 22, IDC_LABEL_VOLUME_VAL, 0, app.font_bold);
    add_ctrl(app, 2, L"STATIC",
             L"Driver '76 ReLifted decodes all 161 ATRAC3 soundtrack/dialogue tracks and PMF movie audio natively via FFmpeg.",
             0, 34, 246, 620, 38);

    // ---- Tab 3: Controls ----
    add_ctrl(app, 3, L"STATIC", L"Keyboard & Mouse Controls (click any binding to change it)",
             0, 34, 117, 460, 20, 0, 0, app.font_bold);
    add_ctrl(app, 3, L"BUTTON", L"Reset Keys", BS_PUSHBUTTON, 554, 113, 108, 24, IDC_BTN_RESET_KEYS);

    for (int i = 0; i < static_cast<int>(d76::kKeyActionCount); ++i) {
        const auto action = static_cast<d76::KeyAction>(i);
        const int col = i / 8;
        const int row = i % 8;
        const int y = 142 + row * 24;
        const int lx = col == 0 ? 34 : 356;
        const int lw = col == 0 ? 174 : 176;
        const int bx = col == 0 ? 212 : 536;
        const int bw = col == 0 ? 124 : 126;
        add_ctrl(app, 3, L"STATIC", d76::key_action_label(action), 0, lx, y + 3, lw, 18);
        add_ctrl(app, 3, L"BUTTON", L"", BS_PUSHBUTTON, bx, y, bw, 22, IDC_BTN_KEY_BASE + i);
    }

    add_ctrl(app, 3, L"STATIC", kDefaultControlsTip, 0, 34, 338, 628, 18, IDC_LABEL_CONTROLS_TIP);

    add_ctrl(app, 3, L"STATIC", L"Gamepad Layout:", 0, 34, 366, 130, 22);
    HWND cb_pad = add_ctrl(app, 3, L"COMBOBOX", L"", CBS_DROPDOWNLIST | WS_VSCROLL, 168, 362, 494, 120, IDC_COMBO_GAMEPAD_MODE);
    SendMessageW(cb_pad, CB_ADDSTRING, 0, reinterpret_cast<LPARAM>(L"Native PSP (Default — A/Cross Gas, X/Square Brake, L1/L2 = L, R1/R2 = R)"));
    SendMessageW(cb_pad, CB_ADDSTRING, 0, reinterpret_cast<LPARAM>(L"Modern Triggers (RT/R2 Gas, LT/L2 Brake, L1/R1 = L/R)"));

    add_ctrl(app, 3, L"STATIC", L"Mouse Sensitivity:", 0, 34, 402, 130, 22);
    add_ctrl(app, 3, L"BUTTON", L"-", BS_PUSHBUTTON, 168, 398, 26, 24, IDC_BTN_SENS_MINUS, 0, app.font_bold);
    HWND sl_ms = add_ctrl(app, 3, TRACKBAR_CLASSW, L"", TBS_HORZ | TBS_AUTOTICKS, 198, 396, 186, 28, IDC_SLIDER_MOUSE_SENS);
    SendMessageW(sl_ms, TBM_SETRANGE, TRUE, MAKELPARAM(1, 30));
    SendMessageW(sl_ms, TBM_SETLINESIZE, 0, 1);
    SendMessageW(sl_ms, TBM_SETPAGESIZE, 0, 1);
    SendMessageW(sl_ms, TBM_SETTICFREQ, 5, 0);
    add_ctrl(app, 3, L"BUTTON", L"+", BS_PUSHBUTTON, 388, 398, 26, 24, IDC_BTN_SENS_PLUS, 0, app.font_bold);
    add_ctrl(app, 3, L"STATIC", L"12", 0, 422, 402, 34, 22, IDC_LABEL_MOUSE_VAL, 0, app.font_bold);
    add_ctrl(app, 3, L"BUTTON", L"Invert Camera Y", BS_AUTOCHECKBOX, 470, 400, 160, 24, IDC_CHK_INVERT_Y);
    add_ctrl(app, 3, L"BUTTON",
             L"Show Controls Overlay in-game (translates PSP buttons & shows active PC controls; F1 toggles live)",
             BS_AUTOCHECKBOX, 34, 438, 628, 24, IDC_CHK_CONTROLS_OVERLAY);

    // ---- Tab 4: Achievements ----
    add_ctrl(app, 4, L"STATIC", L"", 0, 34, 120, 470, 22, IDC_ACH_HEADER, 0, app.font_bold);
    add_ctrl(app, 4, L"BUTTON", L"Sync Existing Saves", BS_PUSHBUTTON, 514, 116, 148, 26, IDC_ACH_BTN_REFRESH);
    HWND ach_prog = add_ctrl(app, 4, PROGRESS_CLASSW, L"", PBS_SMOOTH, 34, 148, 628, 14, IDC_ACH_PROGRESS);
    SendMessageW(ach_prog, PBM_SETRANGE, 0, MAKELPARAM(0, 100));
    add_ctrl(app, 4, L"STATIC", L"", 0, 34, 168, 628, 20, IDC_ACH_STATS);

    HWND lv = add_ctrl(app, 4, WC_LISTVIEWW, L"",
                       LVS_REPORT | LVS_SINGLESEL | LVS_SHOWSELALWAYS | WS_BORDER | WS_VSCROLL,
                       34, 194, 628, 286, IDC_ACH_LIST);
    ListView_SetExtendedListViewStyle(lv, LVS_EX_FULLROWSELECT | LVS_EX_GRIDLINES | LVS_EX_DOUBLEBUFFER);
    const struct { const wchar_t *title; int width; } ach_cols[] = {
        {L"Status",          76},
        {L"Achievement",    156},
        {L"Description",    264},
        {L"Progress / Date",110},
    };
    for (int c = 0; c < 4; ++c) {
        LVCOLUMNW col{};
        col.mask = LVCF_TEXT | LVCF_WIDTH | LVCF_SUBITEM;
        col.pszText = const_cast<wchar_t *>(ach_cols[c].title);
        col.cx = scale_dpi(app.hwnd, ach_cols[c].width);
        col.iSubItem = c;
        ListView_InsertColumn(lv, c, &col);
    }

    // ---- Bottom Action Bar (always visible) ----
    add_ctrl(app, -1, L"BUTTON", L"Save Settings", BS_PUSHBUTTON, 16, 512, 125, 36, IDC_BTN_SAVE);
    add_ctrl(app, -1, L"BUTTON", L"Reset Defaults", BS_PUSHBUTTON, 152, 512, 125, 36, IDC_BTN_RESET);
    add_ctrl(app, -1, L"BUTTON", L"PLAY DRIVER '76", BS_DEFPUSHBUTTON, 494, 510, 190, 40, IDC_BTN_PLAY, 0, app.font_bold);

    show_tab(app, 0);
}

void paint_header(AppState &app, HDC hdc) {
    RECT rc{};
    GetClientRect(app.hwnd, &rc);

    // Header banner (retro 70s Driver '76 dark crimson + warm amber stripe)
    RECT header = {0, 0, rc.right, scale_dpi(app.hwnd, 68)};
    HBRUSH dark = CreateSolidBrush(RGB(28, 22, 20));
    FillRect(hdc, &header, dark);
    DeleteObject(dark);

    RECT stripe1 = {0, scale_dpi(app.hwnd, 62), rc.right, scale_dpi(app.hwnd, 65)};
    HBRUSH crimson = CreateSolidBrush(RGB(178, 34, 34));
    FillRect(hdc, &stripe1, crimson);
    DeleteObject(crimson);

    RECT stripe2 = {0, scale_dpi(app.hwnd, 65), rc.right, scale_dpi(app.hwnd, 68)};
    HBRUSH amber = CreateSolidBrush(RGB(230, 145, 25));
    FillRect(hdc, &stripe2, amber);
    DeleteObject(amber);

    SetBkMode(hdc, TRANSPARENT);
    HGDIOBJ old_font = SelectObject(hdc, app.font_title);
    int text_left = scale_dpi(app.hwnd, 18);
    if (app.logo_bmp && app.logo_w > 0 && app.logo_h > 0) {
        const int dst_h = scale_dpi(app.hwnd, 50);
        const int dst_w = MulDiv(dst_h, app.logo_w, app.logo_h);
        const int dst_x = scale_dpi(app.hwnd, 14);
        const int dst_y = scale_dpi(app.hwnd, 6);
        HDC mem_dc = CreateCompatibleDC(hdc);
        if (mem_dc) {
            HGDIOBJ old_bmp = SelectObject(mem_dc, app.logo_bmp);
            BLENDFUNCTION bf{};
            bf.BlendOp = AC_SRC_OVER;
            bf.SourceConstantAlpha = 255;
            bf.AlphaFormat = AC_SRC_ALPHA;
            AlphaBlend(hdc, dst_x, dst_y, dst_w, dst_h, mem_dc, 0, 0, app.logo_w, app.logo_h, bf);
            SelectObject(mem_dc, old_bmp);
            DeleteDC(mem_dc);
        }
        text_left = dst_x + dst_w + scale_dpi(app.hwnd, 12);
    }

    SetTextColor(hdc, RGB(248, 242, 232));
    RECT title_rc = {text_left, scale_dpi(app.hwnd, 10), rc.right - scale_dpi(app.hwnd, 174), scale_dpi(app.hwnd, 38)};
    DrawTextW(hdc, app.logo_bmp ? L"RELIFTED" : L"DRIVER '76  RELIFTED", -1, &title_rc, DT_LEFT | DT_VCENTER | DT_SINGLELINE);

    SelectObject(hdc, app.font_ui);
    SetTextColor(hdc, RGB(210, 190, 165));
    RECT sub_rc = {text_left, scale_dpi(app.hwnd, 37), rc.right - scale_dpi(app.hwnd, 174), scale_dpi(app.hwnd, 57)};
    DrawTextW(hdc, L"Native Windows x64 Port  |  DirectX 12  |  ULES-00740", -1, &sub_rc, DT_LEFT | DT_VCENTER | DT_SINGLELINE);

    // Status pill on top-right
    const bool ready = app.disc_status.ready;
    RECT pill = {rc.right - scale_dpi(app.hwnd, 158), scale_dpi(app.hwnd, 18),
                 rc.right - scale_dpi(app.hwnd, 18), scale_dpi(app.hwnd, 44)};
    HBRUSH pill_br = CreateSolidBrush(ready ? RGB(34, 120, 62) : RGB(168, 92, 20));
    FillRect(hdc, &pill, pill_br);
    DeleteObject(pill_br);
    SelectObject(hdc, app.font_bold);
    SetTextColor(hdc, RGB(255, 255, 255));
    DrawTextW(hdc, ready ? L"READY TO PLAY" : L"SETUP REQUIRED", -1, &pill, DT_CENTER | DT_VCENTER | DT_SINGLELINE);

    SelectObject(hdc, old_font);
}

LRESULT CALLBACK WndProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam) {
    AppState *app = g_app;
    switch (msg) {
    case WM_PAINT: {
        PAINTSTRUCT ps{};
        HDC hdc = BeginPaint(hwnd, &ps);
        if (app) paint_header(*app, hdc);
        EndPaint(hwnd, &ps);
        return 0;
    }
    case WM_HSCROLL: {
        if (app) {
            const HWND src = reinterpret_cast<HWND>(lParam);
            if (src == GetDlgItem(hwnd, IDC_SLIDER_VOLUME)) {
                const int v = static_cast<int>(SendMessageW(src, TBM_GETPOS, 0, 0));
                SetDlgItemTextW(hwnd, IDC_LABEL_VOLUME_VAL, (std::to_wstring(v) + L"%").c_str());
            } else if (src == GetDlgItem(hwnd, IDC_SLIDER_MOUSE_SENS)) {
                const int v = static_cast<int>(SendMessageW(src, TBM_GETPOS, 0, 0));
                SetDlgItemTextW(hwnd, IDC_LABEL_MOUSE_VAL, std::to_wstring(v).c_str());
            }
        }
        return 0;
    }
    case WM_NOTIFY: {
        const auto *hdr = reinterpret_cast<const NMHDR *>(lParam);
        if (app && hdr->idFrom == IDC_TABS && hdr->code == TCN_SELCHANGE) {
            const int sel = TabCtrl_GetCurSel(hdr->hwndFrom);
            if (sel >= 0 && sel < AppState::kTabCount) {
                if (sel == 4) refresh_achievements_ui(*app, true);
                show_tab(*app, sel);
            }
        }
        return 0;
    }
    case WM_COMMAND: {
        if (!app) break;
        switch (LOWORD(wParam)) {
        case IDC_BTN_SELECT_ISO:
            prompt_select_iso(*app);
            return 0;
        case IDC_BTN_VERIFY:
            start_verify_copy(*app);
            return 0;
        case IDC_BTN_OPEN_SAVES: {
            const d76::SaveSlot *slot = active_save_slot(*app);
            const auto saves = slot ? slot->path : (app->paths.bin_dir / "SAVEDATA");
            std::error_code ec;
            std::filesystem::create_directories(saves, ec);
            ShellExecuteW(hwnd, L"open", saves.c_str(), nullptr, nullptr, SW_SHOWNORMAL);
            return 0;
        }
        case IDC_COMBO_SAVE_SLOT: {
            if (HIWORD(wParam) == CBN_SELCHANGE) {
                const int sel = static_cast<int>(SendDlgItemMessageW(hwnd, IDC_COMBO_SAVE_SLOT, CB_GETCURSEL, 0, 0));
                if (sel >= 0 && sel < static_cast<int>(app->save_slots.size())) {
                    const auto &slot = app->save_slots[static_cast<std::size_t>(sel)];
                    app->settings.active_save_slot = slot.id;
                    if (!slot.profile_name.empty()) {
                        app->settings.profile_name = slot.profile_name;
                        SetDlgItemTextW(hwnd, IDC_EDIT_PROFILE, utf8_to_wide(slot.profile_name).c_str());
                    }
                    update_save_slot_info_ui(*app);
                    d76::save_launcher_ini(app->paths.launcher_ini, app->settings);
                }
            }
            return 0;
        }
        case IDC_BTN_NEW_SAVE: {
            if (app->busy.load()) return 0;
            const std::wstring suggested = L"Playthrough " + std::to_wstring(app->save_slots.size() + 1);
            std::string name;
            if (!prompt_playthrough_name(*app, L"New Playthrough",
                                         L"Enter a name for the new save game / playthrough:", suggested, name))
                return 0;
            read_settings_from_ui(*app);
            d76::SaveSlot created;
            std::string err;
            if (!d76::create_save_slot(app->paths.bin_dir, name, app->settings.profile_name, created, err)) {
                MessageBoxW(hwnd, utf8_to_wide(err).c_str(), kAppTitle, MB_OK | MB_ICONWARNING);
                return 0;
            }
            app->settings.active_save_slot = created.id;
            refresh_save_slots_ui(*app, true);
            d76::save_launcher_ini(app->paths.launcher_ini, app->settings);
            SetDlgItemTextW(hwnd, IDC_PROGRESS_LABEL,
                            (L"Created playthrough \"" + utf8_to_wide(created.display_name) + L"\".").c_str());
            return 0;
        }
        case IDC_BTN_DUP_SAVE: {
            if (app->busy.load()) return 0;
            const d76::SaveSlot *cur = active_save_slot(*app);
            if (!cur) return 0;
            const std::wstring suggested = utf8_to_wide(cur->display_name + " Copy");
            std::string name;
            if (!prompt_playthrough_name(*app, L"Duplicate Playthrough",
                                         L"Enter a name for the duplicated playthrough:", suggested, name))
                return 0;
            d76::SaveSlot created;
            std::string err;
            if (!d76::duplicate_save_slot(app->paths.bin_dir, *cur, name, created, err)) {
                MessageBoxW(hwnd, utf8_to_wide(err).c_str(), kAppTitle, MB_OK | MB_ICONWARNING);
                return 0;
            }
            app->settings.active_save_slot = created.id;
            refresh_save_slots_ui(*app, true);
            d76::save_launcher_ini(app->paths.launcher_ini, app->settings);
            SetDlgItemTextW(hwnd, IDC_PROGRESS_LABEL,
                            (L"Duplicated playthrough to \"" + utf8_to_wide(created.display_name) + L"\".").c_str());
            return 0;
        }
        case IDC_BTN_DEL_SAVE: {
            if (app->busy.load()) return 0;
            const d76::SaveSlot *cur = active_save_slot(*app);
            if (!cur || cur->is_default) return 0;
            const std::wstring prompt =
                L"Permanently delete playthrough \"" + utf8_to_wide(cur->display_name) +
                L"\" and all save files inside it?\n\nThis cannot be undone.";
            if (MessageBoxW(hwnd, prompt.c_str(), kAppTitle, MB_YESNO | MB_ICONWARNING) != IDYES)
                return 0;
            std::string err;
            const std::string deleted_name = cur->display_name;
            if (!d76::delete_save_slot(app->paths.bin_dir, cur->id, err)) {
                MessageBoxW(hwnd, utf8_to_wide(err).c_str(), kAppTitle, MB_OK | MB_ICONWARNING);
                return 0;
            }
            app->settings.active_save_slot.clear();
            refresh_save_slots_ui(*app, false);
            d76::save_launcher_ini(app->paths.launcher_ini, app->settings);
            SetDlgItemTextW(hwnd, IDC_PROGRESS_LABEL,
                            (L"Deleted playthrough \"" + utf8_to_wide(deleted_name) + L"\".").c_str());
            return 0;
        }
        case IDC_BTN_VOL_MINUS:
        case IDC_BTN_VOL_PLUS: {
            HWND sl = GetDlgItem(hwnd, IDC_SLIDER_VOLUME);
            const int cur = static_cast<int>(SendMessageW(sl, TBM_GETPOS, 0, 0));
            const int next = std::clamp(cur + (LOWORD(wParam) == IDC_BTN_VOL_PLUS ? 1 : -1), 0, 100);
            SendMessageW(sl, TBM_SETPOS, TRUE, next);
            SetDlgItemTextW(hwnd, IDC_LABEL_VOLUME_VAL, (std::to_wstring(next) + L"%").c_str());
            return 0;
        }
        case IDC_BTN_SENS_MINUS:
        case IDC_BTN_SENS_PLUS: {
            HWND sl = GetDlgItem(hwnd, IDC_SLIDER_MOUSE_SENS);
            const int cur = static_cast<int>(SendMessageW(sl, TBM_GETPOS, 0, 0));
            const int next = std::clamp(cur + (LOWORD(wParam) == IDC_BTN_SENS_PLUS ? 1 : -1), 1, 30);
            SendMessageW(sl, TBM_SETPOS, TRUE, next);
            SetDlgItemTextW(hwnd, IDC_LABEL_MOUSE_VAL, std::to_wstring(next).c_str());
            return 0;
        }
        case IDC_COMBO_LANGUAGE: {
            if (HIWORD(wParam) == CBN_SELCHANGE) {
                const int lang_idx = static_cast<int>(SendDlgItemMessageW(hwnd, IDC_COMBO_LANGUAGE, CB_GETCURSEL, 0, 0));
                if (lang_idx >= 0 && lang_idx < 5) {
                    app->settings.language = kLangValues[lang_idx];
                    refresh_achievements_ui(*app, false);
                }
            }
            return 0;
        }
        case IDC_ACH_BTN_REFRESH:
            refresh_save_slots_ui(*app, false);
            SetDlgItemTextW(hwnd, IDC_PROGRESS_LABEL, L"Synchronized achievements from existing save files.");
            return 0;
        case IDC_BTN_RESET_KEYS:
            app->rebinding_idx = -1;
            app->settings.key_bindings = d76::default_key_bindings();
            refresh_keybind_buttons(*app);
            SetDlgItemTextW(hwnd, IDC_LABEL_CONTROLS_TIP, L"Keyboard & mouse bindings reset to defaults.");
            return 0;
        case IDC_BTN_SAVE:
            cancel_rebind(*app);
            save_all_settings(*app);
            SetDlgItemTextW(hwnd, IDC_PROGRESS_LABEL, L"Settings saved to PSPNative.ini and launcher.ini.");
            return 0;
        case IDC_BTN_RESET: {
            app->rebinding_idx = -1;
            const std::string keep_slot = app->settings.active_save_slot;
            const std::string keep_iso = app->settings.last_iso_path;
            app->settings = d76::default_settings();
            app->settings.active_save_slot = keep_slot;
            app->settings.last_iso_path = keep_iso;
            apply_settings_to_ui(*app);
            refresh_save_slots_ui(*app, false);
            save_all_settings(*app);
            SetDlgItemTextW(hwnd, IDC_PROGRESS_LABEL, L"Defaults restored and saved.");
            return 0;
        }
        case IDC_BTN_PLAY:
            cancel_rebind(*app);
            launch_game_process(*app, true);
            return 0;
        default: {
            const int cid = LOWORD(wParam);
            if (cid >= IDC_BTN_KEY_BASE && cid < IDC_BTN_KEY_BASE + static_cast<int>(d76::kKeyActionCount)) {
                const int idx = cid - IDC_BTN_KEY_BASE;
                if (app->rebinding_idx == idx) {
                    cancel_rebind(*app);
                } else {
                    app->rebinding_idx = idx;
                    refresh_keybind_buttons(*app);
                    SetDlgItemTextW(hwnd, IDC_LABEL_CONTROLS_TIP,
                                    L"Press any key or Right/Middle/Side mouse button (Esc cancels; click again to cancel).");
                }
                return 0;
            }
            break;
        }
        }
        break;
    }
    case WM_EXTRACT_PROGRESS: {
        auto *p = reinterpret_cast<ProgressPayload *>(lParam);
        if (p && app) {
            SendDlgItemMessageW(hwnd, IDC_PROGRESS, PBM_SETPOS, p->percent, 0);
            SetDlgItemTextW(hwnd, IDC_PROGRESS_LABEL, p->message.c_str());
        }
        delete p;
        return 0;
    }
    case WM_EXTRACT_DONE:
    case WM_VERIFY_DONE: {
        auto *res = reinterpret_cast<WorkResult *>(lParam);
        if (res && app) {
            app->disc_status = res->status;
            refresh_disc_status_ui(*app);
            SendDlgItemMessageW(hwnd, IDC_PROGRESS, PBM_SETPOS, res->ok ? 100 : 0, 0);
            SetDlgItemTextW(hwnd, IDC_PROGRESS_LABEL, res->message.c_str());
            set_busy(*app, false);
            if (!res->ok) {
                MessageBoxW(hwnd, res->message.c_str(), kAppTitle, MB_OK | MB_ICONWARNING);
            } else if (msg == WM_VERIFY_DONE) {
                MessageBoxW(hwnd, res->message.c_str(), kAppTitle, MB_OK | MB_ICONINFORMATION);
            }
        }
        delete res;
        return 0;
    }
    case WM_CLOSE:
        if (app && app->busy.load()) {
            MessageBoxW(hwnd, L"Please wait until disc verification/extraction finishes.", kAppTitle, MB_OK | MB_ICONINFORMATION);
            return 0;
        }
        if (app) save_all_settings(*app);
        DestroyWindow(hwnd);
        return 0;
    case WM_DESTROY:
        if (app && app->worker.joinable()) app->worker.join();
        PostQuitMessage(0);
        return 0;
    }
    return DefWindowProcW(hwnd, msg, wParam, lParam);
}

} // namespace

int WINAPI wWinMain(HINSTANCE hInstance, HINSTANCE, PWSTR lpCmdLine, int nCmdShow) {
    // Explicit arguments select the original importer or direct game launch.
    if (!lpCmdLine || !*lpCmdLine) {
        const auto paths = resolve_runtime_paths();
        const auto root = paths.bin_dir == paths.root_dir / "data" ? paths.root_dir : paths.data_dir.parent_path();
        if (relifted::Open(root.wstring())) return 0;
    }

    INITCOMMONCONTROLSEX icc{sizeof(icc),
        ICC_TAB_CLASSES | ICC_BAR_CLASSES | ICC_PROGRESS_CLASS | ICC_LISTVIEW_CLASSES | ICC_STANDARD_CLASSES};
    InitCommonControlsEx(&icc);

    AppState app;
    g_app = &app;
    app.paths = resolve_runtime_paths();
    app.settings = d76::default_settings();
    d76::load_pspnative_ini(app.paths.pspnative_ini, app.settings);
    d76::load_launcher_ini(app.paths.launcher_ini, app.settings);
    app.gpus = enumerate_gpus();
    app.monitors = enumerate_monitor_labels();

    std::string profile_err;
    app.profile_loaded = d76::load_disc_profile(app.paths.profile_json, app.profile, profile_err);
    if (app.profile_loaded) {
        app.disc_status = d76::inspect_disc_data(app.paths.data_dir, app.profile, false);
    }

    // Optional --direct flag skips the launcher UI when the copy is already ready.
    if (lpCmdLine && std::wstring(lpCmdLine).find(L"--direct") != std::wstring::npos && app.disc_status.ready) {
        app.save_slots = d76::list_save_slots(app.paths.bin_dir, app.settings.profile_name);
        const bool wait = std::wstring(lpCmdLine).find(L"--wait-for-game") != std::wstring::npos;
        return launch_game_process(app, false, wait) ? 0 : 1;
    }

    HICON icon_big = static_cast<HICON>(LoadImageW(
        hInstance, MAKEINTRESOURCEW(IDI_APP_ICON), IMAGE_ICON,
        GetSystemMetrics(SM_CXICON), GetSystemMetrics(SM_CYICON), LR_DEFAULTCOLOR));
    HICON icon_small = static_cast<HICON>(LoadImageW(
        hInstance, MAKEINTRESOURCEW(IDI_APP_ICON), IMAGE_ICON,
        GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON), LR_DEFAULTCOLOR));

    app.logo_bmp = static_cast<HBITMAP>(LoadImageW(
        hInstance, MAKEINTRESOURCEW(IDB_HEADER_LOGO), IMAGE_BITMAP, 0, 0, LR_CREATEDIBSECTION));
    if (app.logo_bmp) {
        BITMAP bm{};
        if (GetObjectW(app.logo_bmp, sizeof(bm), &bm) > 0) {
            app.logo_w = bm.bmWidth;
            app.logo_h = bm.bmHeight;
        }
    }

    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = WndProc;
    wc.hInstance = hInstance;
    wc.hIcon = icon_big;
    wc.hIconSm = icon_small;
    wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    wc.hbrBackground = reinterpret_cast<HBRUSH>(COLOR_WINDOW + 1);
    wc.lpszClassName = kClassName;
    RegisterClassExW(&wc);

    const DWORD style = WS_OVERLAPPED | WS_CAPTION | WS_SYSMENU | WS_MINIMIZEBOX;
    RECT wr{0, 0, 700, 566};
    AdjustWindowRectEx(&wr, style, FALSE, 0);

    app.hwnd = CreateWindowExW(0, kClassName, kAppTitle, style,
                               CW_USEDEFAULT, CW_USEDEFAULT,
                               wr.right - wr.left, wr.bottom - wr.top,
                               nullptr, nullptr, hInstance, nullptr);
    if (!app.hwnd) return 1;

    // Resize cleanly for current monitor DPI and center on screen.
    const UINT dpi = GetDpiForWindow(app.hwnd);
    RECT dr{0, 0, MulDiv(700, static_cast<int>(dpi), 96), MulDiv(566, static_cast<int>(dpi), 96)};
    AdjustWindowRectExForDpi(&dr, style, FALSE, 0, dpi);
    const int win_w = dr.right - dr.left;
    const int win_h = dr.bottom - dr.top;
    const int sx = (GetSystemMetrics(SM_CXSCREEN) - win_w) / 2;
    const int sy = (GetSystemMetrics(SM_CYSCREEN) - win_h) / 2;
    SetWindowPos(app.hwnd, nullptr, sx, sy, win_w, win_h, SWP_NOZORDER);

    // Enable dark title bar on Windows 10/11 when supported.
    const BOOL dark_bar = TRUE;
    DwmSetWindowAttribute(app.hwnd, 20 /* DWMWA_USE_IMMERSIVE_DARK_MODE */, &dark_bar, sizeof(dark_bar));

    app.font_ui = CreateFontW(-MulDiv(9, static_cast<int>(dpi), 72), 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE,
                              DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY,
                              DEFAULT_PITCH | FF_SWISS, L"Segoe UI");
    app.font_bold = CreateFontW(-MulDiv(9, static_cast<int>(dpi), 72), 0, 0, 0, FW_SEMIBOLD, FALSE, FALSE, FALSE,
                                DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY,
                                DEFAULT_PITCH | FF_SWISS, L"Segoe UI");
    app.font_title = CreateFontW(-MulDiv(15, static_cast<int>(dpi), 72), 0, 0, 0, FW_BOLD, FALSE, FALSE, FALSE,
                                 DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY,
                                 DEFAULT_PITCH | FF_SWISS, L"Segoe UI");
    app.font_mono = CreateFontW(-MulDiv(8, static_cast<int>(dpi), 72), 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE,
                                DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY,
                                FIXED_PITCH | FF_MODERN, L"Consolas");

    create_ui(app);
    apply_settings_to_ui(app);
    refresh_save_slots_ui(app, true);
    refresh_disc_status_ui(app);

    ShowWindow(app.hwnd, nCmdShow);
    UpdateWindow(app.hwnd);

    MSG msg{};
    while (GetMessageW(&msg, nullptr, 0, 0) > 0) {
        if (app.rebinding_idx >= 0 && app.active_tab == 3) {
            if (msg.message == WM_KEYDOWN || msg.message == WM_SYSKEYDOWN) {
                const int vk = resolve_vk_from_keymsg(msg.wParam, msg.lParam);
                if (vk == VK_ESCAPE && app.rebinding_idx != static_cast<int>(d76::KeyAction::Pause)) {
                    cancel_rebind(app, L"Rebinding cancelled.");
                } else {
                    finish_rebind(app, vk);
                }
                continue;
            }
            if (msg.message == WM_RBUTTONDOWN) {
                finish_rebind(app, VK_RBUTTON);
                continue;
            }
            if (msg.message == WM_MBUTTONDOWN) {
                finish_rebind(app, VK_MBUTTON);
                continue;
            }
            if (msg.message == WM_XBUTTONDOWN) {
                finish_rebind(app, HIWORD(msg.wParam) == XBUTTON1 ? VK_XBUTTON1 : VK_XBUTTON2);
                continue;
            }
        }
        if (!IsDialogMessageW(app.hwnd, &msg)) {
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
    }

    DeleteObject(app.font_ui);
    DeleteObject(app.font_bold);
    DeleteObject(app.font_title);
    DeleteObject(app.font_mono);
    if (app.logo_bmp) DeleteObject(app.logo_bmp);
    if (icon_big) DestroyIcon(icon_big);
    if (icon_small) DestroyIcon(icon_small);
    return 0;
}
