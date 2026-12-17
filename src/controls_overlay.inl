// Contextual PC Controls & PSP-Button Translator Overlay for Driver '76 ReLifted.
// Rendered natively in DirectX 12 on top of the active framebuffer (480x272 virtual
// coordinate space, crisp at 1080p/1440p/4K), adapting automatically to:
//   - Menus & Load/Save Profile screens (translating PSP X/O/[]//\ prompts to PC keys)
//   - In-Vehicle driving
//   - On-Foot exploration & combat
// Reads actual user keybindings from [Keyboard] in PSPNative.ini and matches the
// selected game language (DRIVER76_LANGUAGE: es, en, fr, de, it).

#include <cctype>
#include <cstdlib>
#include <cstring>
#include <string>

namespace vcs {
int d76_controls_overlay_context() noexcept;
bool d76_controls_overlay_visible() noexcept;
bool d76_fps_overlay_toggled() noexcept;
[[nodiscard]] inline bool d76_fps_overlay_visible() noexcept {
    const VcsConfiguration &config = vcs_configuration();
    return config.initialized && (config.display.show_fps != d76_fps_overlay_toggled());
}
bool d76_achievement_toast_active() noexcept;
bool d76_achievement_toast_snapshot(std::string &header, std::string &title,
                                    std::string &subtitle, float &alpha) noexcept;
} // namespace vcs

namespace {

constexpr std::uint32_t d76_rgba(std::uint8_t r, std::uint8_t g, std::uint8_t b, std::uint8_t a) noexcept {
    return (static_cast<std::uint32_t>(a) << 24u) |
           (static_cast<std::uint32_t>(b) << 16u) |
           (static_cast<std::uint32_t>(g) << 8u) |
           static_cast<std::uint32_t>(r);
}

// Compact 5x7 uppercase ASCII bitmap font (no external font files required).
std::array<std::uint8_t, 7> d76_font_rows(char raw) noexcept {
    const char c = static_cast<char>(std::toupper(static_cast<unsigned char>(raw)));
    switch (c) {
    case 'A': return {0x0Eu, 0x11u, 0x11u, 0x1Fu, 0x11u, 0x11u, 0x11u};
    case 'B': return {0x1Eu, 0x11u, 0x11u, 0x1Eu, 0x11u, 0x11u, 0x1Eu};
    case 'C': return {0x0Eu, 0x11u, 0x10u, 0x10u, 0x10u, 0x11u, 0x0Eu};
    case 'D': return {0x1Cu, 0x12u, 0x11u, 0x11u, 0x11u, 0x12u, 0x1Cu};
    case 'E': return {0x1Fu, 0x10u, 0x10u, 0x1Eu, 0x10u, 0x10u, 0x1Fu};
    case 'F': return {0x1Fu, 0x10u, 0x10u, 0x1Eu, 0x10u, 0x10u, 0x10u};
    case 'G': return {0x0Eu, 0x11u, 0x10u, 0x17u, 0x11u, 0x11u, 0x0Fu};
    case 'H': return {0x11u, 0x11u, 0x11u, 0x1Fu, 0x11u, 0x11u, 0x11u};
    case 'I': return {0x0Eu, 0x04u, 0x04u, 0x04u, 0x04u, 0x04u, 0x0Eu};
    case 'J': return {0x07u, 0x02u, 0x02u, 0x02u, 0x12u, 0x12u, 0x0Cu};
    case 'K': return {0x11u, 0x12u, 0x14u, 0x18u, 0x14u, 0x12u, 0x11u};
    case 'L': return {0x10u, 0x10u, 0x10u, 0x10u, 0x10u, 0x10u, 0x1Fu};
    case 'M': return {0x11u, 0x1Bu, 0x15u, 0x15u, 0x11u, 0x11u, 0x11u};
    case 'N': return {0x11u, 0x19u, 0x15u, 0x13u, 0x11u, 0x11u, 0x11u};
    case 'O': return {0x0Eu, 0x11u, 0x11u, 0x11u, 0x11u, 0x11u, 0x0Eu};
    case 'P': return {0x1Eu, 0x11u, 0x11u, 0x1Eu, 0x10u, 0x10u, 0x10u};
    case 'Q': return {0x0Eu, 0x11u, 0x11u, 0x11u, 0x15u, 0x12u, 0x0Du};
    case 'R': return {0x1Eu, 0x11u, 0x11u, 0x1Eu, 0x14u, 0x12u, 0x11u};
    case 'S': return {0x0Fu, 0x10u, 0x10u, 0x0Eu, 0x01u, 0x01u, 0x1Eu};
    case 'T': return {0x1Fu, 0x04u, 0x04u, 0x04u, 0x04u, 0x04u, 0x04u};
    case 'U': return {0x11u, 0x11u, 0x11u, 0x11u, 0x11u, 0x11u, 0x0Eu};
    case 'V': return {0x11u, 0x11u, 0x11u, 0x11u, 0x11u, 0x0Au, 0x04u};
    case 'W': return {0x11u, 0x11u, 0x11u, 0x15u, 0x15u, 0x1Bu, 0x11u};
    case 'X': return {0x11u, 0x11u, 0x0Au, 0x04u, 0x0Au, 0x11u, 0x11u};
    case 'Y': return {0x11u, 0x11u, 0x0Au, 0x04u, 0x04u, 0x04u, 0x04u};
    case 'Z': return {0x1Fu, 0x01u, 0x02u, 0x04u, 0x08u, 0x10u, 0x1Fu};
    case '0': return {0x0Eu, 0x11u, 0x13u, 0x15u, 0x19u, 0x11u, 0x0Eu};
    case '1': return {0x04u, 0x0Cu, 0x04u, 0x04u, 0x04u, 0x04u, 0x0Eu};
    case '2': return {0x0Eu, 0x11u, 0x01u, 0x02u, 0x04u, 0x08u, 0x1Fu};
    case '3': return {0x1Eu, 0x01u, 0x01u, 0x0Eu, 0x01u, 0x01u, 0x1Eu};
    case '4': return {0x02u, 0x06u, 0x0Au, 0x12u, 0x1Fu, 0x02u, 0x02u};
    case '5': return {0x1Fu, 0x10u, 0x10u, 0x1Eu, 0x01u, 0x01u, 0x1Eu};
    case '6': return {0x0Eu, 0x10u, 0x10u, 0x1Eu, 0x11u, 0x11u, 0x0Eu};
    case '7': return {0x1Fu, 0x01u, 0x02u, 0x04u, 0x08u, 0x08u, 0x08u};
    case '8': return {0x0Eu, 0x11u, 0x11u, 0x0Eu, 0x11u, 0x11u, 0x0Eu};
    case '9': return {0x0Eu, 0x11u, 0x11u, 0x0Fu, 0x01u, 0x01u, 0x0Eu};
    case ':': return {0x00u, 0x04u, 0x04u, 0x00u, 0x04u, 0x04u, 0x00u};
    case '.': return {0x00u, 0x00u, 0x00u, 0x00u, 0x00u, 0x0Cu, 0x0Cu};
    case ',': return {0x00u, 0x00u, 0x00u, 0x00u, 0x04u, 0x04u, 0x08u};
    case '/': return {0x01u, 0x02u, 0x02u, 0x04u, 0x08u, 0x08u, 0x10u};
    case '\\': return {0x10u, 0x08u, 0x08u, 0x04u, 0x02u, 0x02u, 0x01u};
    case '-': return {0x00u, 0x00u, 0x00u, 0x1Fu, 0x00u, 0x00u, 0x00u};
    case '+': return {0x00u, 0x04u, 0x04u, 0x1Fu, 0x04u, 0x04u, 0x00u};
    case '=': return {0x00u, 0x00u, 0x1Fu, 0x00u, 0x1Fu, 0x00u, 0x00u};
    case '[': return {0x0Eu, 0x08u, 0x08u, 0x08u, 0x08u, 0x08u, 0x0Eu};
    case ']': return {0x0Eu, 0x02u, 0x02u, 0x02u, 0x02u, 0x02u, 0x0Eu};
    case '(': return {0x02u, 0x04u, 0x08u, 0x08u, 0x08u, 0x04u, 0x02u};
    case ')': return {0x08u, 0x04u, 0x02u, 0x02u, 0x02u, 0x04u, 0x08u};
    case '|': return {0x04u, 0x04u, 0x04u, 0x04u, 0x04u, 0x04u, 0x04u};
    case '_': return {0x00u, 0x00u, 0x00u, 0x00u, 0x00u, 0x00u, 0x1Fu};
    case '!': return {0x04u, 0x04u, 0x04u, 0x04u, 0x04u, 0x00u, 0x04u};
    case '?': return {0x0Eu, 0x11u, 0x01u, 0x02u, 0x04u, 0x00u, 0x04u};
    case '>': return {0x10u, 0x08u, 0x04u, 0x02u, 0x04u, 0x08u, 0x10u};
    case '<': return {0x02u, 0x04u, 0x08u, 0x10u, 0x08u, 0x04u, 0x02u};
    case '\'': return {0x04u, 0x04u, 0x08u, 0x00u, 0x00u, 0x00u, 0x00u};
    case '$': return {0x04u, 0x0Fu, 0x14u, 0x0Eu, 0x05u, 0x1Eu, 0x04u};
    case '*': return {0x04u, 0x04u, 0x1Fu, 0x0Eu, 0x0Eu, 0x1Bu, 0x11u};
    // Special PlayStation button glyph codes (1..4) and Trophy/Star badge (5):
    case '\x01': return {0x11u, 0x1Bu, 0x0Eu, 0x04u, 0x0Eu, 0x1Bu, 0x11u}; // Cross (X)
    case '\x02': return {0x0Eu, 0x11u, 0x11u, 0x11u, 0x11u, 0x11u, 0x0Eu}; // Circle (O)
    case '\x03': return {0x1Fu, 0x11u, 0x11u, 0x11u, 0x11u, 0x11u, 0x1Fu}; // Square ([])
    case '\x04': return {0x04u, 0x04u, 0x0Au, 0x0Au, 0x11u, 0x11u, 0x1Fu}; // Triangle (/\)
    case '\x05': return {0x1Fu, 0x1Fu, 0x0Eu, 0x04u, 0x04u, 0x0Eu, 0x1Fu}; // Trophy badge
    default:  return {0u, 0u, 0u, 0u, 0u, 0u, 0u};
    }
}

void d76_ov_quad(std::vector<vcs::GeGpuVertex> &verts, float x0, float y0, float x1, float y1, std::uint32_t col) {
    vcs::GeGpuVertex a{}, b{}, c{}, d{};
    a.x = x0; a.y = y0; a.z = 0.0f; a.rgba = col;
    b.x = x1; b.y = y0; b.z = 0.0f; b.rgba = col;
    c.x = x1; c.y = y1; c.z = 0.0f; c.rgba = col;
    d.x = x0; d.y = y1; d.z = 0.0f; d.rgba = col;
    verts.push_back(a); verts.push_back(b); verts.push_back(c);
    verts.push_back(a); verts.push_back(c); verts.push_back(d);
}

void d76_ov_glyph(std::vector<vcs::GeGpuVertex> &verts, char ch, float x, float y, float scale, std::uint32_t col) {
    const auto rows = d76_font_rows(ch);
    for (std::size_t r = 0u; r < 7u; ++r) {
        const std::uint8_t bits = rows[r];
        if (bits == 0u) continue;
        // Merge horizontal runs into fewer quads for lower vertex count.
        std::size_t c = 0u;
        while (c < 5u) {
            if ((bits & (1u << (4u - c))) == 0u) { ++c; continue; }
            std::size_t end = c + 1u;
            while (end < 5u && (bits & (1u << (4u - end))) != 0u) ++end;
            d76_ov_quad(verts,
                        x + static_cast<float>(c) * scale,
                        y + static_cast<float>(r) * scale,
                        x + static_cast<float>(end) * scale,
                        y + static_cast<float>(r + 1u) * scale,
                        col);
            c = end;
        }
    }
}

struct D76OvSpan {
    std::string text;
    std::uint32_t color;
};

float d76_ov_measure(const std::vector<D76OvSpan> &spans, float scale) noexcept {
    std::size_t chars = 0u;
    for (const auto &s : spans) chars += s.text.size();
    if (chars == 0u) return 0.0f;
    return static_cast<float>(chars * 6u - 1u) * scale;
}

void d76_ov_draw_spans(std::vector<vcs::GeGpuVertex> &verts,
                       const std::vector<D76OvSpan> &spans,
                       float x, float y, float scale) {
    const std::uint32_t shadow = d76_rgba(0, 0, 0, 210);
    float pen = x;
    for (const auto &s : spans) {
        for (char ch : s.text) {
            if (ch != ' ') {
                d76_ov_glyph(verts, ch, pen + 0.65f * scale, y + 0.65f * scale, scale, shadow);
                d76_ov_glyph(verts, ch, pen, y, scale, s.color);
            }
            pen += 6.0f * scale;
        }
    }
}

void d76_ov_draw_box(std::vector<vcs::GeGpuVertex> &bg_verts,
                     std::vector<vcs::GeGpuVertex> &fg_verts,
                     const std::vector<std::vector<D76OvSpan>> &lines,
                     float x, float y, float scale, bool right_align = false, bool center_x = false) {
    float max_w = 0.0f;
    for (const auto &line : lines) {
        max_w = std::max(max_w, d76_ov_measure(line, scale));
    }
    const float pad_x = 2.6f;
    const float pad_y = 2.0f;
    const float line_h = 8.4f * scale;
    const float box_w = max_w + pad_x * 2.0f;
    const float box_h = static_cast<float>(lines.size()) * line_h + pad_y * 2.0f - 1.5f * scale;

    float bx = x;
    if (right_align) bx = x - box_w;
    else if (center_x) bx = x - box_w * 0.5f;
    bx = std::clamp(bx, 2.0f, 478.0f - box_w);
    const float by = std::clamp(y, 2.0f, 270.0f - box_h);

    // Translucent dark charcoal backdrop + Driver '76 warm amber top accent line.
    d76_ov_quad(bg_verts, bx, by, bx + box_w, by + box_h, d76_rgba(14, 12, 12, 185));
    d76_ov_quad(bg_verts, bx, by, bx + box_w, by + 0.75f, d76_rgba(230, 145, 25, 225));
    d76_ov_quad(bg_verts, bx, by + box_h - 0.55f, bx + box_w, by + box_h, d76_rgba(178, 34, 34, 180));

    float cy = by + pad_y;
    for (const auto &line : lines) {
        d76_ov_draw_spans(fg_verts, line, bx + pad_x, cy, scale);
        cy += line_h;
    }
}

std::string d76_ov_short_key(int vk) {
    std::string raw = d76::vk_to_ini_name(vk);
    if (raw == "Backspace") return "BKSP";
    if (raw == "Escape") return "ESC";
    if (raw == "Space") return "SPC";
    if (raw == "LShift" || raw == "RShift") return "SHFT";
    if (raw == "LCtrl" || raw == "RCtrl") return "CTRL";
    if (raw == "LAlt" || raw == "RAlt") return "ALT";
    if (raw == "PageUp") return "PGUP";
    if (raw == "PageDown") return "PGDN";
    return raw;
}

const d76::KeyBindings &d76_ov_keys() {
    static const d76::KeyBindings kb = []() {
        d76::KeyBindings b = d76::default_key_bindings();
        const auto &cfg = vcs::vcs_configuration();
        if (cfg.initialized && !cfg.source_path.empty()) {
            d76::load_keyboard_section(cfg.source_path, b);
        }
        return b;
    }();
    return kb;
}

int d76_ov_lang() noexcept {
    // 0 = en, 1 = es, 2 = fr, 3 = de, 4 = it
    static const int lang = []() {
        const char *l = std::getenv("DRIVER76_LANGUAGE");
        if (!l) return 0;
        if (std::strcmp(l, "es") == 0) return 1;
        if (std::strcmp(l, "fr") == 0) return 2;
        if (std::strcmp(l, "de") == 0) return 3;
        if (std::strcmp(l, "it") == 0) return 4;
        return 0;
    }();
    return lang;
}

void d76_render_controls_overlay(const vcs::GeGpuDrawDescriptor &base_draw) noexcept {
    if (!vcs::d76_controls_overlay_visible()) return;

    const int ctx = vcs::d76_controls_overlay_context();
    const int lang = d76_ov_lang();
    const auto &kb = d76_ov_keys();

    const std::string kFwd  = d76_ov_short_key(kb[d76::KeyAction::MoveForward]);
    const std::string kBack = d76_ov_short_key(kb[d76::KeyAction::MoveBack]);
    const std::string kLeft = d76_ov_short_key(kb[d76::KeyAction::MoveLeft]);
    const std::string kRgt  = d76_ov_short_key(kb[d76::KeyAction::MoveRight]);
    const std::string kHb   = d76_ov_short_key(kb[d76::KeyAction::Handbrake]);
    const std::string kHorn = d76_ov_short_key(kb[d76::KeyAction::Horn]);
    const std::string kCar  = d76_ov_short_key(kb[d76::KeyAction::EnterExit]);
    const std::string kLook = d76_ov_short_key(kb[d76::KeyAction::LookBack]);
    const std::string kFire = d76_ov_short_key(kb[d76::KeyAction::Fire]);
    const std::string kAim  = d76_ov_short_key(kb[d76::KeyAction::Aim]);
    const std::string kRel  = d76_ov_short_key(kb[d76::KeyAction::Reload]);
    const std::string kThr  = d76_ov_short_key(kb[d76::KeyAction::ThrillCam]);
    const std::string kPrev = d76_ov_short_key(kb[d76::KeyAction::PrevTarget]);
    const std::string kNext = d76_ov_short_key(kb[d76::KeyAction::SwapWeapon]);
    const std::string kMap  = d76_ov_short_key(kb[d76::KeyAction::Map]);
    const std::string kPau  = d76_ov_short_key(kb[d76::KeyAction::Pause]);

    constexpr std::uint32_t cCross = d76_rgba(100, 185, 255, 255); // PlayStation Blue
    constexpr std::uint32_t cCirc  = d76_rgba(255, 105, 105, 255); // PlayStation Coral Red
    constexpr std::uint32_t cSq    = d76_rgba(255, 130, 205, 255); // PlayStation Pink
    constexpr std::uint32_t cTri   = d76_rgba(90,  230, 145, 255); // PlayStation Green
    constexpr std::uint32_t cKey   = d76_rgba(255, 212, 110, 255); // Warm Amber Key Highlight
    constexpr std::uint32_t cTxt   = d76_rgba(242, 240, 235, 255); // Crisp Warm White
    constexpr std::uint32_t cDim   = d76_rgba(180, 178, 172, 255); // Subtle Label

    static thread_local std::vector<vcs::GeGpuVertex> bg_verts;
    static thread_local std::vector<vcs::GeGpuVertex> fg_verts;
    bg_verts.clear();
    fg_verts.clear();
    bg_verts.reserve(128u);
    fg_verts.reserve(4096u);

    const float sc = 0.54f;

    if (ctx == 0 || ctx == 3) {
        // ---- MENUS & LOAD/SAVE PROFILE SCREEN ----
        // Top-right corner: direct PSP icon -> PC key translator.
        std::vector<std::vector<D76OvSpan>> legend{
            {
                {"\x01", cCross}, {"=ENTER ", cKey},
                {"\x02", cCirc},  {"=BKSP ", cKey},
                {"\x03", cSq},    {"=" + kRel + " ", cKey},
                {"\x04", cTri},   {"=" + kCar, cKey},
            }
        };
        d76_ov_draw_box(bg_verts, fg_verts, legend, 476.0f, 4.0f, sc, true, false);

        // Top-left corner: Confirm / Back / Profile Load-Create actions.
        const char *l_ok  = (lang == 1) ? " ACEPTAR/CARGAR" : (lang == 2) ? " VALIDER/CHARGER" : (lang == 3) ? " OK/LADEN" : (lang == 4) ? " CONFERMA/CARICA" : " CONFIRM/LOAD";
        const char *l_bk  = (lang == 1) ? " ATRAS/CANCELAR" : (lang == 2) ? " RETOUR/ANNULER"  : (lang == 3) ? " ZURUCK"   : (lang == 4) ? " INDIETRO"        : " BACK/CANCEL";
        const char *l_pr  = (lang == 1) ? " PERFIL/GUARDAR" : (lang == 2) ? " PROFIL/SAUV."    : (lang == 3) ? " PROFIL"   : (lang == 4) ? " PROFILO/SALVA"   : " PROFILE/SAVE";
        const char *l_nav = (lang == 1) ? "FLECHAS"         : (lang == 2) ? "FLECHES"          : (lang == 3) ? "PFEILE"    : (lang == 4) ? "FRECCE"           : "ARROWS";
        const char *l_mv  = (lang == 1) ? " MOVER "         : (lang == 2) ? " BOUGER "         : (lang == 3) ? " WAHLEN "  : (lang == 4) ? " MUOVI "          : " MOVE ";
        const char *l_opt = (lang == 1) ? " OPCIONES"       : (lang == 2) ? " OPTIONS"         : (lang == 3) ? " OPTIONEN" : (lang == 4) ? " OPZIONI"         : " OPTIONS";
        const char *l_sk  = (lang == 1) ? " SALTAR  "       : (lang == 2) ? " PASSER  "        : (lang == 3) ? " WEITER  " : (lang == 4) ? " SALTA  "         : " SKIP  ";
        const char *l_hd  = (lang == 1) ? " OCULTAR"        : (lang == 2) ? " MASQUER"         : (lang == 3) ? " AUSBL."   : (lang == 4) ? " NASCONDI"        : " HIDE";

        std::vector<std::vector<D76OvSpan>> tl{
            {{"\x01", cCross}, {" ENTER", cKey}, {l_ok, cTxt}},
            {{"\x02", cCirc},  {" BKSP",  cKey}, {l_bk, cTxt}},
            {{"\x03", cSq},    {" " + kRel, cKey}, {l_pr, cTxt}},
        };
        const float tl_y = vcs::d76_fps_overlay_visible() ? 15.0f : 4.0f;
        d76_ov_draw_box(bg_verts, fg_verts, tl, 4.0f, tl_y, sc, false, false);

        std::vector<std::vector<D76OvSpan>> br{
            {{l_nav, cKey}, {l_mv, cTxt}, {"\x04", cTri}, {" " + kCar, cKey}, {l_opt, cTxt}},
            {{kPau, cKey}, {l_sk, cTxt}, {"F1/F2", cDim}, {l_hd, cDim}},
        };
        d76_ov_draw_box(bg_verts, fg_verts, br, 476.0f, 255.0f, sc, true, false);
    } else if (ctx == 2) {
        // ---- IN VEHICLE ----
        std::vector<std::vector<D76OvSpan>> legend{
            {
                {"\x01", cCross}, {"=" + kFwd + " ", cKey},
                {"\x03", cSq},    {"=" + kBack + " ", cKey},
                {"\x02", cCirc},  {"=" + kHb + " ", cKey},
                {"\x04", cTri},   {"=" + kCar, cKey},
            }
        };
        d76_ov_draw_box(bg_verts, fg_verts, legend, 476.0f, 4.0f, sc, true, false);

        const char *l_gas = (lang == 1) ? " GAS/FRENO " : (lang == 2) ? " GAZ/FREIN " : (lang == 3) ? " GAS/BREMSE " : (lang == 4) ? " GAS/FRENO " : " GAS/BRAKE ";
        const char *l_str = (lang == 1) ? " GIRAR "     : (lang == 2) ? " VIRER "     : (lang == 3) ? " LENKEN "     : (lang == 4) ? " STERZA "    : " STEER ";
        const char *l_hb  = (lang == 1) ? " F.MANO "    : (lang == 2) ? " FREIN M. "  : (lang == 3) ? " HANDBR. "    : (lang == 4) ? " F.MANO "    : " HANDBR. ";
        const char *l_hrn = (lang == 1) ? " CLAXON"     : (lang == 2) ? " KLAXON"     : (lang == 3) ? " HUPE"        : (lang == 4) ? " CLACSON"    : " HORN";
        const char *l_cam = (lang == 1) ? "RATON"       : (lang == 2) ? "SOURIS"      : (lang == 3) ? "MAUS"         : (lang == 4) ? "MOUSE"       : "MOUSE";
        const char *l_cm2 = (lang == 1) ? " CAM "       : (lang == 2) ? " CAM "       : (lang == 3) ? " KAM "        : (lang == 4) ? " CAM "       : " CAM ";
        const char *l_ex  = (lang == 1) ? " SALIR "     : (lang == 2) ? " SORTIR "    : (lang == 3) ? " AUSST. "     : (lang == 4) ? " ESCI "      : " EXIT ";
        const char *l_bk  = (lang == 1) ? " ATRAS "     : (lang == 2) ? " ARR. "      : (lang == 3) ? " RUCK "       : (lang == 4) ? " DIETRO "    : " BACK ";
        const char *l_map = (lang == 1) ? " MAPA "      : (lang == 2) ? " CARTE "     : (lang == 3) ? " KARTE "      : (lang == 4) ? " MAPPA "     : " MAP ";

        std::vector<std::vector<D76OvSpan>> bc{
            {
                {kFwd + "/" + kBack, cKey}, {l_gas, cTxt},
                {kLeft + "/" + kRgt, cKey}, {l_str, cTxt},
                {kHb, cKey},                {l_hb, cTxt},
                {kHorn, cKey},              {l_hrn, cTxt},
            },
            {
                {l_cam, cKey}, {l_cm2, cTxt},
                {kCar, cKey},  {l_ex, cTxt},
                {kLook, cKey}, {l_bk, cTxt},
                {kThr, cKey},  {" THRILL ", cTxt},
                {kMap, cKey},  {l_map, cTxt},
                {"F1/F2", cDim},
            },
        };
        d76_ov_draw_box(bg_verts, fg_verts, bc, 260.0f, 256.0f, 0.50f, false, true);
    } else {
        // ---- ON FOOT ----
        std::vector<std::vector<D76OvSpan>> legend{
            {
                {"L", cDim},      {"=" + kAim + " ", cKey},
                {"R", cDim},      {"=" + kFire + " ", cKey},
                {"\x03", cSq},    {"=" + kRel + " ", cKey},
                {"\x04", cTri},   {"=" + kCar, cKey},
            }
        };
        d76_ov_draw_box(bg_verts, fg_verts, legend, 476.0f, 4.0f, sc, true, false);

        const char *l_mv  = (lang == 1) ? " MOVER "    : (lang == 2) ? " BOUGER "   : (lang == 3) ? " BEWEGEN " : (lang == 4) ? " MUOVI "   : " MOVE ";
        const char *l_cam = (lang == 1) ? "RATON"      : (lang == 2) ? "SOURIS"     : (lang == 3) ? "MAUS"      : (lang == 4) ? "MOUSE"     : "MOUSE";
        const char *l_cm2 = (lang == 1) ? " CAM "      : (lang == 2) ? " CAM "      : (lang == 3) ? " KAM "     : (lang == 4) ? " CAM "     : " CAM ";
        const char *l_fr  = (lang == 1) ? " DISPARO "  : (lang == 2) ? " TIRER "    : (lang == 3) ? " FEUER "   : (lang == 4) ? " SPARA "   : " FIRE ";
        const char *l_am  = (lang == 1) ? " APUNTAR"   : (lang == 2) ? " VISER"     : (lang == 3) ? " ZIELEN"   : (lang == 4) ? " MIRA"     : " AIM";
        const char *l_car = (lang == 1) ? " COCHE "    : (lang == 2) ? " VOITURE "  : (lang == 3) ? " AUTO "    : (lang == 4) ? " AUTO "    : " VEHICLE ";
        const char *l_rel = (lang == 1) ? " RECARGA "  : (lang == 2) ? " RECH. "    : (lang == 3) ? " NACHL. "  : (lang == 4) ? " RICAR. "  : " RELOAD ";
        const char *l_wpn = (lang == 1) ? " ARMA "     : (lang == 2) ? " ARME "     : (lang == 3) ? " WAFFE "   : (lang == 4) ? " ARMA "    : " WEAPON ";
        const char *l_map = (lang == 1) ? " MAPA "     : (lang == 2) ? " CARTE "    : (lang == 3) ? " KARTE "   : (lang == 4) ? " MAPPA "   : " MAP ";

        std::vector<std::vector<D76OvSpan>> bc{
            {
                {kFwd + kLeft + kBack + kRgt, cKey}, {l_mv, cTxt},
                {l_cam, cKey},                       {l_cm2, cTxt},
                {kFire, cKey},                       {l_fr, cTxt},
                {kAim, cKey},                        {l_am, cTxt},
            },
            {
                {kCar, cKey},               {l_car, cTxt},
                {kRel, cKey},               {l_rel, cTxt},
                {kPrev + "/" + kNext, cKey},{l_wpn, cTxt},
                {kMap, cKey},               {l_map, cTxt},
                {"F1/F2", cDim},
            },
        };
        d76_ov_draw_box(bg_verts, fg_verts, bc, 260.0f, 256.0f, 0.50f, false, true);
    }

    vcs::GeGpuDrawDescriptor draw = base_draw;
    draw.primitive = 3u;
    draw.vertex_type = 0u;
    draw.through = true;
    draw.widescreen_hud = false;
    draw.texture_enabled = false;
    draw.texture_address = 0u;
    draw.texture_format = 0u;
    draw.texture_content_signature = 0u;
    draw.texture_use_alpha = false;
    draw.texture_double_color = false;
    draw.color_write_mask = 0u;
    draw.alpha_test_enabled = false;
    draw.depth_test_enabled = false;
    draw.depth_write_enabled = false;
    draw.stencil_test_enabled = false;
    draw.fog_enabled = false;
    draw.clear_mode = false;
    draw.scissor_x0 = 0;
    draw.scissor_y0 = 0;
    draw.scissor_x1 = 479;
    draw.scissor_y1 = 271;

    if (!bg_verts.empty()) {
        draw.blend_enabled = true;
        draw.blend_equation = 0u;
        draw.blend_source_factor = 2u; // SrcAlpha
        draw.blend_dest_factor = 3u;   // InvSrcAlpha
        draw.vertex_count = static_cast<std::uint32_t>(bg_verts.size());
        vcs::ge_gpu_backend_accumulate_color_triangles(draw, bg_verts);
    }
    if (!fg_verts.empty()) {
        draw.blend_enabled = true;
        draw.blend_equation = 0u;
        draw.blend_source_factor = 2u;
        draw.blend_dest_factor = 3u;
        draw.vertex_count = static_cast<std::uint32_t>(fg_verts.size());
        vcs::ge_gpu_backend_accumulate_color_triangles(draw, fg_verts);
    }
}

void d76_render_achievement_toast(const vcs::GeGpuDrawDescriptor &base_draw) noexcept {
    std::string header, title, subtitle;
    float alpha = 0.0f;
    if (!vcs::d76_achievement_toast_snapshot(header, title, subtitle, alpha)) return;
    if (alpha <= 0.01f) return;

    const auto scale_a = [&](std::uint8_t base_a) noexcept -> std::uint8_t {
        return static_cast<std::uint8_t>(std::clamp(static_cast<int>(base_a * alpha + 0.5f), 0, 255));
    };

    const std::uint32_t cGold  = d76_rgba(255, 206, 84,  scale_a(255));
    const std::uint32_t cAmber = d76_rgba(230, 145, 25,  scale_a(240));
    const std::uint32_t cRed   = d76_rgba(178, 34,  34,  scale_a(210));
    const std::uint32_t cWhite = d76_rgba(248, 245, 238, scale_a(255));
    const std::uint32_t cSub   = d76_rgba(205, 198, 185, scale_a(240));
    const std::uint32_t cBg    = d76_rgba(18,  14,  14,  scale_a(220));
    const std::uint32_t cShad  = d76_rgba(0,   0,   0,   scale_a(200));

    if (subtitle.size() > 44u) subtitle.resize(44u);

    static thread_local std::vector<vcs::GeGpuVertex> bg_verts;
    static thread_local std::vector<vcs::GeGpuVertex> fg_verts;
    bg_verts.clear();
    fg_verts.clear();

    const float sc_hdr = 0.50f;
    const float sc_ttl = 0.68f;
    const float sc_sub = 0.44f;

    std::vector<D76OvSpan> hdr_spans{{"\x05 ", cGold}, {header, cAmber}};
    std::vector<D76OvSpan> ttl_spans{{title, cWhite}};
    std::vector<D76OvSpan> sub_spans{{subtitle, cSub}};

    const float w_hdr = d76_ov_measure(hdr_spans, sc_hdr);
    const float w_ttl = d76_ov_measure(ttl_spans, sc_ttl);
    const float w_sub = d76_ov_measure(sub_spans, sc_sub);
    const float content_w = std::max({w_hdr, w_ttl, w_sub, 110.0f});

    const float pad_x = 5.0f;
    const float pad_y = 3.2f;
    const float box_w = std::min(content_w + pad_x * 2.0f, 340.0f);
    const float box_h = pad_y * 2.0f + 7.0f * sc_hdr + 2.2f + 7.0f * sc_ttl + 2.2f + 7.0f * sc_sub;
    const float bx = std::clamp(240.0f - box_w * 0.5f, 4.0f, 476.0f - box_w);
    const float slide_offset = (1.0f - alpha) * 4.0f;
    const float by = 7.0f - slide_offset;

    d76_ov_quad(bg_verts, bx, by, bx + box_w, by + box_h, cBg);
    d76_ov_quad(bg_verts, bx, by, bx + box_w, by + 1.0f, cAmber);
    d76_ov_quad(bg_verts, bx, by + box_h - 0.8f, bx + box_w, by + box_h, cRed);
    d76_ov_quad(bg_verts, bx, by, bx + 1.2f, by + box_h, cGold);

    auto draw_spans_tinted = [&](const std::vector<D76OvSpan> &spans, float x, float y, float scale) {
        float pen = x;
        for (const auto &s : spans) {
            for (char ch : s.text) {
                if (ch != ' ') {
                    d76_ov_glyph(fg_verts, ch, pen + 0.6f * scale, y + 0.6f * scale, scale, cShad);
                    d76_ov_glyph(fg_verts, ch, pen, y, scale, s.color);
                }
                pen += 6.0f * scale;
            }
        }
    };

    float cy = by + pad_y;
    draw_spans_tinted(hdr_spans, bx + pad_x, cy, sc_hdr);
    cy += 7.0f * sc_hdr + 2.2f;
    draw_spans_tinted(ttl_spans, bx + pad_x, cy, sc_ttl);
    cy += 7.0f * sc_ttl + 2.2f;
    draw_spans_tinted(sub_spans, bx + pad_x, cy, sc_sub);

    vcs::GeGpuDrawDescriptor draw = base_draw;
    draw.primitive = 3u;
    draw.vertex_type = 0u;
    draw.through = true;
    draw.widescreen_hud = false;
    draw.texture_enabled = false;
    draw.texture_address = 0u;
    draw.texture_format = 0u;
    draw.texture_content_signature = 0u;
    draw.texture_use_alpha = false;
    draw.texture_double_color = false;
    draw.color_write_mask = 0u;
    draw.alpha_test_enabled = false;
    draw.depth_test_enabled = false;
    draw.depth_write_enabled = false;
    draw.stencil_test_enabled = false;
    draw.fog_enabled = false;
    draw.clear_mode = false;
    draw.scissor_x0 = 0;
    draw.scissor_y0 = 0;
    draw.scissor_x1 = 479;
    draw.scissor_y1 = 271;
    draw.blend_enabled = true;
    draw.blend_equation = 0u;
    draw.blend_source_factor = 2u;
    draw.blend_dest_factor = 3u;

    if (!bg_verts.empty()) {
        draw.vertex_count = static_cast<std::uint32_t>(bg_verts.size());
        vcs::ge_gpu_backend_accumulate_color_triangles(draw, bg_verts);
    }
    if (!fg_verts.empty()) {
        draw.vertex_count = static_cast<std::uint32_t>(fg_verts.size());
        vcs::ge_gpu_backend_accumulate_color_triangles(draw, fg_verts);
    }
}

} // namespace
