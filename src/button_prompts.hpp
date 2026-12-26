#pragma once
// Dynamic on-screen button prompt atlas replacement for Driver '76 ReLifted
// (modeled after Need for Speed: Most Wanted ReLifted's button_prompts.cpp).
//
// Identifies Driver '76's 256x128 T8 UI icon atlas by its 64-bit word FNV-1a
// hash (0x266487cf21129936, matching ge_gpu_backend_dx12's 19-digit FNV seed)
// and hot-swaps the 13 PSP button prompt slots at 4x resolution (1024x512 RGBA8)
// based on the last active input device:
//   - PlayStation (Sony PS3/PS4/PS5/DualShock/DualSense): keeps native PSP art
//   - Xbox & all non-Sony controllers: crisp colored Xbox icons (A/B/X/Y/LB/RB/LT/RT/BACK/START/LS/D-Pad)
//   - Keyboard & Mouse: crisp dark keycaps & mouse icons reading live [Keyboard] bindings and context

#include "gamepad_bindings.hpp"
#include "keybindings.hpp"

#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#endif

#include <algorithm>
#include <array>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <string>
#include <vector>

namespace d76 {

enum class PromptDevice : std::uint8_t {
    Keyboard = 0,
    Xbox = 1,        // Xbox 360 / One / Series, XInput, and all non-Sony controllers
    PlayStation = 2, // Sony PS3 / PS4 / PS5 / DualShock / DualSense
};

enum class PromptMode : std::uint8_t {
    Auto = 0,
    Keyboard = 1,
    Xbox = 2,
    PlayStation = 3,
    Original = 4,
};

inline constexpr std::uint32_t kPromptAtlasOrigWidth = 256u;
inline constexpr std::uint32_t kPromptAtlasOrigHeight = 128u;
inline constexpr std::uint32_t kPromptAtlasScale = 4u;
inline constexpr std::uint32_t kPromptAtlasHiWidth = kPromptAtlasOrigWidth * kPromptAtlasScale;
inline constexpr std::uint32_t kPromptAtlasHiHeight = kPromptAtlasOrigHeight * kPromptAtlasScale;
inline constexpr std::uint64_t kPromptAtlasWord64Hash = 0x266487cf21129936ull;

inline PromptMode parse_prompt_mode(std::string_view raw) noexcept {
    while (!raw.empty() && std::isspace(static_cast<unsigned char>(raw.front()))) raw.remove_prefix(1);
    while (!raw.empty() && std::isspace(static_cast<unsigned char>(raw.back()))) raw.remove_suffix(1);
    std::string low(raw);
    std::transform(low.begin(), low.end(), low.begin(),
                   [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
    if (low == "keyboard" || low == "teclado" || low == "kbm" || low == "pc") return PromptMode::Keyboard;
    if (low == "xbox" || low == "360" || low == "xbox360") return PromptMode::Xbox;
    if (low == "playstation" || low == "ps" || low == "psp" || low == "sony" ||
        low == "ps3" || low == "ps4" || low == "ps5") return PromptMode::PlayStation;
    if (low == "original" || low == "off" || low == "0") return PromptMode::Original;
    return PromptMode::Auto;
}

inline bool is_sony_controller(const char *name, const char *guid) noexcept {
    // SDL3 GUID bytes 4..5 (hex chars [8..12]) store USB Vendor ID little-endian.
    // Sony Interactive Entertainment VID = 0x054C -> "4c05".
    if (guid != nullptr && std::strlen(guid) >= 12u) {
        auto eq_ci = [](char a, char b) noexcept {
            return std::tolower(static_cast<unsigned char>(a)) ==
                   std::tolower(static_cast<unsigned char>(b));
        };
        if (eq_ci(guid[8], '4') && eq_ci(guid[9], 'c') &&
            eq_ci(guid[10], '0') && eq_ci(guid[11], '5')) {
            return true;
        }
    }
    if (name != nullptr && *name != '\0') {
        std::string low(name);
        std::transform(low.begin(), low.end(), low.begin(),
                       [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
        if (low.find("playstation") != std::string::npos ||
            low.find("dualshock") != std::string::npos ||
            low.find("dualsense") != std::string::npos ||
            low.find("sony") != std::string::npos ||
            low.find("ps3") != std::string::npos ||
            low.find("ps4") != std::string::npos ||
            low.find("ps5") != std::string::npos ||
            low.find("sixaxis") != std::string::npos ||
            low == "wireless controller") {
            return true;
        }
    }
    return false;
}

namespace prompt_detail {

struct Color {
    float r, g, b;
};

constexpr Color kCapTop     = {0.22f, 0.22f, 0.24f};
constexpr Color kCapBottom  = {0.07f, 0.07f, 0.085f};
constexpr Color kRim        = {0.96f, 0.96f, 0.96f};
constexpr Color kText       = {0.99f, 0.99f, 0.99f};
constexpr Color kAmber      = {0.98f, 0.68f, 0.14f};
constexpr Color kXboxA      = {0.29f, 0.80f, 0.34f};
constexpr Color kXboxB      = {0.94f, 0.29f, 0.29f};
constexpr Color kXboxX      = {0.25f, 0.60f, 0.96f};
constexpr Color kXboxY      = {0.97f, 0.79f, 0.20f};
constexpr Color kXboxADark  = {0.09f, 0.28f, 0.11f};
constexpr Color kXboxBDark  = {0.32f, 0.08f, 0.08f};
constexpr Color kXboxXDark  = {0.07f, 0.18f, 0.34f};
constexpr Color kXboxYDark  = {0.34f, 0.25f, 0.05f};

inline Color mix_col(Color a, Color b, float t) noexcept {
    return {a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t};
}

inline float cov(float d) noexcept {
    return std::clamp(0.5f - d, 0.0f, 1.0f);
}

inline float rrect_sdf(float x, float y, float cx, float cy, float hw, float hh, float r) noexcept {
    const float rr = std::min(r, std::min(hw, hh));
    const float qx = std::fabs(x - cx) - hw + rr;
    const float qy = std::fabs(y - cy) - hh + rr;
    const float ox = std::max(qx, 0.0f);
    const float oy = std::max(qy, 0.0f);
    return std::sqrt(ox * ox + oy * oy) + std::min(std::max(qx, qy), 0.0f) - rr;
}

struct AtlasCanvas {
    std::uint32_t w{0u};
    std::uint32_t h{0u};
    std::vector<float> px; // straight-alpha RGBA float

    AtlasCanvas(std::uint32_t width, std::uint32_t height)
        : w(width), h(height), px(static_cast<std::size_t>(width) * height * 4u, 0.0f) {}

    void clear_rect(int x0, int y0, int x1, int y1) noexcept {
        x0 = std::max(0, x0);
        y0 = std::max(0, y0);
        x1 = std::min(static_cast<int>(w), x1);
        y1 = std::min(static_cast<int>(h), y1);
        for (int y = y0; y < y1; ++y) {
            float *row = &px[(static_cast<std::size_t>(y) * w + static_cast<std::size_t>(x0)) * 4u];
            std::memset(row, 0, static_cast<std::size_t>(x1 - x0) * 4u * sizeof(float));
        }
    }

    void blend(int x, int y, Color c, float a) noexcept {
        if (x < 0 || y < 0 || x >= static_cast<int>(w) || y >= static_cast<int>(h) || a <= 0.0f) return;
        if (a > 1.0f) a = 1.0f;
        float *p = &px[(static_cast<std::size_t>(y) * w + static_cast<std::size_t>(x)) * 4u];
        const float keep = p[3] * (1.0f - a);
        const float out_a = a + keep;
        if (out_a <= 1e-6f) return;
        p[0] = (c.r * a + p[0] * keep) / out_a;
        p[1] = (c.g * a + p[1] * keep) / out_a;
        p[2] = (c.b * a + p[2] * keep) / out_a;
        p[3] = out_a;
    }
};

template <typename SdfFn>
void draw_cap(AtlasCanvas &c, float x0, float y0, float x1, float y1,
              SdfFn sdf, float rim_thick, Color rim_col,
              Color top_col = kCapTop, Color bot_col = kCapBottom) noexcept {
    const int ix0 = std::max(0, static_cast<int>(std::floor(x0)) - 4);
    const int iy0 = std::max(0, static_cast<int>(std::floor(y0)) - 4);
    const int ix1 = std::min(static_cast<int>(c.w), static_cast<int>(std::ceil(x1)) + 4);
    const int iy1 = std::min(static_cast<int>(c.h), static_cast<int>(std::ceil(y1)) + 4);
    const float inv_h = 1.0f / std::max(y1 - y0, 1.0f);
    for (int y = iy0; y < iy1; ++y) {
        for (int x = ix0; x < ix1; ++x) {
            const float d = sdf(x + 0.5f, y + 0.5f);
            if (d > -0.5f && d < 3.5f) {
                const float ha = 0.50f * std::clamp(1.0f - d / 3.5f, 0.0f, 1.0f);
                c.blend(x, y, {0.0f, 0.0f, 0.0f}, ha);
            }
            const float outer = cov(d);
            if (outer <= 0.0f) continue;
            c.blend(x, y, rim_col, outer);
            const float t = std::clamp((y + 0.5f - y0) * inv_h, 0.0f, 1.0f);
            c.blend(x, y, mix_col(top_col, bot_col, t), cov(d + rim_thick));
        }
    }
}

inline void draw_filled_triangle(AtlasCanvas &c, float ax, float ay, float bx, float by,
                                 float cx, float cy, Color col) noexcept {
    const int ix0 = std::max(0, static_cast<int>(std::floor(std::min({ax, bx, cx}))) - 1);
    const int iy0 = std::max(0, static_cast<int>(std::floor(std::min({ay, by, cy}))) - 1);
    const int ix1 = std::min(static_cast<int>(c.w), static_cast<int>(std::ceil(std::max({ax, bx, cx}))) + 1);
    const int iy1 = std::min(static_cast<int>(c.h), static_cast<int>(std::ceil(std::max({ay, by, cy}))) + 1);
    auto edge = [](float x0, float y0, float x1, float y1, float px, float py) noexcept {
        return (px - x0) * (y1 - y0) - (py - y0) * (x1 - x0);
    };
    const float area = edge(ax, ay, bx, by, cx, cy);
    const float sign = area >= 0.0f ? 1.0f : -1.0f;
    for (int y = iy0; y < iy1; ++y) {
        for (int x = ix0; x < ix1; ++x) {
            int hits = 0;
            for (int sy = 0; sy < 4; ++sy) {
                for (int sx = 0; sx < 4; ++sx) {
                    const float px = x + (sx + 0.5f) * 0.25f;
                    const float py = y + (sy + 0.5f) * 0.25f;
                    if (edge(ax, ay, bx, by, px, py) * sign >= 0.0f &&
                        edge(bx, by, cx, cy, px, py) * sign >= 0.0f &&
                        edge(cx, cy, ax, ay, px, py) * sign >= 0.0f) {
                        ++hits;
                    }
                }
            }
            if (hits > 0) c.blend(x, y, col, static_cast<float>(hits) / 16.0f);
        }
    }
}

inline void draw_text_centered(AtlasCanvas &c, const std::wstring &text,
                               float cx, float cy, float max_w, float max_h,
                               Color col = kText) noexcept {
    if (text.empty() || max_w < 4.0f || max_h < 4.0f) return;
#ifdef _WIN32
    constexpr int kSs = 2;
    const int box_w = std::max(24, static_cast<int>(std::ceil(max_w * kSs)) + 24);
    const int box_h = std::max(24, static_cast<int>(std::ceil(max_h * kSs)) + 24);

    HDC hdc = CreateCompatibleDC(nullptr);
    if (!hdc) return;

    BITMAPINFO bmi{};
    bmi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
    bmi.bmiHeader.biWidth = box_w;
    bmi.bmiHeader.biHeight = -box_h;
    bmi.bmiHeader.biPlanes = 1;
    bmi.bmiHeader.biBitCount = 32;
    bmi.bmiHeader.biCompression = BI_RGB;

    void *bits = nullptr;
    HBITMAP bmp = CreateDIBSection(hdc, &bmi, DIB_RGB_COLORS, &bits, nullptr, 0);
    if (!bmp || !bits) {
        if (bmp) DeleteObject(bmp);
        DeleteDC(hdc);
        return;
    }
    HGDIOBJ old_bmp = SelectObject(hdc, bmp);
    std::memset(bits, 0, static_cast<std::size_t>(box_w) * static_cast<std::size_t>(box_h) * 4u);

    const auto make_font = [](int px_h) noexcept -> HFONT {
        HFONT f = CreateFontW(-px_h, 0, 0, 0, FW_EXTRABOLD, FALSE, FALSE, FALSE,
                              DEFAULT_CHARSET, OUT_TT_PRECIS, CLIP_DEFAULT_PRECIS,
                              ANTIALIASED_QUALITY, DEFAULT_PITCH | FF_SWISS, L"Segoe UI");
        if (!f) {
            f = CreateFontW(-px_h, 0, 0, 0, FW_BOLD, FALSE, FALSE, FALSE,
                            DEFAULT_CHARSET, OUT_TT_PRECIS, CLIP_DEFAULT_PRECIS,
                            ANTIALIASED_QUALITY, DEFAULT_PITCH | FF_SWISS, L"Arial");
        }
        return f;
    };

    int font_px = std::max(12, static_cast<int>(std::lround(max_h * kSs * 0.96f)));
    HFONT font = make_font(font_px);
    HGDIOBJ old_font = font ? SelectObject(hdc, font) : nullptr;

    SIZE sz{};
    GetTextExtentPoint32W(hdc, text.c_str(), static_cast<int>(text.size()), &sz);
    const int limit_w = std::max(8, static_cast<int>(std::floor(max_w * kSs)));
    const int limit_h = std::max(8, static_cast<int>(std::floor(max_h * kSs)));
    if (sz.cx > limit_w || sz.cy > limit_h) {
        float scale = 1.0f;
        if (sz.cx > limit_w) scale = std::min(scale, static_cast<float>(limit_w) / static_cast<float>(sz.cx));
        if (sz.cy > limit_h) scale = std::min(scale, static_cast<float>(limit_h) / static_cast<float>(sz.cy));
        const int next_px = std::max(9, static_cast<int>(std::floor(font_px * scale)));
        if (next_px != font_px) {
            if (old_font) SelectObject(hdc, old_font);
            if (font) DeleteObject(font);
            font_px = next_px;
            font = make_font(font_px);
            old_font = font ? SelectObject(hdc, font) : nullptr;
        }
    }

    SetBkMode(hdc, TRANSPARENT);
    SetTextColor(hdc, RGB(255, 255, 255));
    RECT rc{0, 0, box_w, box_h};
    DrawTextW(hdc, text.c_str(), static_cast<int>(text.size()), &rc,
              DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX);
    GdiFlush();

    const auto *buf = static_cast<const std::uint8_t *>(bits);
    int min_x = box_w, min_y = box_h, max_x = -1, max_y = -1;
    for (int y = 0; y < box_h; ++y) {
        const std::uint8_t *row = buf + static_cast<std::size_t>(y) * static_cast<std::size_t>(box_w) * 4u;
        for (int x = 0; x < box_w; ++x) {
            if (row[x * 4u + 1u] > 6u) {
                min_x = std::min(min_x, x);
                max_x = std::max(max_x, x);
                min_y = std::min(min_y, y);
                max_y = std::max(max_y, y);
            }
        }
    }

    if (max_x >= min_x && max_y >= min_y) {
        const float ink_w = static_cast<float>(max_x - min_x + 1);
        const float ink_h = static_cast<float>(max_y - min_y + 1);
        float dst_w = ink_w / static_cast<float>(kSs);
        float dst_h = ink_h / static_cast<float>(kSs);
        if (dst_w > max_w) { const float s = max_w / dst_w; dst_w *= s; dst_h *= s; }
        if (dst_h > max_h) { const float s = max_h / dst_h; dst_w *= s; dst_h *= s; }
        const float x0 = cx - dst_w * 0.5f;
        const float y0 = cy - dst_h * 0.5f;
        const int ix0 = std::max(0, static_cast<int>(std::floor(x0)) - 1);
        const int iy0 = std::max(0, static_cast<int>(std::floor(y0)) - 1);
        const int ix1 = std::min(static_cast<int>(c.w), static_cast<int>(std::ceil(x0 + dst_w)) + 1);
        const int iy1 = std::min(static_cast<int>(c.h), static_cast<int>(std::ceil(y0 + dst_h)) + 1);

        const auto sample = [&](float sx, float sy) noexcept -> float {
            const int x = static_cast<int>(std::floor(sx));
            const int y = static_cast<int>(std::floor(sy));
            if (x < 0 || y < 0 || x >= box_w || y >= box_h) return 0.0f;
            return buf[(static_cast<std::size_t>(y) * static_cast<std::size_t>(box_w) +
                        static_cast<std::size_t>(x)) * 4u + 1u] * (1.0f / 255.0f);
        };

        for (int y = iy0; y < iy1; ++y) {
            for (int x = ix0; x < ix1; ++x) {
                float acc = 0.0f;
                for (int sy = 0; sy < 2; ++sy) {
                    for (int sx = 0; sx < 2; ++sx) {
                        const float u = ((x + (sx + 0.5f) * 0.5f) - x0) / std::max(dst_w, 1e-4f);
                        const float v = ((y + (sy + 0.5f) * 0.5f) - y0) / std::max(dst_h, 1e-4f);
                        if (u >= 0.0f && u <= 1.0f && v >= 0.0f && v <= 1.0f) {
                            acc += sample(min_x + u * ink_w, min_y + v * ink_h);
                        }
                    }
                }
                const float a = std::min(1.0f, acc * 0.25f * 1.15f);
                if (a > 0.005f) c.blend(x, y, col, a);
            }
        }
    }

    if (old_font) SelectObject(hdc, old_font);
    if (font) DeleteObject(font);
    SelectObject(hdc, old_bmp);
    DeleteObject(bmp);
    DeleteDC(hdc);
#else
    (void)c; (void)text; (void)cx; (void)cy; (void)max_w; (void)max_h; (void)col;
#endif
}

inline void draw_xbox_face(AtlasCanvas &c, float x0, float y0, float x1, float y1,
                           const std::wstring &label, Color ring_col, Color dark_col) noexcept {
    const float cx = (x0 + x1) * 0.5f;
    const float cy = (y0 + y1) * 0.5f;
    const float r = std::min(x1 - x0, y1 - y0) * 0.5f - 3.5f;
    draw_cap(c, cx - r, cy - r, cx + r, cy + r,
             [&](float x, float y) noexcept { return std::hypot(x - cx, y - cy) - r; },
             3.2f, ring_col, mix_col(ring_col, kCapTop, 0.72f), dark_col);
    draw_text_centered(c, label, cx, cy, r * 1.32f, r * 1.25f, kText);
}

inline void draw_pill(AtlasCanvas &c, float x0, float y0, float x1, float y1,
                      const std::wstring &label, Color rim_col = kRim, float radius_frac = 0.45f) noexcept {
    const float cx = (x0 + x1) * 0.5f;
    const float cy = (y0 + y1) * 0.5f;
    const float inset = std::min(3.5f, std::min(x1 - x0, y1 - y0) * 0.08f);
    const float hw = (x1 - x0) * 0.5f - inset;
    const float hh = (y1 - y0) * 0.5f - inset;
    const float rad = std::min(hw, hh) * radius_frac;
    draw_cap(c, cx - hw, cy - hh, cx + hw, cy + hh,
             [&](float x, float y) noexcept { return rrect_sdf(x, y, cx, cy, hw, hh, rad); },
             2.8f, rim_col);
    draw_text_centered(c, label, cx, cy, hw * 1.62f, hh * 1.38f, kText);
}

inline void draw_mouse_rect(AtlasCanvas &c, float x0, float y0, float x1, float y1, int btn) noexcept {
    // btn: 1 = LMB, 2 = RMB, 4 = MMB
    const float cx = (x0 + x1) * 0.5f;
    const float cy = (y0 + y1) * 0.5f;
    const float h = (y1 - y0) - 4.0f;
    const float w = std::min((x1 - x0) - 4.0f, h * 0.72f);
    const float hw = w * 0.5f;
    const float hh = h * 0.5f;
    const float top = cy - hh;
    const float split = top + h * 0.43f;
    draw_cap(c, cx - hw, cy - hh, cx + hw, cy + hh,
             [&](float x, float y) noexcept { return rrect_sdf(x, y, cx, cy, hw, hh, hw * 0.85f); },
             2.4f, kRim);
    for (int y = static_cast<int>(top); y <= static_cast<int>(cy + hh); ++y) {
        for (int x = static_cast<int>(cx - hw); x <= static_cast<int>(cx + hw); ++x) {
            const float px = x + 0.5f, py = y + 0.5f;
            const float inside = cov(rrect_sdf(px, py, cx, cy, hw - 2.4f, hh - 2.4f, hw * 0.85f - 2.4f));
            if (inside <= 0.0f || py > split + 1.4f) continue;
            if ((btn == 1 && px < cx - 1.0f) || (btn == 2 && px > cx + 1.0f)) {
                c.blend(x, y, kAmber, inside);
            }
            const float seam = std::max(1.0f - std::fabs(px - cx) / 1.4f, 1.0f - std::fabs(py - split) / 1.4f);
            c.blend(x, y, kRim, inside * std::clamp(seam, 0.0f, 1.0f));
        }
    }
    const float ww = std::max(2.0f, hw * 0.22f);
    const float wh = std::max(3.0f, hh * 0.24f);
    const float wy = top + h * 0.25f;
    const Color wcol = (btn == 4) ? kAmber : kRim;
    for (int y = static_cast<int>(wy - wh) - 1; y <= static_cast<int>(wy + wh) + 1; ++y) {
        for (int x = static_cast<int>(cx - ww) - 1; x <= static_cast<int>(cx + ww) + 1; ++x) {
            c.blend(x, y, wcol, cov(rrect_sdf(x + 0.5f, y + 0.5f, cx, wy, ww, wh, ww)));
        }
    }
}

inline void draw_keycap_rect(AtlasCanvas &c, float x0, float y0, float x1, float y1,
                             int vk, bool accent = false) noexcept {
    if (vk <= 0) { draw_pill(c, x0, y0, x1, y1, L"-", accent ? kAmber : kRim, 0.32f); return; }
    if (vk == 0x01) { draw_mouse_rect(c, x0, y0, x1, y1, 1); return; }
    if (vk == 0x02) { draw_mouse_rect(c, x0, y0, x1, y1, 2); return; }
    if (vk == 0x04) { draw_mouse_rect(c, x0, y0, x1, y1, 4); return; }
    if (vk == 0x05) { draw_pill(c, x0, y0, x1, y1, L"M4", accent ? kAmber : kRim, 0.32f); return; }
    if (vk == 0x06) { draw_pill(c, x0, y0, x1, y1, L"M5", accent ? kAmber : kRim, 0.32f); return; }
    std::string raw = vk_to_ini_name(vk);
    std::wstring lbl;
    if (raw == "Enter") lbl = L"ENT";
    else if (raw == "Backspace") lbl = L"BKS";
    else if (raw == "Escape") lbl = L"ESC";
    else if (raw == "Space") lbl = L"SPC";
    else if (raw == "LShift" || raw == "RShift" || raw == "Shift") lbl = L"SHF";
    else if (raw == "LCtrl" || raw == "RCtrl" || raw == "Ctrl") lbl = L"CTL";
    else if (raw == "LAlt" || raw == "RAlt" || raw == "Alt") lbl = L"ALT";
    else if (raw == "Insert") lbl = L"INS";
    else if (raw == "Delete") lbl = L"DEL";
    else if (raw == "PageUp") lbl = L"PGU";
    else if (raw == "PageDown") lbl = L"PGD";
    else if (raw == "Up") lbl = L"\u2191";
    else if (raw == "Down") lbl = L"\u2193";
    else if (raw == "Left") lbl = L"\u2190";
    else if (raw == "Right") lbl = L"\u2192";
    else {
        for (char ch : raw) lbl.push_back(static_cast<wchar_t>(std::toupper(static_cast<unsigned char>(ch))));
        if (lbl.size() > 4u) lbl.resize(4u);
    }
    draw_pill(c, x0, y0, x1, y1, lbl, accent ? kAmber : kRim, 0.32f);
}

inline void draw_dpad_arrow(AtlasCanvas &c, float x0, float y0, float x1, float y1, int dir) noexcept {
    // dir: 0=up, 1=down, 2=left, 3=right
    const float cx = (x0 + x1) * 0.5f;
    const float cy = (y0 + y1) * 0.5f;
    const float hw = (x1 - x0) * 0.5f - 1.5f;
    const float hh = (y1 - y0) * 0.5f - 1.5f;
    draw_cap(c, cx - hw, cy - hh, cx + hw, cy + hh,
             [&](float x, float y) noexcept { return rrect_sdf(x, y, cx, cy, hw, hh, 6.0f); },
             2.4f, kAmber);
    const float ax = hw * 0.56f;
    const float ay = hh * 0.56f;
    if (dir == 0) draw_filled_triangle(c, cx, cy - ay, cx - ax, cy + ay * 0.7f, cx + ax, cy + ay * 0.7f, kText);
    else if (dir == 1) draw_filled_triangle(c, cx, cy + ay, cx - ax, cy - ay * 0.7f, cx + ax, cy - ay * 0.7f, kText);
    else if (dir == 2) draw_filled_triangle(c, cx - ax, cy, cx + ax * 0.7f, cy - ay, cx + ax * 0.7f, cy + ay, kText);
    else draw_filled_triangle(c, cx + ax, cy, cx - ax * 0.7f, cy - ay, cx - ax * 0.7f, cy + ay, kText);
}

inline void draw_xbox_button_slot(AtlasCanvas &c, float x0, float y0, float x1, float y1,
                                  PadButton btn, bool force_pill = false) noexcept {
    switch (btn) {
    case PadButton::A: draw_xbox_face(c, x0, y0, x1, y1, L"A", kXboxA, kXboxADark); break;
    case PadButton::B: draw_xbox_face(c, x0, y0, x1, y1, L"B", kXboxB, kXboxBDark); break;
    case PadButton::X: draw_xbox_face(c, x0, y0, x1, y1, L"X", kXboxX, kXboxXDark); break;
    case PadButton::Y: draw_xbox_face(c, x0, y0, x1, y1, L"Y", kXboxY, kXboxYDark); break;
    case PadButton::LB: draw_pill(c, x0, y0, x1, y1, L"LB", kRim, force_pill ? 0.55f : 0.38f); break;
    case PadButton::RB: draw_pill(c, x0, y0, x1, y1, L"RB", kRim, force_pill ? 0.55f : 0.38f); break;
    case PadButton::LT: draw_pill(c, x0, y0, x1, y1, L"LT", kAmber, force_pill ? 0.45f : 0.32f); break;
    case PadButton::RT: draw_pill(c, x0, y0, x1, y1, L"RT", kAmber, force_pill ? 0.45f : 0.32f); break;
    case PadButton::LS: draw_xbox_face(c, x0, y0, x1, y1, L"LS", kRim, kCapBottom); break;
    case PadButton::RS: draw_xbox_face(c, x0, y0, x1, y1, L"RS", kRim, kCapBottom); break;
    case PadButton::Back: draw_pill(c, x0, y0, x1, y1, L"BACK", kRim, 0.55f); break;
    case PadButton::Start: draw_pill(c, x0, y0, x1, y1, L"START", kRim, 0.55f); break;
    case PadButton::DpadUp: draw_dpad_arrow(c, x0, y0, x1, y1, 0); break;
    case PadButton::DpadDown: draw_dpad_arrow(c, x0, y0, x1, y1, 1); break;
    case PadButton::DpadLeft: draw_dpad_arrow(c, x0, y0, x1, y1, 2); break;
    case PadButton::DpadRight: draw_dpad_arrow(c, x0, y0, x1, y1, 3); break;
    default: draw_pill(c, x0, y0, x1, y1, L"-", kRim, 0.4f); break;
    }
}

} // namespace prompt_detail

// Builds a 1024x512 RGBA8 replacement of Driver '76's 256x128 UI icon atlas
// for either Xbox (and all non-Sony controllers) or Keyboard & Mouse.
// `overlay_ctx`: 0 = menus, 1 = on foot, 2 = in vehicle, 3 = savedata menu.
inline std::vector<std::byte> build_prompt_atlas_rgba8(
    const std::vector<std::byte> &orig_256x128,
    PromptDevice style,
    int overlay_ctx,
    const KeyBindings &kb,
    const GamepadBindings &gp,
    bool modern_triggers) {
    using namespace prompt_detail;
    constexpr std::uint32_t W = kPromptAtlasHiWidth;
    constexpr std::uint32_t H = kPromptAtlasHiHeight;
    constexpr std::uint32_t S = kPromptAtlasScale;

    AtlasCanvas canvas(W, H);
    // Bilinearly upscale the original 256x128 atlas so non-prompt elements
    // (slider bar, selection box, PSP diagram) remain sharp and intact.
    if (orig_256x128.size() >= static_cast<std::size_t>(kPromptAtlasOrigWidth) * kPromptAtlasOrigHeight * 4u) {
        const auto *src = reinterpret_cast<const std::uint8_t *>(orig_256x128.data());
        auto sample_src = [&](int sx, int sy, int ch) noexcept -> float {
            sx = std::clamp(sx, 0, static_cast<int>(kPromptAtlasOrigWidth) - 1);
            sy = std::clamp(sy, 0, static_cast<int>(kPromptAtlasOrigHeight) - 1);
            return static_cast<float>(src[(static_cast<std::size_t>(sy) * kPromptAtlasOrigWidth +
                                           static_cast<std::size_t>(sx)) * 4u + static_cast<std::size_t>(ch)]) *
                   (1.0f / 255.0f);
        };
        for (std::uint32_t y = 0u; y < H; ++y) {
            const float gy = (static_cast<float>(y) + 0.5f) / static_cast<float>(S) - 0.5f;
            const int y0 = static_cast<int>(std::floor(gy));
            const float fy = gy - static_cast<float>(y0);
            for (std::uint32_t x = 0u; x < W; ++x) {
                const float gx = (static_cast<float>(x) + 0.5f) / static_cast<float>(S) - 0.5f;
                const int x0 = static_cast<int>(std::floor(gx));
                const float fx = gx - static_cast<float>(x0);
                float rgba[4]{};
                for (int ch = 0; ch < 4; ++ch) {
                    const float a = sample_src(x0, y0, ch);
                    const float b = sample_src(x0 + 1, y0, ch);
                    const float c = sample_src(x0, y0 + 1, ch);
                    const float d = sample_src(x0 + 1, y0 + 1, ch);
                    rgba[ch] = (a * (1.0f - fx) + b * fx) * (1.0f - fy) +
                               (c * (1.0f - fx) + d * fx) * fy;
                }
                float *dst = &canvas.px[(static_cast<std::size_t>(y) * W + x) * 4u];
                dst[0] = rgba[0]; dst[1] = rgba[1]; dst[2] = rgba[2]; dst[3] = rgba[3];
            }
        }
    }

    // Clear the 13 exact PSP button icon slots (in 4x pixel coordinates).
    struct SlotRect { int x0, y0, x1, y1; };
    constexpr SlotRect kCross    = {  1 * 4,   1 * 4,  16 * 4,  16 * 4};
    constexpr SlotRect kTriangle = { 19 * 4,   1 * 4,  34 * 4,  16 * 4};
    constexpr SlotRect kSquare   = {  1 * 4,  18 * 4,  16 * 4,  34 * 4};
    constexpr SlotRect kCircle   = { 19 * 4,  18 * 4,  34 * 4,  34 * 4};
    constexpr SlotRect kSelect   = { 36 * 4,   1 * 4,  62 * 4,  12 * 4};
    constexpr SlotRect kStart    = { 36 * 4,  15 * 4,  62 * 4,  26 * 4};
    constexpr SlotRect kL        = {  0 * 4,  35 * 4,  28 * 4,  46 * 4};
    constexpr SlotRect kR        = { 29 * 4,  35 * 4,  57 * 4,  46 * 4};
    constexpr SlotRect kDpadUp   = {  1 * 4,  83 * 4,  11 * 4,  94 * 4};
    constexpr SlotRect kDpadDown = { 12 * 4,  84 * 4,  22 * 4,  95 * 4};
    constexpr SlotRect kDpadLeft = { 25 * 4,  84 * 4,  36 * 4,  94 * 4};
    constexpr SlotRect kDpadRgt  = { 39 * 4,  84 * 4,  50 * 4,  94 * 4};
    constexpr SlotRect kAnalog   = { 45 * 4,  95 * 4,  63 * 4, 113 * 4};

    for (const SlotRect &r : {kCross, kTriangle, kSquare, kCircle, kSelect, kStart,
                              kL, kR, kDpadUp, kDpadDown, kDpadLeft, kDpadRgt, kAnalog}) {
        canvas.clear_rect(r.x0 - 2, r.y0 - 2, r.x1 + 2, r.y1 + 2);
    }

    const bool in_menu = (overlay_ctx == 0 || overlay_ctx == 3);
    const bool in_veh  = (overlay_ctx == 2);

    if (style == PromptDevice::Xbox) {
        const PadButton bCross = (!in_veh && modern_triggers && gp[PadAction::Accelerate] == PadButton::RT)
            ? PadButton::A : gp[PadAction::Accelerate];
        const PadButton bSquare = in_veh
            ? gp[PadAction::Brake]
            : ((modern_triggers && gp[PadAction::Brake] == PadButton::LT)
                ? (in_menu ? PadButton::X : gp[PadAction::Reload])
                : gp[PadAction::Brake]);
        const PadButton bCircle = gp[PadAction::Handbrake];
        const PadButton bTri    = gp[PadAction::EnterExit];
        const PadButton bL      = gp[PadAction::Aim];
        const PadButton bR      = gp[PadAction::Fire];
        const PadButton bSel    = gp[PadAction::Map];
        const PadButton bStart  = gp[PadAction::Pause];

        draw_xbox_button_slot(canvas, static_cast<float>(kCross.x0), static_cast<float>(kCross.y0),
                              static_cast<float>(kCross.x1), static_cast<float>(kCross.y1), bCross);
        draw_xbox_button_slot(canvas, static_cast<float>(kCircle.x0), static_cast<float>(kCircle.y0),
                              static_cast<float>(kCircle.x1), static_cast<float>(kCircle.y1), bCircle);
        draw_xbox_button_slot(canvas, static_cast<float>(kSquare.x0), static_cast<float>(kSquare.y0),
                              static_cast<float>(kSquare.x1), static_cast<float>(kSquare.y1), bSquare);
        draw_xbox_button_slot(canvas, static_cast<float>(kTriangle.x0), static_cast<float>(kTriangle.y0),
                              static_cast<float>(kTriangle.x1), static_cast<float>(kTriangle.y1), bTri);
        draw_xbox_button_slot(canvas, static_cast<float>(kSelect.x0), static_cast<float>(kSelect.y0),
                              static_cast<float>(kSelect.x1), static_cast<float>(kSelect.y1), bSel, true);
        draw_xbox_button_slot(canvas, static_cast<float>(kStart.x0), static_cast<float>(kStart.y0),
                              static_cast<float>(kStart.x1), static_cast<float>(kStart.y1), bStart, true);
        draw_xbox_button_slot(canvas, static_cast<float>(kL.x0), static_cast<float>(kL.y0),
                              static_cast<float>(kL.x1), static_cast<float>(kL.y1), bL, true);
        draw_xbox_button_slot(canvas, static_cast<float>(kR.x0), static_cast<float>(kR.y0),
                              static_cast<float>(kR.x1), static_cast<float>(kR.y1), bR, true);
        draw_dpad_arrow(canvas, static_cast<float>(kDpadUp.x0), static_cast<float>(kDpadUp.y0),
                        static_cast<float>(kDpadUp.x1), static_cast<float>(kDpadUp.y1), 0);
        draw_dpad_arrow(canvas, static_cast<float>(kDpadDown.x0), static_cast<float>(kDpadDown.y0),
                        static_cast<float>(kDpadDown.x1), static_cast<float>(kDpadDown.y1), 1);
        draw_dpad_arrow(canvas, static_cast<float>(kDpadLeft.x0), static_cast<float>(kDpadLeft.y0),
                        static_cast<float>(kDpadLeft.x1), static_cast<float>(kDpadLeft.y1), 2);
        draw_dpad_arrow(canvas, static_cast<float>(kDpadRgt.x0), static_cast<float>(kDpadRgt.y0),
                        static_cast<float>(kDpadRgt.x1), static_cast<float>(kDpadRgt.y1), 3);
        draw_xbox_face(canvas, static_cast<float>(kAnalog.x0), static_cast<float>(kAnalog.y0),
                       static_cast<float>(kAnalog.x1), static_cast<float>(kAnalog.y1),
                       L"LS", kRim, kCapBottom);
    } else {
        // Keyboard & Mouse keycaps / mouse icons (live bindings + Menu/Driving/On-Foot context).
        const int vkCross  = in_veh ? kb[KeyAction::MoveForward] : 0x0D; // W in car, Enter in menu
        const int vkCircle = in_menu ? 0x08 : kb[KeyAction::Handbrake];  // Backspace in menu, Space in game
        const int vkSquare = in_veh ? kb[KeyAction::MoveBack] : kb[KeyAction::Reload];
        const int vkTri    = kb[KeyAction::EnterExit];
        const int vkSel    = kb[KeyAction::Map];
        const int vkStart  = kb[KeyAction::Pause];
        const int vkL      = kb[KeyAction::Aim];
        const int vkR      = kb[KeyAction::Fire];

        draw_keycap_rect(canvas, static_cast<float>(kCross.x0), static_cast<float>(kCross.y0),
                         static_cast<float>(kCross.x1), static_cast<float>(kCross.y1), vkCross, in_menu);
        draw_keycap_rect(canvas, static_cast<float>(kCircle.x0), static_cast<float>(kCircle.y0),
                         static_cast<float>(kCircle.x1), static_cast<float>(kCircle.y1), vkCircle, false);
        draw_keycap_rect(canvas, static_cast<float>(kSquare.x0), static_cast<float>(kSquare.y0),
                         static_cast<float>(kSquare.x1), static_cast<float>(kSquare.y1), vkSquare, false);
        draw_keycap_rect(canvas, static_cast<float>(kTriangle.x0), static_cast<float>(kTriangle.y0),
                         static_cast<float>(kTriangle.x1), static_cast<float>(kTriangle.y1), vkTri, false);
        draw_keycap_rect(canvas, static_cast<float>(kSelect.x0), static_cast<float>(kSelect.y0),
                         static_cast<float>(kSelect.x1), static_cast<float>(kSelect.y1), vkSel, false);
        draw_keycap_rect(canvas, static_cast<float>(kStart.x0), static_cast<float>(kStart.y0),
                         static_cast<float>(kStart.x1), static_cast<float>(kStart.y1), vkStart, false);
        draw_keycap_rect(canvas, static_cast<float>(kL.x0), static_cast<float>(kL.y0),
                         static_cast<float>(kL.x1), static_cast<float>(kL.y1), vkL, false);
        draw_keycap_rect(canvas, static_cast<float>(kR.x0), static_cast<float>(kR.y0),
                         static_cast<float>(kR.x1), static_cast<float>(kR.y1), vkR, false);

        if (in_menu) {
            draw_keycap_rect(canvas, static_cast<float>(kDpadUp.x0), static_cast<float>(kDpadUp.y0),
                             static_cast<float>(kDpadUp.x1), static_cast<float>(kDpadUp.y1), 0x26, false);
            draw_keycap_rect(canvas, static_cast<float>(kDpadDown.x0), static_cast<float>(kDpadDown.y0),
                             static_cast<float>(kDpadDown.x1), static_cast<float>(kDpadDown.y1), 0x28, false);
            draw_keycap_rect(canvas, static_cast<float>(kDpadLeft.x0), static_cast<float>(kDpadLeft.y0),
                             static_cast<float>(kDpadLeft.x1), static_cast<float>(kDpadLeft.y1), 0x25, false);
            draw_keycap_rect(canvas, static_cast<float>(kDpadRgt.x0), static_cast<float>(kDpadRgt.y0),
                             static_cast<float>(kDpadRgt.x1), static_cast<float>(kDpadRgt.y1), 0x27, false);
        } else {
            draw_keycap_rect(canvas, static_cast<float>(kDpadUp.x0), static_cast<float>(kDpadUp.y0),
                             static_cast<float>(kDpadUp.x1), static_cast<float>(kDpadUp.y1), kb[KeyAction::ThrillCam], false);
            draw_keycap_rect(canvas, static_cast<float>(kDpadDown.x0), static_cast<float>(kDpadDown.y0),
                             static_cast<float>(kDpadDown.x1), static_cast<float>(kDpadDown.y1), kb[KeyAction::LookBack], false);
            draw_keycap_rect(canvas, static_cast<float>(kDpadLeft.x0), static_cast<float>(kDpadLeft.y0),
                             static_cast<float>(kDpadLeft.x1), static_cast<float>(kDpadLeft.y1), kb[KeyAction::PrevTarget], false);
            draw_keycap_rect(canvas, static_cast<float>(kDpadRgt.x0), static_cast<float>(kDpadRgt.y0),
                             static_cast<float>(kDpadRgt.x1), static_cast<float>(kDpadRgt.y1), kb[KeyAction::SwapWeapon], false);
        }
        draw_pill(canvas, static_cast<float>(kAnalog.x0), static_cast<float>(kAnalog.y0),
                  static_cast<float>(kAnalog.x1), static_cast<float>(kAnalog.y1),
                  L"WASD", kRim, 0.30f);
    }

    std::vector<std::byte> out(static_cast<std::size_t>(W) * H * 4u);
    for (std::size_t i = 0u; i < out.size(); ++i) {
        const int v = static_cast<int>(std::lround(std::clamp(canvas.px[i], 0.0f, 1.0f) * 255.0f));
        out[i] = static_cast<std::byte>(v);
    }
    return out;
}

} // namespace d76
