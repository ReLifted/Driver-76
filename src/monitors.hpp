#pragma once

#if defined(_WIN32)

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

#include <algorithm>
#include <string>
#include <vector>

namespace d76 {

struct MonitorInfo {
    RECT rect{};
    RECT work{};
    bool primary = false;
    std::wstring device_name;
    std::wstring friendly_name;

    int width() const noexcept { return std::max(1, static_cast<int>(rect.right - rect.left)); }
    int height() const noexcept { return std::max(1, static_cast<int>(rect.bottom - rect.top)); }
};

inline std::vector<MonitorInfo> enumerate_monitors() {
    std::vector<MonitorInfo> out;
    auto callback = [](HMONITOR hmon, HDC, LPRECT, LPARAM data) -> BOOL {
        auto *list = reinterpret_cast<std::vector<MonitorInfo> *>(data);
        MONITORINFOEXW mi{};
        mi.cbSize = sizeof(mi);
        if (!GetMonitorInfoW(hmon, &mi)) return TRUE;

        MonitorInfo info{};
        info.rect = mi.rcMonitor;
        info.work = mi.rcWork;
        info.primary = (mi.dwFlags & MONITORINFOF_PRIMARY) != 0;
        info.device_name = mi.szDevice;

        DISPLAY_DEVICEW dd{};
        dd.cb = sizeof(dd);
        if (EnumDisplayDevicesW(mi.szDevice, 0, &dd, 0) && dd.DeviceString[0] != L'\0') {
            info.friendly_name = dd.DeviceString;
        }
        list->push_back(std::move(info));
        return TRUE;
    };
    EnumDisplayMonitors(nullptr, nullptr, callback, reinterpret_cast<LPARAM>(&out));

    // Deterministic order across launcher and runtime: Primary first, then left-to-right, top-to-bottom.
    std::sort(out.begin(), out.end(), [](const MonitorInfo &a, const MonitorInfo &b) {
        if (a.primary != b.primary) return a.primary > b.primary;
        if (a.rect.left != b.rect.left) return a.rect.left < b.rect.left;
        if (a.rect.top != b.rect.top) return a.rect.top < b.rect.top;
        return a.device_name < b.device_name;
    });
    return out;
}

inline MonitorInfo resolve_monitor(int index) {
    const auto list = enumerate_monitors();
    if (!list.empty()) {
        if (index >= 0 && static_cast<std::size_t>(index) < list.size()) {
            return list[static_cast<std::size_t>(index)];
        }
        return list.front(); // Primary monitor
    }
    MonitorInfo fallback{};
    fallback.primary = true;
    fallback.rect = RECT{0, 0, std::max(1, GetSystemMetrics(SM_CXSCREEN)), std::max(1, GetSystemMetrics(SM_CYSCREEN))};
    fallback.work = fallback.rect;
    SystemParametersInfoW(SPI_GETWORKAREA, 0, &fallback.work, 0);
    return fallback;
}

inline std::wstring format_monitor_label(std::size_t zero_based_index, const MonitorInfo &m) {
    std::wstring label = L"Monitor " + std::to_wstring(zero_based_index + 1) + L": " +
                         std::to_wstring(m.width()) + L"x" + std::to_wstring(m.height());
    if (!m.friendly_name.empty() && m.friendly_name != L"Generic PnP Monitor") {
        label += L" - " + m.friendly_name;
    }
    if (m.primary) label += L" (Primary)";
    return label;
}

} // namespace d76

#endif
