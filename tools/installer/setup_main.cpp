#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <commctrl.h>
#include <dwmapi.h>
#include <fdi.h>
#include <fcntl.h>
#include <objbase.h>
#include <shellapi.h>
#include <shlobj.h>
#include <shobjidl.h>
#include <strsafe.h>

#include <algorithm>
#include <atomic>
#include <cstdint>
#include <cstring>
#include <string>
#include "../../launcher/relifted.h"
#include <thread>
#include <vector>

#include "installer_version.h"

#pragma comment(lib, "comctl32.lib")
#pragma comment(lib, "cabinet.lib")
#pragma comment(lib, "dwmapi.lib")
#pragma comment(lib, "ole32.lib")
#pragma comment(lib, "shell32.lib")
#pragma comment(lib, "advapi32.lib")
#pragma comment(lib, "gdi32.lib")
#pragma comment(lib, "msimg32.lib")
#pragma comment(lib, "user32.lib")
#pragma comment(lib, "uuid.lib")

namespace {

constexpr int IDI_APP_ICON    = 1;
constexpr int IDR_PAYLOAD_CAB = 101;
constexpr int IDB_HEADER_LOGO = 102;

constexpr int IDC_EDIT_DIR      = 1001;
constexpr int IDC_BTN_BROWSE    = 1002;
constexpr int IDC_CHK_DESKTOP   = 1003;
constexpr int IDC_CHK_STARTMENU = 1004;
constexpr int IDC_CHK_LAUNCH    = 1005;
constexpr int IDC_PROGRESS      = 1006;
constexpr int IDC_STATUS        = 1007;
constexpr int IDC_BTN_INSTALL   = 1008;
constexpr int IDC_BTN_CANCEL    = 1009;

constexpr UINT WM_APP_PROGRESS = WM_APP + 1;
constexpr UINT WM_APP_DONE     = WM_APP + 2;

const wchar_t* kAppName = L"Driver '76 ReLifted";
const wchar_t* kFolderName = L"Driver 76 ReLifted";
const wchar_t* kLauncherExeName = L"Driver 76 ReLifted.exe";
const wchar_t* kUninstallRegKey = L"Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\Driver76ReLifted";

struct PayloadResource {
    const uint8_t* data = nullptr;
    size_t size = 0;
};

struct FdiHandle {
    bool is_mem = false;
    const uint8_t* mem = nullptr;
    size_t mem_size = 0;
    size_t mem_pos = 0;
    HANDLE hfile = INVALID_HANDLE_VALUE;
};

struct ExtractState {
    PayloadResource cab{};
    std::wstring target_dir;
    HWND hwnd = nullptr;
    uint64_t total_uncompressed = 0;
    std::atomic<uint64_t> bytes_written{0};
    std::atomic<int> files_extracted{0};
    std::atomic<bool>* cancel_requested = nullptr;
    std::wstring current_file;
    std::wstring error_message;
};

ExtractState* g_extract = nullptr;

std::wstring Utf8ToWide(const char* s) {
    if (!s || !*s) return {};
    int n = MultiByteToWideChar(CP_UTF8, 0, s, -1, nullptr, 0);
    if (n <= 1) {
        n = MultiByteToWideChar(CP_ACP, 0, s, -1, nullptr, 0);
        if (n <= 1) return {};
        std::wstring out(static_cast<size_t>(n - 1), L'\0');
        MultiByteToWideChar(CP_ACP, 0, s, -1, out.data(), n);
        return out;
    }
    std::wstring out(static_cast<size_t>(n - 1), L'\0');
    MultiByteToWideChar(CP_UTF8, 0, s, -1, out.data(), n);
    return out;
}

bool EnsureDirectoryRecursive(const std::wstring& dir) {
    if (dir.empty()) return false;
    DWORD attr = GetFileAttributesW(dir.c_str());
    if (attr != INVALID_FILE_ATTRIBUTES && (attr & FILE_ATTRIBUTE_DIRECTORY)) return true;

    size_t pos = dir.find_last_of(L"\\/");
    if (pos != std::wstring::npos && pos > 2) {
        if (!EnsureDirectoryRecursive(dir.substr(0, pos))) return false;
    }
    if (CreateDirectoryW(dir.c_str(), nullptr)) return true;
    return GetLastError() == ERROR_ALREADY_EXISTS;
}

std::wstring JoinPath(const std::wstring& a, const std::wstring& b) {
    if (a.empty()) return b;
    if (b.empty()) return a;
    if (a.back() == L'\\' || a.back() == L'/') return a + b;
    return a + L"\\" + b;
}

bool IsSafeRelativePath(const std::wstring& rel) {
    if (rel.empty()) return false;
    if (rel[0] == L'\\' || rel[0] == L'/' || (rel.size() >= 2 && rel[1] == L':')) return false;
    size_t start = 0;
    while (start <= rel.size()) {
        size_t end = rel.find_first_of(L"\\/", start);
        std::wstring part = (end == std::wstring::npos) ? rel.substr(start) : rel.substr(start, end - start);
        if (part == L"..") return false;
        if (end == std::wstring::npos) break;
        start = end + 1;
    }
    return true;
}

std::wstring GetKnownFolderPathStr(REFKNOWNFOLDERID id) {
    PWSTR raw = nullptr;
    std::wstring result;
    if (SUCCEEDED(SHGetKnownFolderPath(id, 0, nullptr, &raw)) && raw) {
        result = raw;
        CoTaskMemFree(raw);
    }
    return result;
}

std::wstring DefaultInstallDir() {
    std::wstring local = GetKnownFolderPathStr(FOLDERID_LocalAppData);
    if (local.empty()) {
        wchar_t buf[MAX_PATH]{};
        DWORD n = GetEnvironmentVariableW(L"LOCALAPPDATA", buf, MAX_PATH);
        if (n > 0 && n < MAX_PATH) local.assign(buf, n);
    }
    if (local.empty()) return JoinPath(L"C:\\", kFolderName);
    return JoinPath(JoinPath(local, L"Programs"), kFolderName);
}

bool LoadPayloadResource(PayloadResource& out) {
    HRSRC hres = FindResourceW(nullptr, MAKEINTRESOURCEW(IDR_PAYLOAD_CAB), RT_RCDATA);
    if (!hres) return false;
    DWORD sz = SizeofResource(nullptr, hres);
    HGLOBAL hglob = LoadResource(nullptr, hres);
    if (!hglob || sz == 0) return false;
    const void* ptr = LockResource(hglob);
    if (!ptr) return false;
    out.data = static_cast<const uint8_t*>(ptr);
    out.size = static_cast<size_t>(sz);
    return true;
}

// --- Cabinet FDI callbacks ---

FNALLOC(FdiAlloc) { return HeapAlloc(GetProcessHeap(), 0, cb); }
FNFREE(FdiFree) {
    if (pv) HeapFree(GetProcessHeap(), 0, pv);
}

FNOPEN(FdiOpen) {
    if (pszFile && std::strcmp(pszFile, "mem://payload.cab") == 0 && g_extract) {
        auto* h = new FdiHandle();
        h->is_mem = true;
        h->mem = g_extract->cab.data;
        h->mem_size = g_extract->cab.size;
        h->mem_pos = 0;
        return reinterpret_cast<INT_PTR>(h);
    }
    return -1;
}

FNREAD(FdiRead) {
    auto* h = reinterpret_cast<FdiHandle*>(hf);
    if (!h) return static_cast<UINT>(-1);
    if (h->is_mem) {
        if (h->mem_pos >= h->mem_size) return 0;
        size_t avail = h->mem_size - h->mem_pos;
        size_t n = std::min<size_t>(avail, cb);
        std::memcpy(pv, h->mem + h->mem_pos, n);
        h->mem_pos += n;
        return static_cast<UINT>(n);
    }
    DWORD read = 0;
    if (!ReadFile(h->hfile, pv, cb, &read, nullptr)) return static_cast<UINT>(-1);
    return static_cast<UINT>(read);
}

FNWRITE(FdiWrite) {
    auto* h = reinterpret_cast<FdiHandle*>(hf);
    if (!h || h->is_mem) return static_cast<UINT>(-1);
    if (g_extract && g_extract->cancel_requested && g_extract->cancel_requested->load()) {
        g_extract->error_message = L"Installation cancelled by user.";
        return static_cast<UINT>(-1);
    }
    DWORD written = 0;
    if (!WriteFile(h->hfile, pv, cb, &written, nullptr) || written != cb) {
        if (g_extract && g_extract->error_message.empty()) {
            g_extract->error_message = L"Failed to write file (disk full or file in use).";
        }
        return static_cast<UINT>(-1);
    }
    if (g_extract) {
        uint64_t total = g_extract->bytes_written.fetch_add(written) + written;
        if (g_extract->hwnd && g_extract->total_uncompressed > 0) {
            int pct = static_cast<int>((total * 100ULL) / g_extract->total_uncompressed);
            if (pct > 99) pct = 99;
            PostMessageW(g_extract->hwnd, WM_APP_PROGRESS, static_cast<WPARAM>(pct), 0);
        }
    }
    return static_cast<UINT>(written);
}

FNCLOSE(FdiClose) {
    auto* h = reinterpret_cast<FdiHandle*>(hf);
    if (!h) return -1;
    if (!h->is_mem && h->hfile != INVALID_HANDLE_VALUE) {
        CloseHandle(h->hfile);
    }
    delete h;
    return 0;
}

FNSEEK(FdiSeek) {
    auto* h = reinterpret_cast<FdiHandle*>(hf);
    if (!h) return -1;
    if (h->is_mem) {
        int64_t base = 0;
        if (seektype == SEEK_SET) base = 0;
        else if (seektype == SEEK_CUR) base = static_cast<int64_t>(h->mem_pos);
        else if (seektype == SEEK_END) base = static_cast<int64_t>(h->mem_size);
        else return -1;
        int64_t next = base + dist;
        if (next < 0) next = 0;
        if (next > static_cast<int64_t>(h->mem_size)) next = static_cast<int64_t>(h->mem_size);
        h->mem_pos = static_cast<size_t>(next);
        return static_cast<long>(h->mem_pos);
    }
    DWORD move = FILE_BEGIN;
    if (seektype == SEEK_CUR) move = FILE_CURRENT;
    else if (seektype == SEEK_END) move = FILE_END;
    DWORD pos = SetFilePointer(h->hfile, dist, nullptr, move);
    if (pos == INVALID_SET_FILE_POINTER && GetLastError() != NO_ERROR) return -1;
    return static_cast<long>(pos);
}

FNFDINOTIFY(FdiNotifyCount) {
    if (fdint == fdintCOPY_FILE && pfdin && g_extract) {
        g_extract->total_uncompressed += static_cast<uint64_t>(pfdin->cb);
        return 0;
    }
    return 0;
}

FNFDINOTIFY(FdiNotifyExtract) {
    if (!g_extract) return -1;
    switch (fdint) {
        case fdintCOPY_FILE: {
            if (g_extract->cancel_requested && g_extract->cancel_requested->load()) {
                g_extract->error_message = L"Installation cancelled by user.";
                return -1;
            }
            std::wstring rel = Utf8ToWide(pfdin->psz1);
            std::replace(rel.begin(), rel.end(), L'/', L'\\');
            if (!IsSafeRelativePath(rel)) {
                g_extract->error_message = L"Invalid archive entry path: " + rel;
                return -1;
            }
            std::wstring full = JoinPath(g_extract->target_dir, rel);

            // Preserve existing user configuration when upgrading in place.
            if (_wcsicmp(rel.c_str(), L"data\\PSPNative.ini") == 0 &&
                GetFileAttributesW(full.c_str()) != INVALID_FILE_ATTRIBUTES) {
                g_extract->bytes_written.fetch_add(static_cast<uint64_t>(pfdin->cb));
                return 0;
            }

            size_t slash = full.find_last_of(L'\\');
            if (slash != std::wstring::npos) {
                if (!EnsureDirectoryRecursive(full.substr(0, slash))) {
                    g_extract->error_message = L"Could not create directory for " + rel;
                    return -1;
                }
            }
            g_extract->current_file = rel;
            if (g_extract->hwnd) {
                auto* statusText = new std::wstring(L"Extracting " + rel + L"...");
                PostMessageW(g_extract->hwnd, WM_APP_PROGRESS, static_cast<WPARAM>(-1),
                             reinterpret_cast<LPARAM>(statusText));
            }

            HANDLE hf = CreateFileW(full.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS,
                                    FILE_ATTRIBUTE_NORMAL, nullptr);
            if (hf == INVALID_HANDLE_VALUE) {
                DWORD err = GetLastError();
                if (err == ERROR_SHARING_VIOLATION || err == ERROR_ACCESS_DENIED) {
                    g_extract->error_message =
                        L"Cannot overwrite " + rel + L". Close Driver '76 ReLifted if it is running and try again.";
                } else {
                    g_extract->error_message = L"Cannot create file: " + full;
                }
                return -1;
            }
            auto* h = new FdiHandle();
            h->is_mem = false;
            h->hfile = hf;
            return reinterpret_cast<INT_PTR>(h);
        }
        case fdintCLOSE_FILE_INFO: {
            auto* h = reinterpret_cast<FdiHandle*>(pfdin->hf);
            if (h) {
                if (!h->is_mem && h->hfile != INVALID_HANDLE_VALUE) {
                    CloseHandle(h->hfile);
                }
                delete h;
            }
            g_extract->files_extracted.fetch_add(1);
            return TRUE;
        }
        case fdintNEXT_CABINET:
            return -1;
        default:
            return 0;
    }
}

bool RunCabinetExtraction(ExtractState& state) {
    g_extract = &state;
    ERF erf{};
    HFDI hfdi = FDICreate(FdiAlloc, FdiFree, FdiOpen, FdiRead, FdiWrite, FdiClose, FdiSeek, cpuUNKNOWN, &erf);
    if (!hfdi) {
        state.error_message = L"Failed to initialize Windows Cabinet extractor.";
        g_extract = nullptr;
        return false;
    }

    char cabName[] = "payload.cab";
    char cabPath[] = "mem://";

    state.total_uncompressed = 0;
    FDICopy(hfdi, cabName, cabPath, 0, FdiNotifyCount, nullptr, nullptr);
    if (state.total_uncompressed == 0) state.total_uncompressed = 1;

    BOOL ok = FDICopy(hfdi, cabName, cabPath, 0, FdiNotifyExtract, nullptr, nullptr);
    FDIDestroy(hfdi);
    g_extract = nullptr;

    if (!ok) {
        if (state.error_message.empty()) {
            state.error_message = L"Extraction failed while unpacking installer files.";
        }
        return false;
    }
    return true;
}

bool CreateShortcut(const std::wstring& lnkPath, const std::wstring& targetExe, const std::wstring& workDir,
                    const std::wstring& desc, const std::wstring& gameIcon = {}) {
    IShellLinkW* psl = nullptr;
    HRESULT hr = CoCreateInstance(CLSID_ShellLink, nullptr, CLSCTX_INPROC_SERVER, IID_IShellLinkW,
                                  reinterpret_cast<void**>(&psl));
    if (FAILED(hr) || !psl) return false;

    psl->SetPath(targetExe.c_str());
    psl->SetWorkingDirectory(workDir.c_str());
    psl->SetDescription(desc.c_str());
    psl->SetIconLocation(gameIcon.empty() ? targetExe.c_str() : gameIcon.c_str(), 0);
    if (!gameIcon.empty()) {
        const std::wstring args = L"--manifest \"" + JoinPath(workDir, L"relifted.game.json") + L"\"";
        psl->SetArguments(args.c_str());
    }

    IPersistFile* ppf = nullptr;
    hr = psl->QueryInterface(IID_IPersistFile, reinterpret_cast<void**>(&ppf));
    bool ok = false;
    if (SUCCEEDED(hr) && ppf) {
        size_t slash = lnkPath.find_last_of(L'\\');
        if (slash != std::wstring::npos) EnsureDirectoryRecursive(lnkPath.substr(0, slash));
        ok = SUCCEEDED(ppf->Save(lnkPath.c_str(), TRUE));
        ppf->Release();
    }
    psl->Release();
    return ok;
}

void RegisterUninstaller(const std::wstring& installDir, uint64_t totalBytes) {
    HKEY hKey = nullptr;
    if (RegCreateKeyExW(HKEY_CURRENT_USER, kUninstallRegKey, 0, nullptr, 0, KEY_WRITE, nullptr, &hKey, nullptr) !=
        ERROR_SUCCESS) {
        return;
    }
    auto setStr = [&](const wchar_t* name, const std::wstring& val) {
        RegSetValueExW(hKey, name, 0, REG_SZ, reinterpret_cast<const BYTE*>(val.c_str()),
                       static_cast<DWORD>((val.size() + 1) * sizeof(wchar_t)));
    };
    auto setDword = [&](const wchar_t* name, DWORD val) {
        RegSetValueExW(hKey, name, 0, REG_DWORD, reinterpret_cast<const BYTE*>(&val), sizeof(DWORD));
    };

    std::wstring launcherExe = JoinPath(installDir, kLauncherExeName);
    std::wstring uninstallExe = JoinPath(installDir, L"Uninstall.exe");
    std::wstring versionW = Utf8ToWide(RELIFTED_VER_STR);

    setStr(L"DisplayName", kAppName);
    setStr(L"DisplayVersion", versionW);
    setStr(L"Publisher", L"ReLifted");
    setStr(L"InstallLocation", installDir);
    setStr(L"DisplayIcon", launcherExe + L",0");
    setStr(L"UninstallString", L"\"" + uninstallExe + L"\"");
    setStr(L"QuietUninstallString", L"\"" + uninstallExe + L"\" --silent");
    setStr(L"URLInfoAbout", L"https://github.com/ReLifted/Driver-76");
    setDword(L"EstimatedSize", static_cast<DWORD>(totalBytes / 1024ULL));
    setDword(L"NoModify", 1);
    setDword(L"NoRepair", 1);

    RegCloseKey(hKey);
}

bool PerformInstall(const std::wstring& installDir, bool desktopShortcut, bool startMenuShortcut, HWND hwnd,
                    std::wstring& outError, std::atomic<bool>& cancelFlag) {
    if (!EnsureDirectoryRecursive(installDir)) {
        outError = L"Cannot create installation folder:\n" + installDir;
        return false;
    }

    ExtractState state{};
    if (!LoadPayloadResource(state.cab)) {
        outError = L"Installer payload is missing or corrupted.";
        return false;
    }
    state.target_dir = installDir;
    state.hwnd = hwnd;
    state.cancel_requested = &cancelFlag;

    if (!RunCabinetExtraction(state)) {
        outError = state.error_message;
        return false;
    }

    std::wstring launcherExe = JoinPath(installDir, kLauncherExeName);
    std::wstring uninstallExe = JoinPath(installDir, L"Uninstall.exe");

    if (!relifted::RegisterGame(installDir)) {
        outError = L"ReLifted Launcher setup failed. Repair or update ReLifted Launcher and retry.";
        return false;
    }

    if (desktopShortcut) {
        std::wstring desktop = GetKnownFolderPathStr(FOLDERID_Desktop);
        if (!desktop.empty()) {
            CreateShortcut(JoinPath(desktop, L"Driver 76 ReLifted.lnk"), relifted::SharedLauncher(), installDir,
                           L"Driver '76 (PSP, 2007) — Native Windows x64 PC Port", launcherExe);
        }
    }
    if (startMenuShortcut) {
        std::wstring programs = GetKnownFolderPathStr(FOLDERID_Programs);
        if (!programs.empty()) {
            std::wstring menuDir = JoinPath(programs, kFolderName);
            CreateShortcut(JoinPath(menuDir, L"Driver 76 ReLifted.lnk"), relifted::SharedLauncher(), installDir,
                           L"Driver '76 (PSP, 2007) — Native Windows x64 PC Port", launcherExe);
            CreateShortcut(JoinPath(menuDir, L"Uninstall Driver 76 ReLifted.lnk"), uninstallExe, installDir,
                           L"Uninstall Driver '76 ReLifted (keeps saves and disc files)");
        }
    }

    RegisterUninstaller(installDir, state.total_uncompressed);
    if (hwnd) PostMessageW(hwnd, WM_APP_PROGRESS, 100, 0);
    return true;
}

bool PickFolderModern(HWND owner, std::wstring& inOutDir) {
    IFileOpenDialog* pfd = nullptr;
    HRESULT hr = CoCreateInstance(CLSID_FileOpenDialog, nullptr, CLSCTX_INPROC_SERVER, IID_IFileOpenDialog,
                                  reinterpret_cast<void**>(&pfd));
    if (FAILED(hr) || !pfd) return false;

    DWORD opts = 0;
    pfd->GetOptions(&opts);
    pfd->SetOptions(opts | FOS_PICKFOLDERS | FOS_FORCEFILESYSTEM);
    pfd->SetTitle(L"Choose installation folder for Driver '76 ReLifted");

    IShellItem* psiInit = nullptr;
    if (!inOutDir.empty() && SUCCEEDED(SHCreateItemFromParsingName(inOutDir.c_str(), nullptr, IID_IShellItem,
                                                                   reinterpret_cast<void**>(&psiInit)))) {
        pfd->SetFolder(psiInit);
        psiInit->Release();
    }

    bool picked = false;
    if (SUCCEEDED(pfd->Show(owner))) {
        IShellItem* psi = nullptr;
        if (SUCCEEDED(pfd->GetResult(&psi)) && psi) {
            PWSTR path = nullptr;
            if (SUCCEEDED(psi->GetDisplayName(SIGDN_FILESYSPATH, &path)) && path) {
                inOutDir = path;
                CoTaskMemFree(path);
                picked = true;
            }
            psi->Release();
        }
    }
    pfd->Release();
    return picked;
}

// --- GUI Window ---

struct GuiState {
    HWND hwnd = nullptr;
    HWND hEditDir = nullptr;
    HWND hBtnBrowse = nullptr;
    HWND hChkDesktop = nullptr;
    HWND hChkStartMenu = nullptr;
    HWND hChkLaunch = nullptr;
    HWND hProgress = nullptr;
    HWND hStatus = nullptr;
    HWND hBtnInstall = nullptr;
    HWND hBtnCancel = nullptr;
    HFONT hFont = nullptr;
    HFONT hFontTitle = nullptr;
    HFONT hFontSmall = nullptr;
    HBITMAP hLogo = nullptr;
    int logoW = 0;
    int logoH = 0;
    UINT dpi = 96;
    bool installing = false;
    bool installed = false;
    std::atomic<bool> cancel_requested{false};
    std::thread worker;
    std::wstring install_dir;
    std::wstring error_msg;
};

int ScaleDpi(int px, UINT dpi) { return MulDiv(px, static_cast<int>(dpi), 96); }

LRESULT CALLBACK MainWndProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam) {
    auto* ui = reinterpret_cast<GuiState*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));

    switch (msg) {
        case WM_CREATE: {
            auto* cs = reinterpret_cast<CREATESTRUCTW*>(lParam);
            ui = reinterpret_cast<GuiState*>(cs->lpCreateParams);
            SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(ui));
            ui->hwnd = hwnd;

            BOOL dark = TRUE;
            DwmSetWindowAttribute(hwnd, 20 /*DWMWA_USE_IMMERSIVE_DARK_MODE*/, &dark, sizeof(dark));

            UINT dpi = 96;
            if (HMODULE hUser = GetModuleHandleW(L"user32.dll")) {
                using GetDpiForWindowFn = UINT(WINAPI*)(HWND);
                if (auto fn = reinterpret_cast<GetDpiForWindowFn>(GetProcAddress(hUser, "GetDpiForWindow"))) {
                    dpi = fn(hwnd);
                }
            }
            ui->dpi = dpi;
            auto S = [&](int v) { return ScaleDpi(v, dpi); };

            ui->hFont = CreateFontW(-S(13), 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE, DEFAULT_CHARSET,
                                    OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY,
                                    DEFAULT_PITCH | FF_SWISS, L"Segoe UI");
            ui->hFontTitle = CreateFontW(-S(20), 0, 0, 0, FW_BOLD, FALSE, FALSE, FALSE, DEFAULT_CHARSET,
                                         OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY,
                                         DEFAULT_PITCH | FF_SWISS, L"Segoe UI");
            ui->hFontSmall = CreateFontW(-S(12), 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE, DEFAULT_CHARSET,
                                         OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY,
                                         DEFAULT_PITCH | FF_SWISS, L"Segoe UI");

            HINSTANCE hInst = cs->hInstance;

            ui->hLogo = static_cast<HBITMAP>(LoadImageW(
                hInst, MAKEINTRESOURCEW(IDB_HEADER_LOGO), IMAGE_BITMAP, 0, 0, LR_CREATEDIBSECTION));
            if (ui->hLogo) {
                BITMAP bm{};
                if (GetObjectW(ui->hLogo, sizeof(bm), &bm) > 0) {
                    ui->logoW = bm.bmWidth;
                    ui->logoH = bm.bmHeight;
                }
            }

            HWND hLblDir = CreateWindowExW(0, L"STATIC", L"Installation folder:", WS_CHILD | WS_VISIBLE,
                                           S(20), S(104), S(300), S(18), hwnd, nullptr, hInst, nullptr);
            SendMessageW(hLblDir, WM_SETFONT, reinterpret_cast<WPARAM>(ui->hFont), TRUE);

            std::wstring defDir = DefaultInstallDir();
            ui->hEditDir = CreateWindowExW(WS_EX_CLIENTEDGE, L"EDIT", defDir.c_str(),
                                           WS_CHILD | WS_VISIBLE | WS_TABSTOP | ES_AUTOHSCROLL,
                                           S(20), S(126), S(400), S(26), hwnd,
                                           reinterpret_cast<HMENU>(IDC_EDIT_DIR), hInst, nullptr);
            SendMessageW(ui->hEditDir, WM_SETFONT, reinterpret_cast<WPARAM>(ui->hFont), TRUE);

            ui->hBtnBrowse = CreateWindowExW(0, L"BUTTON", L"Browse...",
                                             WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_PUSHBUTTON,
                                             S(428), S(125), S(86), S(28), hwnd,
                                             reinterpret_cast<HMENU>(IDC_BTN_BROWSE), hInst, nullptr);
            SendMessageW(ui->hBtnBrowse, WM_SETFONT, reinterpret_cast<WPARAM>(ui->hFont), TRUE);

            ui->hChkDesktop = CreateWindowExW(0, L"BUTTON", L"Create Desktop shortcut",
                                              WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_AUTOCHECKBOX,
                                              S(20), S(168), S(260), S(22), hwnd,
                                              reinterpret_cast<HMENU>(IDC_CHK_DESKTOP), hInst, nullptr);
            SendMessageW(ui->hChkDesktop, WM_SETFONT, reinterpret_cast<WPARAM>(ui->hFont), TRUE);
            SendMessageW(ui->hChkDesktop, BM_SETCHECK, BST_CHECKED, 0);

            ui->hChkStartMenu = CreateWindowExW(0, L"BUTTON", L"Create Start Menu shortcut",
                                                WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_AUTOCHECKBOX,
                                                S(20), S(194), S(260), S(22), hwnd,
                                                reinterpret_cast<HMENU>(IDC_CHK_STARTMENU), hInst, nullptr);
            SendMessageW(ui->hChkStartMenu, WM_SETFONT, reinterpret_cast<WPARAM>(ui->hFont), TRUE);
            SendMessageW(ui->hChkStartMenu, BM_SETCHECK, BST_CHECKED, 0);

            ui->hChkLaunch = CreateWindowExW(0, L"BUTTON", L"Launch Driver '76 ReLifted after installation",
                                             WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_AUTOCHECKBOX,
                                             S(20), S(220), S(380), S(22), hwnd,
                                             reinterpret_cast<HMENU>(IDC_CHK_LAUNCH), hInst, nullptr);
            SendMessageW(ui->hChkLaunch, WM_SETFONT, reinterpret_cast<WPARAM>(ui->hFont), TRUE);
            SendMessageW(ui->hChkLaunch, BM_SETCHECK, BST_CHECKED, 0);

            std::wstring readyMsg = L"Ready to install (~" + std::to_wstring(RELIFTED_UNCOMPRESSED_MB) +
                                    L" MB required). Select your ULES-00740 ISO in the launcher after setup.";
            ui->hStatus = CreateWindowExW(0, L"STATIC", readyMsg.c_str(),
                                          WS_CHILD | WS_VISIBLE | SS_PATHELLIPSIS,
                                          S(20), S(258), S(494), S(20), hwnd,
                                          reinterpret_cast<HMENU>(IDC_STATUS), hInst, nullptr);
            SendMessageW(ui->hStatus, WM_SETFONT, reinterpret_cast<WPARAM>(ui->hFontSmall), TRUE);

            ui->hProgress = CreateWindowExW(0, PROGRESS_CLASSW, nullptr, WS_CHILD | WS_VISIBLE | PBS_SMOOTH,
                                            S(20), S(284), S(494), S(22), hwnd,
                                            reinterpret_cast<HMENU>(IDC_PROGRESS), hInst, nullptr);
            SendMessageW(ui->hProgress, PBM_SETRANGE, 0, MAKELPARAM(0, 100));

            ui->hBtnInstall = CreateWindowExW(0, L"BUTTON", L"Install",
                                              WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_DEFPUSHBUTTON,
                                              S(320), S(322), S(96), S(30), hwnd,
                                              reinterpret_cast<HMENU>(IDC_BTN_INSTALL), hInst, nullptr);
            SendMessageW(ui->hBtnInstall, WM_SETFONT, reinterpret_cast<WPARAM>(ui->hFont), TRUE);

            ui->hBtnCancel = CreateWindowExW(0, L"BUTTON", L"Cancel",
                                             WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_PUSHBUTTON,
                                             S(424), S(322), S(90), S(30), hwnd,
                                             reinterpret_cast<HMENU>(IDC_BTN_CANCEL), hInst, nullptr);
            SendMessageW(ui->hBtnCancel, WM_SETFONT, reinterpret_cast<WPARAM>(ui->hFont), TRUE);
            return 0;
        }

        case WM_PAINT: {
            PAINTSTRUCT ps{};
            HDC hdc = BeginPaint(hwnd, &ps);
            if (ui) {
                auto S = [&](int v) { return ScaleDpi(v, ui->dpi); };
                RECT rc{};
                GetClientRect(hwnd, &rc);

                // Retro 1970s dark charcoal banner + warm amber accent line matching the launcher.
                RECT banner{0, 0, rc.right, S(86)};
                HBRUSH brBanner = CreateSolidBrush(RGB(23, 20, 18));
                FillRect(hdc, &banner, brBanner);
                DeleteObject(brBanner);

                RECT stripe{0, S(82), rc.right, S(86)};
                HBRUSH brStripe = CreateSolidBrush(RGB(230, 138, 30));
                FillRect(hdc, &stripe, brStripe);
                DeleteObject(brStripe);

                SetBkMode(hdc, TRANSPARENT);
                int textLeft = S(20);
                if (ui->hLogo && ui->logoW > 0 && ui->logoH > 0) {
                    int dstH = S(58);
                    int dstW = MulDiv(dstH, ui->logoW, ui->logoH);
                    int dstX = S(16);
                    int dstY = S(12);
                    HDC memDc = CreateCompatibleDC(hdc);
                    if (memDc) {
                        HGDIOBJ oldBmp = SelectObject(memDc, ui->hLogo);
                        BLENDFUNCTION bf{};
                        bf.BlendOp = AC_SRC_OVER;
                        bf.SourceConstantAlpha = 255;
                        bf.AlphaFormat = AC_SRC_ALPHA;
                        AlphaBlend(hdc, dstX, dstY, dstW, dstH, memDc, 0, 0, ui->logoW, ui->logoH, bf);
                        SelectObject(memDc, oldBmp);
                        DeleteDC(memDc);
                    }
                    textLeft = dstX + dstW + S(14);
                }

                SetTextColor(hdc, RGB(248, 240, 224));
                HGDIOBJ oldFont = SelectObject(hdc, ui->hFontTitle);
                std::wstring hdr = (ui->hLogo ? L"RELIFTED  v" : L"DRIVER '76 RELIFTED  v") + Utf8ToWide(RELIFTED_VER_STR);
                RECT rTitle{textLeft, S(12), rc.right - S(16), S(40)};
                DrawTextW(hdc, hdr.c_str(), -1, &rTitle, DT_LEFT | DT_SINGLELINE | DT_VCENTER);

                SelectObject(hdc, ui->hFontSmall);
                SetTextColor(hdc, RGB(214, 198, 176));
                RECT rSub{textLeft, S(42), rc.right - S(16), S(76)};
                DrawTextW(hdc,
                          L"Windows 10/11 x64 \u00B7 DirectX 12 \u00B7 ULES-00740 offline port.\n"
                          L"Installs launcher + runtime. Existing saves are preserved.",
                          -1, &rSub, DT_LEFT | DT_WORDBREAK);
                SelectObject(hdc, oldFont);
            }
            EndPaint(hwnd, &ps);
            return 0;
        }

        case WM_COMMAND: {
            if (!ui) break;
            int id = LOWORD(wParam);
            if (id == IDC_BTN_BROWSE && !ui->installing) {
                wchar_t buf[MAX_PATH * 4]{};
                GetWindowTextW(ui->hEditDir, buf, static_cast<int>(std::size(buf)));
                std::wstring picked = buf;
                if (PickFolderModern(hwnd, picked)) {
                    SetWindowTextW(ui->hEditDir, picked.c_str());
                }
            } else if (id == IDC_BTN_INSTALL && !ui->installing) {
                if (ui->installed) {
                    DestroyWindow(hwnd);
                    return 0;
                }
                wchar_t buf[MAX_PATH * 4]{};
                GetWindowTextW(ui->hEditDir, buf, static_cast<int>(std::size(buf)));
                std::wstring dir = buf;
                while (!dir.empty() && (dir.back() == L' ' || dir.back() == L'\t')) dir.pop_back();
                if (dir.empty()) {
                    MessageBoxW(hwnd, L"Please choose a valid installation folder.", kAppName, MB_OK | MB_ICONWARNING);
                    return 0;
                }
                ui->install_dir = dir;
                ui->installing = true;
                ui->cancel_requested.store(false);
                ui->error_msg.clear();

                EnableWindow(ui->hEditDir, FALSE);
                EnableWindow(ui->hBtnBrowse, FALSE);
                EnableWindow(ui->hChkDesktop, FALSE);
                EnableWindow(ui->hChkStartMenu, FALSE);
                EnableWindow(ui->hChkLaunch, FALSE);
                EnableWindow(ui->hBtnInstall, FALSE);
                SetWindowTextW(ui->hStatus, L"Starting installation...");
                SendMessageW(ui->hProgress, PBM_SETPOS, 0, 0);

                bool desk = (SendMessageW(ui->hChkDesktop, BM_GETCHECK, 0, 0) == BST_CHECKED);
                bool menu = (SendMessageW(ui->hChkStartMenu, BM_GETCHECK, 0, 0) == BST_CHECKED);

                if (ui->worker.joinable()) ui->worker.join();
                ui->worker = std::thread([ui, dir, desk, menu]() {
                    CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
                    std::wstring err;
                    bool ok = PerformInstall(dir, desk, menu, ui->hwnd, err, ui->cancel_requested);
                    ui->error_msg = err;
                    CoUninitialize();
                    PostMessageW(ui->hwnd, WM_APP_DONE, ok ? 1 : 0, 0);
                });
            } else if (id == IDC_BTN_CANCEL) {
                if (ui->installing) {
                    ui->cancel_requested.store(true);
                    SetWindowTextW(ui->hStatus, L"Cancelling...");
                    EnableWindow(ui->hBtnCancel, FALSE);
                } else {
                    DestroyWindow(hwnd);
                }
            }
            return 0;
        }

        case WM_APP_PROGRESS: {
            if (!ui) break;
            if (wParam == static_cast<WPARAM>(-1) && lParam != 0) {
                auto* txt = reinterpret_cast<std::wstring*>(lParam);
                SetWindowTextW(ui->hStatus, txt->c_str());
                delete txt;
            } else {
                SendMessageW(ui->hProgress, PBM_SETPOS, wParam, 0);
            }
            return 0;
        }

        case WM_APP_DONE: {
            if (!ui) break;
            if (ui->worker.joinable()) ui->worker.join();
            ui->installing = false;
            bool ok = (wParam != 0);
            if (ok) {
                ui->installed = true;
                SendMessageW(ui->hProgress, PBM_SETPOS, 100, 0);
                SetWindowTextW(ui->hStatus, L"Installation complete!");
                bool launch = (SendMessageW(ui->hChkLaunch, BM_GETCHECK, 0, 0) == BST_CHECKED);
                if (launch) {
                    std::wstring launcher = JoinPath(ui->install_dir, kLauncherExeName);
                    ShellExecuteW(nullptr, L"open", launcher.c_str(), nullptr, ui->install_dir.c_str(), SW_SHOWNORMAL);
                    DestroyWindow(hwnd);
                    return 0;
                }
                SetWindowTextW(ui->hBtnInstall, L"Finish");
                EnableWindow(ui->hBtnInstall, TRUE);
                EnableWindow(ui->hBtnCancel, FALSE);
            } else {
                SetWindowTextW(ui->hStatus, ui->error_msg.empty() ? L"Installation failed." : ui->error_msg.c_str());
                EnableWindow(ui->hEditDir, TRUE);
                EnableWindow(ui->hBtnBrowse, TRUE);
                EnableWindow(ui->hChkDesktop, TRUE);
                EnableWindow(ui->hChkStartMenu, TRUE);
                EnableWindow(ui->hChkLaunch, TRUE);
                EnableWindow(ui->hBtnInstall, TRUE);
                EnableWindow(ui->hBtnCancel, TRUE);
                if (!ui->cancel_requested.load()) {
                    MessageBoxW(hwnd, ui->error_msg.c_str(), kAppName, MB_OK | MB_ICONERROR);
                }
            }
            return 0;
        }

        case WM_CLOSE:
            if (ui && ui->installing) {
                ui->cancel_requested.store(true);
                return 0;
            }
            DestroyWindow(hwnd);
            return 0;

        case WM_DESTROY:
            if (ui) {
                ui->cancel_requested.store(true);
                if (ui->worker.joinable()) ui->worker.join();
                if (ui->hFont) DeleteObject(ui->hFont);
                if (ui->hFontTitle) DeleteObject(ui->hFontTitle);
                if (ui->hFontSmall) DeleteObject(ui->hFontSmall);
                if (ui->hLogo) DeleteObject(ui->hLogo);
            }
            PostQuitMessage(0);
            return 0;

        case WM_CTLCOLORSTATIC: {
            HDC hdc = reinterpret_cast<HDC>(wParam);
            SetBkMode(hdc, TRANSPARENT);
            return reinterpret_cast<LRESULT>(GetSysColorBrush(COLOR_WINDOW));
        }
    }
    return DefWindowProcW(hwnd, msg, wParam, lParam);
}

}  // namespace

int WINAPI wWinMain(HINSTANCE hInst, HINSTANCE, PWSTR, int nCmdShow) {
    CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

    int argc = 0;
    wchar_t** argv = CommandLineToArgvW(GetCommandLineW(), &argc);
    bool silent = false;
    bool noLaunch = false;
    bool noShortcuts = false;
    std::wstring cliDir;
    for (int i = 1; argv && i < argc; ++i) {
        std::wstring a = argv[i];
        if (a == L"--silent" || a == L"/S") silent = true;
        else if (a == L"--no-launch") noLaunch = true;
        else if (a == L"--no-shortcuts") noShortcuts = true;
        else if ((a == L"--dir" || a == L"/D") && i + 1 < argc) cliDir = argv[++i];
    }
    if (argv) LocalFree(argv);

    if (silent) {
        std::wstring dir = cliDir.empty() ? DefaultInstallDir() : cliDir;
        std::wstring err;
        std::atomic<bool> cancel{false};
        bool ok = PerformInstall(dir, !noShortcuts, !noShortcuts, nullptr, err, cancel);
        if (ok && !noLaunch) {
            std::wstring launcher = JoinPath(dir, kLauncherExeName);
            ShellExecuteW(nullptr, L"open", launcher.c_str(), nullptr, dir.c_str(), SW_SHOWNORMAL);
        }
        CoUninitialize();
        return ok ? 0 : 1;
    }

    INITCOMMONCONTROLSEX icc{sizeof(icc), ICC_PROGRESS_CLASS | ICC_STANDARD_CLASSES};
    InitCommonControlsEx(&icc);

    HICON hIconBig = static_cast<HICON>(LoadImageW(
        hInst, MAKEINTRESOURCEW(IDI_APP_ICON), IMAGE_ICON,
        GetSystemMetrics(SM_CXICON), GetSystemMetrics(SM_CYICON), LR_DEFAULTCOLOR));
    HICON hIconSmall = static_cast<HICON>(LoadImageW(
        hInst, MAKEINTRESOURCEW(IDI_APP_ICON), IMAGE_ICON,
        GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON), LR_DEFAULTCOLOR));

    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = MainWndProc;
    wc.hInstance = hInst;
    wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    wc.hbrBackground = reinterpret_cast<HBRUSH>(COLOR_WINDOW + 1);
    wc.lpszClassName = L"Driver76ReLiftedSetupWindow";
    wc.hIcon = hIconBig ? hIconBig : LoadIconW(nullptr, IDI_APPLICATION);
    wc.hIconSm = hIconSmall ? hIconSmall : wc.hIcon;
    RegisterClassExW(&wc);

    GuiState ui{};
    UINT dpi = 96;
    if (HDC hdc = GetDC(nullptr)) {
        dpi = static_cast<UINT>(GetDeviceCaps(hdc, LOGPIXELSX));
        ReleaseDC(nullptr, hdc);
    }
    int winW = ScaleDpi(548, dpi);
    int winH = ScaleDpi(404, dpi);
    int screenW = GetSystemMetrics(SM_CXSCREEN);
    int screenH = GetSystemMetrics(SM_CYSCREEN);
    int posX = (screenW - winW) / 2;
    int posY = (screenH - winH) / 2;

    std::wstring winTitle = std::wstring(kAppName) + L" Setup";
    HWND hwnd = CreateWindowExW(0, wc.lpszClassName, winTitle.c_str(),
                                WS_OVERLAPPED | WS_CAPTION | WS_SYSMENU | WS_MINIMIZEBOX,
                                posX, posY, winW, winH, nullptr, nullptr, hInst, &ui);
    if (!hwnd) {
        CoUninitialize();
        return 1;
    }
    if (!cliDir.empty()) SetWindowTextW(ui.hEditDir, cliDir.c_str());

    ShowWindow(hwnd, nCmdShow);
    UpdateWindow(hwnd);

    MSG msg{};
    while (GetMessageW(&msg, nullptr, 0, 0) > 0) {
        if (!IsDialogMessageW(hwnd, &msg)) {
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
    }

    if (hIconBig) DestroyIcon(hIconBig);
    if (hIconSmall) DestroyIcon(hIconSmall);
    CoUninitialize();
    return 0;
}
