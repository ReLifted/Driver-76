// Driver '76 ReLifted — Lightweight Starter & Direct Game Runner.
//
// ReLifted Launcher is the sole launcher UI for Driver '76.
// - Without --direct: opens ReLifted Launcher for this game manifest.
// - With --direct: prepares runtime environment (save slot, language, profile,
//   monitor, overlay) and launches the region-matched runtime executable.
//   If disc data is not yet imported, prompts for a supported PSP ISO
//   (Europe ULES-00740 v1.01 or USA ULUS-10235 v1.01) and extracts it directly.

#include "config.hpp"
#include "disc_setup.hpp"
#include "relifted.h"
#include "save_slots.hpp"

#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <commdlg.h>
#include <shellapi.h>

#include <cctype>
#include <filesystem>
#include <string>
#include <vector>

namespace {

constexpr wchar_t kAppTitle[] = L"Driver '76 ReLifted";

std::wstring utf8_to_wide(const std::string &s) {
    if (s.empty()) return {};
    const int n = MultiByteToWideChar(CP_UTF8, 0, s.c_str(), -1, nullptr, 0);
    if (n <= 1) return {};
    std::wstring out(static_cast<std::size_t>(n - 1), L'\0');
    MultiByteToWideChar(CP_UTF8, 0, s.c_str(), -1, out.data(), n);
    return out;
}

std::string wide_to_utf8(const std::wstring &w) {
    if (w.empty()) return {};
    const int n = WideCharToMultiByte(CP_UTF8, 0, w.c_str(), -1, nullptr, 0, nullptr, nullptr);
    if (n <= 1) return {};
    std::string out(static_cast<std::size_t>(n - 1), '\0');
    WideCharToMultiByte(CP_UTF8, 0, w.c_str(), -1, out.data(), n, nullptr, nullptr);
    return out;
}

std::filesystem::path executable_dir() {
    wchar_t buf[MAX_PATH * 4]{};
    const DWORD len = GetModuleFileNameW(nullptr, buf, static_cast<DWORD>(std::size(buf)));
    if (len == 0) return std::filesystem::current_path();
    return std::filesystem::path(buf).parent_path();
}

struct RuntimePaths {
    std::filesystem::path root_dir;
    std::filesystem::path data_dir;      // holds disc/, movies/, audio/
    std::filesystem::path bin_dir;       // holds driver76.exe (or PSPNative.exe), PSPNative.ini, SAVEDATA/
    std::filesystem::path game_exe;
    std::filesystem::path usa_game_exe;  // optional ULUS10235 runtime in packaged multi-region builds
    std::filesystem::path profiles_dir;
    std::filesystem::path pspnative_ini;
    std::filesystem::path launcher_ini;
    bool packaged_layout = false;
};

RuntimePaths resolve_runtime_paths() {
    RuntimePaths p;
    p.root_dir = executable_dir();

    // Layout 1 (portable & installed release): <root>\Driver 76 ReLifted.exe + <root>\data\driver76.exe
    const auto portable_data = p.root_dir / "data";
    const auto portable_exe  = portable_data / "driver76.exe";
    const auto portable_usa  = portable_data / "driver76_usa.exe";
    const auto portable_alt  = portable_data / "PSPNative.exe";
    if (std::filesystem::is_regular_file(portable_exe) ||
        std::filesystem::is_regular_file(portable_usa) ||
        std::filesystem::is_regular_file(portable_alt)) {
        p.packaged_layout = true;
        p.data_dir = portable_data;
        p.bin_dir  = portable_data;
        p.game_exe = std::filesystem::is_regular_file(portable_exe) ? portable_exe : portable_alt;
        if (std::filesystem::is_regular_file(portable_usa)) p.usa_game_exe = portable_usa;
        p.profiles_dir  = portable_data / "profiles";
        p.pspnative_ini = portable_data / "PSPNative.ini";
        p.launcher_ini  = portable_data / "launcher.ini";
        return p;
    }

    // Layout 2 (source repo development): <repo>\build\native\bin\PSPNative.exe + <repo>\build\disc\...
    auto repo = p.root_dir;
    for (int up = 0; up < 4; ++up) {
        if (std::filesystem::is_directory(repo / "profiles")) break;
        if (repo.has_parent_path()) repo = repo.parent_path();
    }
    p.data_dir = repo / "build";
    p.bin_dir  = repo / "build" / "native" / "bin";
    p.game_exe = p.bin_dir / "PSPNative.exe";
    const auto dev_usa = repo / "build" / "usa" / "native" / "bin" / "PSPNative.exe";
    if (std::filesystem::is_regular_file(dev_usa)) p.usa_game_exe = dev_usa;
    p.profiles_dir  = repo / "profiles";
    p.pspnative_ini = p.bin_dir / "PSPNative.ini";
    p.launcher_ini  = p.bin_dir / "launcher.ini";
    return p;
}

std::filesystem::path select_runtime_exe(const RuntimePaths &paths, const std::string &disc_id) {
    if (disc_id == "ULUS10235") {
        if (!paths.usa_game_exe.empty() && std::filesystem::is_regular_file(paths.usa_game_exe)) {
            return paths.usa_game_exe;
        }
        // In source-repo dev builds, build\native\bin\PSPNative.exe is compiled directly from build\disc.
        if (!paths.packaged_layout) return paths.game_exe;
        return {};
    }
    return paths.game_exe;
}

const d76::SaveSlot *active_save_slot(const std::vector<d76::SaveSlot> &slots, const std::string &active_id) {
    if (slots.empty()) return nullptr;
    for (const auto &slot : slots) {
        if (slot.id == active_id) return &slot;
    }
    return &slots.front();
}

bool prompt_and_import_iso(const RuntimePaths &paths,
                           const std::vector<d76::DiscProfile> &profiles,
                           d76::DiscProfile &matched_profile,
                           d76::DiscStatus &status) {
    const int choice = MessageBoxW(
        nullptr,
        L"Your Driver '76 PSP ISO (Europe ULES-00740 v1.01 or USA ULUS-10235 v1.01) has not been imported yet.\n\nSelect your ISO now?",
        kAppTitle, MB_YESNO | MB_ICONINFORMATION);
    if (choice != IDYES) return false;

    wchar_t file_buf[MAX_PATH * 4]{};
    std::wstring initial_dir;
    {
        wchar_t env_buf[4096]{};
        const DWORD len = GetEnvironmentVariableW(L"RELIFTED_ROM_FOLDERS", env_buf,
                                                  static_cast<DWORD>(std::size(env_buf)));
        if (len > 0 && len < std::size(env_buf)) {
            std::wstring list(env_buf, len);
            std::size_t pos = 0;
            while (pos < list.size()) {
                const std::size_t sep = list.find(L';', pos);
                const std::wstring dir = (sep == std::wstring::npos)
                    ? list.substr(pos)
                    : list.substr(pos, sep - pos);
                if (!dir.empty() && std::filesystem::is_directory(dir)) {
                    initial_dir = dir;
                    break;
                }
                if (sep == std::wstring::npos) break;
                pos = sep + 1;
            }
        }
    }
    OPENFILENAMEW ofn{};
    ofn.lStructSize = sizeof(ofn);
    ofn.lpstrFilter = L"PSP Disc Image (*.iso)\0*.iso\0All Files (*.*)\0*.*\0";
    ofn.lpstrFile = file_buf;
    ofn.nMaxFile = static_cast<DWORD>(std::size(file_buf));
    ofn.lpstrInitialDir = initial_dir.empty() ? nullptr : initial_dir.c_str();
    ofn.lpstrTitle = L"Select Driver '76 PSP ISO (Europe ULES-00740 or USA ULUS-10235 v1.01)";
    ofn.Flags = OFN_FILEMUSTEXIST | OFN_PATHMUSTEXIST | OFN_HIDEREADONLY;
    if (!GetOpenFileNameW(&ofn)) return false;

    std::string err;
    if (!d76::extract_iso_to_data_multi(std::filesystem::path(file_buf), paths.data_dir, profiles,
                                        &matched_profile, nullptr, err)) {
        const std::wstring msg = L"ISO verification / extraction failed:\n\n" + utf8_to_wide(err);
        MessageBoxW(nullptr, msg.c_str(), kAppTitle, MB_OK | MB_ICONERROR);
        return false;
    }
    status = d76::inspect_disc_data(paths.data_dir, matched_profile, false);
    return status.ready;
}

bool launch_game_process(const RuntimePaths &paths, const std::string &disc_id,
                         const d76::LauncherSettings &settings,
                         const std::vector<d76::SaveSlot> &slots, bool wait_for_game) {
    const auto runtime_exe = select_runtime_exe(paths, disc_id);
    if (runtime_exe.empty() || !std::filesystem::is_regular_file(runtime_exe)) {
        const std::wstring msg = (disc_id == "ULUS10235")
            ? L"The USA (ULUS-10235) runtime executable (data\\driver76_usa.exe) was not found.\nMake sure you extracted the full release folder."
            : L"Game runtime executable (data\\driver76.exe) was not found.\nMake sure you extracted the full release folder.";
        MessageBoxW(nullptr, msg.c_str(), kAppTitle, MB_OK | MB_ICONERROR);
        return false;
    }

    const auto boot_bin = paths.data_dir / "disc" / "PSP_GAME" / "SYSDIR" / "BOOT.BIN";
    const auto disc_dir = paths.data_dir / "disc";
    if (!std::filesystem::is_regular_file(boot_bin)) {
        MessageBoxW(nullptr, L"BOOT.BIN is missing from disc data.", kAppTitle, MB_OK | MB_ICONERROR);
        return false;
    }

    SetEnvironmentVariableW(L"DRIVER76_LANGUAGE", utf8_to_wide(settings.language).c_str());
    SetEnvironmentVariableW(L"DRIVER76_PROFILE_NAME", utf8_to_wide(settings.profile_name).c_str());
    SetEnvironmentVariableW(L"DRIVER76_CONTROLS_OVERLAY", settings.show_controls_overlay ? L"1" : L"0");
    SetEnvironmentVariableW(L"DRIVER76_MONITOR", std::to_wstring(settings.monitor).c_str());
    if (const d76::SaveSlot *slot = active_save_slot(slots, settings.active_save_slot)) {
        std::error_code ec;
        std::filesystem::create_directories(slot->path, ec);
        SetEnvironmentVariableW(L"DRIVER76_SAVEDATA_DIR", slot->path.c_str());
    } else {
        SetEnvironmentVariableW(L"DRIVER76_SAVEDATA_DIR", nullptr);
    }

    {
        std::error_code ec;
        std::filesystem::remove(paths.bin_dir / "PSPNative_crash.txt", ec);
    }

    std::wstring cmd = L"\"" + runtime_exe.wstring() + L"\" \"" +
                       boot_bin.wstring() + L"\" \"" + disc_dir.wstring() + L"\"";
    STARTUPINFOW si{};
    si.cb = sizeof(si);
    PROCESS_INFORMATION pi{};
    if (!CreateProcessW(runtime_exe.c_str(), cmd.data(), nullptr, nullptr, FALSE,
                        0, nullptr, paths.bin_dir.c_str(), &si, &pi)) {
        MessageBoxW(nullptr, L"Failed to launch Driver '76 runtime.", kAppTitle, MB_OK | MB_ICONERROR);
        return false;
    }
    CloseHandle(pi.hThread);
    if (wait_for_game) WaitForSingleObject(pi.hProcess, INFINITE);
    CloseHandle(pi.hProcess);
    return true;
}

} // namespace

int WINAPI wWinMain(HINSTANCE, HINSTANCE, PWSTR, int) {
    RuntimePaths paths = resolve_runtime_paths();
    const auto manifest_root = (paths.bin_dir == paths.root_dir / "data")
        ? paths.root_dir
        : paths.data_dir.parent_path();

    int argc = 0;
    LPWSTR *argv = CommandLineToArgvW(GetCommandLineW(), &argc);
    bool direct = false;
    bool wait_for_game = false;
    std::string override_profile;
    std::string override_lang;
    std::string override_edition;
    for (int i = 1; i < argc; ++i) {
        const std::wstring arg = argv[i];
        if (arg == L"--direct") {
            direct = true;
        } else if (arg == L"--wait-for-game") {
            wait_for_game = true;
        } else if (arg == L"--profile-name" && i + 1 < argc) {
            override_profile = wide_to_utf8(argv[++i]);
        } else if (arg == L"--language" && i + 1 < argc) {
            override_lang = wide_to_utf8(argv[++i]);
        } else if (arg == L"--edition" && i + 1 < argc) {
            override_edition = wide_to_utf8(argv[++i]);
        }
    }
    if (argv) LocalFree(argv);

    if (!paths.packaged_layout && !override_edition.empty()) {
        std::string lower_ed = override_edition;
        for (char &c : lower_ed) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
        if (lower_ed == "usa" || lower_ed == "ulus10235") {
            const auto usa_data = paths.data_dir / "usa";
            if (std::filesystem::is_directory(usa_data / "disc")) {
                paths.data_dir = usa_data;
            }
        }
    }

    if (!direct) {
        if (relifted::Open(manifest_root.wstring())) return 0;
        MessageBoxW(
            nullptr,
            L"ReLifted Launcher was not found.\nPlease install or open ReLifted Launcher to configure and play Driver '76.",
            kAppTitle, MB_OK | MB_ICONERROR);
        return 1;
    }

    d76::LauncherSettings settings = d76::default_settings();
    d76::load_pspnative_ini(paths.pspnative_ini, settings);
    d76::load_launcher_ini(paths.launcher_ini, settings);
    if (!override_profile.empty()) settings.profile_name = override_profile;
    if (!override_lang.empty()) settings.language = override_lang;

    std::vector<d76::DiscProfile> profiles;
    d76::DiscProfile matched_profile;
    d76::DiscStatus disc_status;
    std::string profile_err;
    if (d76::load_disc_profiles(paths.profiles_dir, profiles, profile_err)) {
        disc_status = d76::inspect_installed_disc(paths.data_dir, profiles, &matched_profile, false);
        if (!disc_status.ready && !prompt_and_import_iso(paths, profiles, matched_profile, disc_status)) {
            return 1;
        }
    }

    const auto slots = d76::list_save_slots(paths.bin_dir, settings.profile_name);
    return launch_game_process(paths, matched_profile.id, settings, slots, wait_for_game) ? 0 : 1;
}
