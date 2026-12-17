#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <objbase.h>
#include <shellapi.h>
#include <shlobj.h>

#include <string>
#include "../../launcher/relifted.h"

#include "installed_files.h"

#pragma comment(lib, "shell32.lib")
#pragma comment(lib, "ole32.lib")
#pragma comment(lib, "advapi32.lib")
#pragma comment(lib, "user32.lib")

namespace {

const wchar_t* kAppName = L"Driver '76 ReLifted";
const wchar_t* kFolderName = L"Driver 76 ReLifted";
const wchar_t* kUninstallRegKey = L"Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\Driver76ReLifted";

std::wstring SelfPath() {
    std::wstring buf(MAX_PATH, L'\0');
    DWORD n = 0;
    while ((n = GetModuleFileNameW(nullptr, buf.data(), static_cast<DWORD>(buf.size()))) == buf.size()) {
        buf.resize(buf.size() * 2);
    }
    buf.resize(n);
    return buf;
}

std::wstring GetKnownFolder(REFKNOWNFOLDERID id) {
    PWSTR raw = nullptr;
    std::wstring out;
    if (SUCCEEDED(SHGetKnownFolderPath(id, 0, nullptr, &raw)) && raw) {
        out = raw;
        CoTaskMemFree(raw);
    }
    return out;
}

std::wstring Join(const std::wstring& a, const std::wstring& b) {
    if (a.empty()) return b;
    if (a.back() == L'\\' || a.back() == L'/') return a + b;
    return a + L"\\" + b;
}

}  // namespace

int WINAPI wWinMain(HINSTANCE, HINSTANCE, PWSTR, int) {
    CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

    int argc = 0;
    wchar_t** argv = CommandLineToArgvW(GetCommandLineW(), &argc);
    bool silent = false;
    for (int i = 1; argv && i < argc; ++i) {
        std::wstring a = argv[i];
        if (a == L"--silent" || a == L"/S") silent = true;
    }
    if (argv) LocalFree(argv);

    if (!silent) {
        int res = MessageBoxW(
            nullptr,
            L"Uninstall Driver '76 ReLifted?\n\n"
            L"Your save games (data\\SAVEDATA), settings, and extracted disc files will be preserved.",
            kAppName, MB_YESNO | MB_ICONQUESTION);
        if (res != IDYES) {
            CoUninitialize();
            return 0;
        }
    }

    std::wstring self = SelfPath();
    size_t slash = self.find_last_of(L"\\/");
    std::wstring installDir = (slash != std::wstring::npos) ? self.substr(0, slash) : L".";

    relifted::UnregisterGame(installDir);

    // Remove only installed binaries, DLLs, profiles, and notices.
    // Never delete SAVEDATA, extracted disc/movies/audio, or user-configured INI files.
    for (const wchar_t* rel : kInstalledFiles) {
        if (rel && *rel) {
            DeleteFileW(Join(installDir, rel).c_str());
        }
    }

    // Remove subdirectories only if empty (preserves saves/settings/disc files if present).
    RemoveDirectoryW(Join(installDir, L"data\\profiles").c_str());
    RemoveDirectoryW(Join(installDir, L"data").c_str());

    // Remove Desktop and Start Menu shortcuts.
    std::wstring desktop = GetKnownFolder(FOLDERID_Desktop);
    if (!desktop.empty()) {
        DeleteFileW(Join(desktop, L"Driver 76 ReLifted.lnk").c_str());
    }
    std::wstring programs = GetKnownFolder(FOLDERID_Programs);
    if (!programs.empty()) {
        std::wstring menuDir = Join(programs, kFolderName);
        DeleteFileW(Join(menuDir, L"Driver 76 ReLifted.lnk").c_str());
        DeleteFileW(Join(menuDir, L"Uninstall Driver 76 ReLifted.lnk").c_str());
        RemoveDirectoryW(menuDir.c_str());
    }

    // Remove per-user Add/Remove Programs registration.
    RegDeleteKeyW(HKEY_CURRENT_USER, kUninstallRegKey);

    if (!silent) {
        MessageBoxW(
            nullptr,
            L"Driver '76 ReLifted has been uninstalled.\nYour saves, settings, and disc files were preserved.",
            kAppName, MB_OK | MB_ICONINFORMATION);
    }

    // Schedule silent self-delete of Uninstall.exe and empty installDir.
    std::wstring cmd = L"cmd.exe /c \"ping 127.0.0.1 -n 2 >nul & del /f /q \"" + self + L"\" & rd \"" + installDir +
                       L"\" 2>nul\"";
    STARTUPINFOW si{};
    si.cb = sizeof(si);
    PROCESS_INFORMATION pi{};
    if (CreateProcessW(nullptr, cmd.data(), nullptr, nullptr, FALSE, CREATE_NO_WINDOW, nullptr, nullptr, &si, &pi)) {
        CloseHandle(pi.hThread);
        CloseHandle(pi.hProcess);
    }

    CoUninitialize();
    return 0;
}
