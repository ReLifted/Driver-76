#pragma once

#include <algorithm>
#include <array>
#include <cctype>
#include <chrono>
#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <ctime>
#include <filesystem>
#include <fstream>
#include <string>
#include <string_view>
#include <vector>

namespace d76 {

// Exact Driver '76 (ULES-00740 / ULUS-10235 v1.01) save file (00000000.000) & guest RAM layout.
// Verified against BOOT.BIN mission/profile routines and real save captures.
inline constexpr std::size_t kSaveDataSize = 41312u; // 0xA160
#ifdef DRIVER76_EDITION_ULUS10235
inline constexpr std::uint32_t kGuestProfilePtrAddr = 0x08C3E0F0u;
inline constexpr std::uint32_t kGuestProfileStaticAddr = 0x08D0D980u;
#else
inline constexpr std::uint32_t kGuestProfilePtrAddr = 0x08C3E1B0u;
inline constexpr std::uint32_t kGuestProfileStaticAddr = 0x08D0DA40u;
#endif

inline bool is_driver76_save_dir(std::string_view dir_name) noexcept {
    return dir_name.size() > 9u &&
           (dir_name.rfind("ULES00740", 0u) == 0u || dir_name.rfind("ULUS10235", 0u) == 0u);
}

inline constexpr std::size_t kOffProfileNameUtf16 = 0x0000u; // 20 x uint16_t (40 bytes)
inline constexpr std::size_t kOffLastMissionId    = 0x0028u; // uint32_t
inline constexpr std::size_t kOffCurrentChapter   = 0x002Cu; // uint32_t (0 = intro, 1..6 = chapter)
inline constexpr std::size_t kOffChapterMissions  = 0x0040u; // 6 x uint32_t (done flags for current chapter)
inline constexpr std::size_t kOffSideMissions     = 0x0058u; // 65 x uint8_t (side mission completed)
inline constexpr std::size_t kOffStoryCompleted   = 0x00B0u; // uint8_t (1 = all 6 chapters finished)
inline constexpr std::size_t kOffGameUnlockables  = 0x04A4u; // 13 x uint8_t (built-in game unlockables)
inline constexpr std::size_t kOffSidePerfect      = 0x04B1u; // 65 x uint8_t (side mission record/perfect)
inline constexpr std::size_t kOffGarageSlots      = 0x04F8u; // 128 x 264 bytes (+0: state, +4: vehicle_id, 201 = empty)
inline constexpr std::size_t kGarageSlotCount     = 128u;
inline constexpr std::size_t kGarageSlotStride    = 264u;
inline constexpr std::uint32_t kGarageEmptyVehId  = 201u;
inline constexpr std::size_t kOffPlayerCash       = 0x9B34u; // uint32_t (0..999999)
inline constexpr std::size_t kOffStarsCollected   = 0x9B50u; // uint8_t (0..50)

// Story mission counts per chapter from BOOT.BIN chapter table at 0x08C04240 (total = 26).
inline constexpr std::array<std::uint32_t, 6> kChapterMissionCounts = {4u, 6u, 4u, 4u, 3u, 5u};
inline constexpr std::uint32_t kTotalStoryMissions = 26u;
inline constexpr std::uint32_t kTotalStars = 50u;

struct SaveProgress {
    bool valid = false;
    std::string profile_name;
    std::uint32_t last_mission_id = 0u;
    std::uint32_t current_chapter = 0u;
    std::uint32_t chapters_completed = 0u;
    std::uint32_t story_missions_completed = 0u;
    bool story_completed = false;
    std::uint32_t side_missions_completed = 0u;
    std::uint32_t side_missions_perfect = 0u;
    std::uint32_t game_unlockables = 0u;
    std::uint32_t garage_vehicles = 0u;
    std::uint32_t cash = 0u;
    std::uint32_t stars_collected = 0u;
};

enum class AchievementId : std::size_t {
    FirstProfile = 0,
    FirstMission,
    Chapter1Complete,
    Chapter2Complete,
    Chapter3Complete,
    Chapter4Complete,
    Chapter5Complete,
    StoryComplete,
    FirstSideJob,
    SideJobs10,
    SideJobs25,
    FirstStar,
    Stars10,
    FirstGarageCar,
    Garage5,
    Cash10000,
    FirstReward,
    PerfectSideJob,
    Count
};

inline constexpr std::size_t kAchievementCount = static_cast<std::size_t>(AchievementId::Count);

struct AchievementDef {
    AchievementId id;
    const char *key;
    const char *category;
    std::uint32_t target;
    // Language order: 0=en, 1=es, 2=fr, 3=de, 4=it (pure ASCII for crisp DX12 bitmap font & Win32 compatibility)
    std::array<const char *, 5> titles;
    std::array<const char *, 5> descriptions;
};

inline constexpr std::array<AchievementDef, kAchievementCount> kAchievementCatalog = {{
    {
        AchievementId::FirstProfile, "first_profile", "Story", 1u,
        {"WELCOME TO '76", "BIENVENIDO AL '76", "BIENVENUE EN '76", "WILLKOMMEN IN '76", "BENVENUTO NEL '76"},
        {"Create or load a Driver '76 profile.",
         "Crea o carga un perfil de Driver '76.",
         "Creez ou chargez un profil Driver '76.",
         "Erstelle oder lade ein Driver-'76-Profil.",
         "Crea o carica un profilo di Driver '76."}
    },
    {
        AchievementId::FirstMission, "first_mission", "Story", 1u,
        {"FIRST JOB", "PRIMER ENCARGO", "PREMIER CONTRAT", "ERSTER AUFTRAG", "PRIMO LAVORO"},
        {"Complete your first story mission.",
         "Completa tu primera mision de historia.",
         "Terminez votre premiere mission d'histoire.",
         "Schliesse deine erste Story-Mission ab.",
         "Completa la tua prima missione storia."}
    },
    {
        AchievementId::Chapter1Complete, "chapter_1", "Story", 1u,
        {"CHAPTER 1 COMPLETE", "CAPITULO 1 COMPLETADO", "CHAPITRE 1 TERMINE", "KAPITEL 1 FERTIG", "CAPITOLO 1 COMPLETATO"},
        {"Finish all missions in Chapter 1.",
         "Completa todas las misiones del Capitulo 1.",
         "Terminez toutes les missions du Chapitre 1.",
         "Schliesse alle Missionen in Kapitel 1 ab.",
         "Completa tutte le missioni del Capitolo 1."}
    },
    {
        AchievementId::Chapter2Complete, "chapter_2", "Story", 2u,
        {"CHAPTER 2 COMPLETE", "CAPITULO 2 COMPLETADO", "CHAPITRE 2 TERMINE", "KAPITEL 2 FERTIG", "CAPITOLO 2 COMPLETATO"},
        {"Finish all missions in Chapter 2.",
         "Completa todas las misiones del Capitulo 2.",
         "Terminez toutes les missions du Chapitre 2.",
         "Schliesse alle Missionen in Kapitel 2 ab.",
         "Completa tutte le missioni del Capitolo 2."}
    },
    {
        AchievementId::Chapter3Complete, "chapter_3", "Story", 3u,
        {"CHAPTER 3 COMPLETE", "CAPITULO 3 COMPLETADO", "CHAPITRE 3 TERMINE", "KAPITEL 3 FERTIG", "CAPITOLO 3 COMPLETATO"},
        {"Finish all missions in Chapter 3.",
         "Completa todas las misiones del Capitulo 3.",
         "Terminez toutes les missions du Chapitre 3.",
         "Schliesse alle Missionen in Kapitel 3 ab.",
         "Completa tutte le missioni del Capitolo 3."}
    },
    {
        AchievementId::Chapter4Complete, "chapter_4", "Story", 4u,
        {"CHAPTER 4 COMPLETE", "CAPITULO 4 COMPLETADO", "CHAPITRE 4 TERMINE", "KAPITEL 4 FERTIG", "CAPITOLO 4 COMPLETATO"},
        {"Finish all missions in Chapter 4.",
         "Completa todas las misiones del Capitulo 4.",
         "Terminez toutes les missions du Chapitre 4.",
         "Schliesse alle Missionen in Kapitel 4 ab.",
         "Completa tutte le missioni del Capitolo 4."}
    },
    {
        AchievementId::Chapter5Complete, "chapter_5", "Story", 5u,
        {"CHAPTER 5 COMPLETE", "CAPITULO 5 COMPLETADO", "CHAPITRE 5 TERMINE", "KAPITEL 5 FERTIG", "CAPITOLO 5 COMPLETATO"},
        {"Finish all missions in Chapter 5.",
         "Completa todas las misiones del Capitulo 5.",
         "Terminez toutes les missions du Chapitre 5.",
         "Schliesse alle Missionen in Kapitel 5 ab.",
         "Completa tutte le missioni del Capitolo 5."}
    },
    {
        AchievementId::StoryComplete, "story_complete", "Story", 6u,
        {"KING OF '76", "REY DEL '76", "ROI DE '76", "KOENIG VON '76", "RE DEL '76"},
        {"Complete all 6 chapters of the main story.",
         "Completa los 6 capitulos de la historia principal.",
         "Terminez les 6 chapitres de l'histoire principale.",
         "Schliesse alle 6 Kapitel der Hauptstory ab.",
         "Completa tutti i 6 capitoli della storia principale."}
    },
    {
        AchievementId::FirstSideJob, "first_side_job", "Side Jobs", 1u,
        {"SIDE HUSTLE", "TRABAJO SECUNDARIO", "PETIT BOULOT", "NEBENJOB", "LAVORETTO"},
        {"Complete your first side job in New York.",
         "Completa tu primer trabajo secundario en Nueva York.",
         "Terminez votre premiere mission secondaire a New York.",
         "Schliesse deinen ersten Nebenauftrag in New York ab.",
         "Completa il tuo primo incarico secondario a New York."}
    },
    {
        AchievementId::SideJobs10, "side_jobs_10", "Side Jobs", 10u,
        {"STREET VETERAN", "VETERANO CALLEJERO", "VETERAN DES RUES", "STRASSENVETERAN", "VETERANO DI STRADA"},
        {"Complete 10 side jobs across the city.",
         "Completa 10 trabajos secundarios por la ciudad.",
         "Terminez 10 missions secondaires en ville.",
         "Schliesse 10 Nebenauftraege in der Stadt ab.",
         "Completa 10 incarichi secondari in citta."}
    },
    {
        AchievementId::SideJobs25, "side_jobs_25", "Side Jobs", 25u,
        {"CITY CONTRACTOR", "CONTRATISTA URBANO", "PRO DE LA VILLE", "STADTPROFI", "PRO DELLA CITTA"},
        {"Complete 25 side jobs across the city.",
         "Completa 25 trabajos secundarios por la ciudad.",
         "Terminez 25 missions secondaires en ville.",
         "Schliesse 25 Nebenauftraege in der Stadt ab.",
         "Completa 25 incarichi secondari in citta."}
    },
    {
        AchievementId::FirstStar, "first_star", "Collectibles", 1u,
        {"STAR SEEKER", "BUSCADOR DE ESTRELLAS", "CHASSEUR D'ETOILES", "STERNENSUCHER", "CACCIATORE DI STELLE"},
        {"Collect your first hidden Star in 1976 NYC.",
         "Recoge tu primera Estrella oculta en NYC 1976.",
         "Collectez votre premiere Etoile cachee a NYC 1976.",
         "Sammle deinen ersten versteckten Stern in NYC 1976.",
         "Raccogli la tua prima Stella nascosta nella NYC 1976."}
    },
    {
        AchievementId::Stars10, "stars_10", "Collectibles", 10u,
        {"NYC EXPLORER", "EXPLORADOR DE NYC", "EXPLORATEUR DE NYC", "NYC-ENTDECKER", "ESPLORATORE DI NYC"},
        {"Collect 10 hidden Stars across the city.",
         "Recoge 10 Estrellas ocultas por la ciudad.",
         "Collectez 10 Etoiles cachees dans la ville.",
         "Sammle 10 versteckte Sterne in der Stadt.",
         "Raccogli 10 Stelle nascoste in tutta la citta."}
    },
    {
        AchievementId::FirstGarageCar, "first_garage_car", "Garage", 1u,
        {"KEYS TO THE GARAGE", "LLAVES DEL GARAJE", "CLES DU GARAGE", "GARAGENSCHLUESSEL", "CHIAVI DEL GARAGE"},
        {"Own your first vehicle in the garage.",
         "Consigue tu primer vehiculo en el garaje.",
         "Possedez votre premier vehicule au garage.",
         "Besitze dein erstes Fahrzeug in der Garage.",
         "Possiedi il tuo primo veicolo nel garage."}
    },
    {
        AchievementId::Garage5, "garage_5", "Garage", 5u,
        {"CAR COLLECTOR", "COLECCIONISTA DE COCHES", "COLLECTIONNEUR", "AUTOSAMMLER", "COLLEZIONISTA"},
        {"Store 5 vehicles in your garage.",
         "Guarda 5 vehiculos en tu garaje.",
         "Stockez 5 vehicules dans votre garage.",
         "Lagere 5 Fahrzeuge in deiner Garage.",
         "Conserva 5 veicoli nel tuo garage."}
    },
    {
        AchievementId::Cash10000, "cash_10000", "Economy", 10000u,
        {"BIG ROLLER", "BOLSILLOS LLENOS", "GROS PORTEFEUILLE", "GROSSVERDIENER", "PEZZO GROSSO"},
        {"Hold at least $10,000 in cash.",
         "Reune al menos $10,000 en efectivo.",
         "Detenez au moins 10 000 $ en especes.",
         "Besitze mindestens 10.000 $ Bargeld.",
         "Accumula almeno 10.000 $ in contanti."}
    },
    {
        AchievementId::FirstReward, "first_reward", "Mastery", 1u,
        {"SECRET UNLOCKED", "SECRETO DESBLOQUEADO", "SECRET DEBLOQUE", "GEHEIMNIS FREI", "SEGRETO SBLOCCATO"},
        {"Unlock an in-game bonus reward from side jobs.",
         "Desbloquea una recompensa extra completando encargos.",
         "Debloquez une recompense bonus grace aux missions.",
         "Schalte eine Spielbelohnung ueber Auftraege frei.",
         "Sblocca una ricompensa bonus dagli incarichi."}
    },
    {
        AchievementId::PerfectSideJob, "perfect_side_job", "Mastery", 1u,
        {"FLAWLESS RUN", "CARRERA IMPECABLE", "SANS FAUTE", "PERFEKTER LAUF", "CORSA PERFETTA"},
        {"Beat a side job with a top record.",
         "Supera un trabajo secundario con marca perfecta.",
         "Reussissez une mission secondaire avec un record.",
         "Schliesse einen Nebenauftrag mit Bestleistung ab.",
         "Completa un incarico secondario con record perfetto."}
    }
}};

inline int language_code_to_index(std::string_view lang) noexcept {
    if (lang == "es") return 1;
    if (lang == "fr") return 2;
    if (lang == "de") return 3;
    if (lang == "it") return 4;
    return 0;
}

inline const AchievementDef &achievement_def(AchievementId id) noexcept {
    const std::size_t idx = static_cast<std::size_t>(id);
    return kAchievementCatalog[idx < kAchievementCount ? idx : 0u];
}

inline const char *achievement_title(AchievementId id, int lang_idx = 0) noexcept {
    const int li = (lang_idx >= 0 && lang_idx < 5) ? lang_idx : 0;
    return achievement_def(id).titles[static_cast<std::size_t>(li)];
}

inline const char *achievement_desc(AchievementId id, int lang_idx = 0) noexcept {
    const int li = (lang_idx >= 0 && lang_idx < 5) ? lang_idx : 0;
    return achievement_def(id).descriptions[static_cast<std::size_t>(li)];
}

inline std::uint32_t read_u32_le_safe(const std::uint8_t *buf, std::size_t off) noexcept {
    std::uint32_t v = 0u;
    std::memcpy(&v, buf + off, sizeof(v));
    return v;
}

inline std::uint16_t read_u16_le_safe(const std::uint8_t *buf, std::size_t off) noexcept {
    std::uint16_t v = 0u;
    std::memcpy(&v, buf + off, sizeof(v));
    return v;
}

inline std::string decode_utf16le_profile_name(const std::uint8_t *data, std::size_t max_chars = 20u) {
    std::string out;
    out.reserve(max_chars);
    for (std::size_t i = 0u; i < max_chars; ++i) {
        const std::uint16_t ch = read_u16_le_safe(data, i * 2u);
        if (ch == 0u) break;
        if (ch < 0x20u || ch >= 0xFFFEu) return {};
        if (ch < 0x80u) {
            out.push_back(static_cast<char>(ch));
        } else if (ch < 0x800u) {
            out.push_back(static_cast<char>(0xC0u | (ch >> 6u)));
            out.push_back(static_cast<char>(0x80u | (ch & 0x3Fu)));
        } else {
            out.push_back(static_cast<char>(0xE0u | (ch >> 12u)));
            out.push_back(static_cast<char>(0x80u | ((ch >> 6u) & 0x3Fu)));
            out.push_back(static_cast<char>(0x80u | (ch & 0x3Fu)));
        }
    }
    return out;
}

inline bool parse_save_progress(const std::uint8_t *data, std::size_t size, SaveProgress &out) {
    out = SaveProgress{};
    if (!data || size < kSaveDataSize) return false;

    const std::string name = decode_utf16le_profile_name(data + kOffProfileNameUtf16, 20u);
    if (name.empty()) return false;

    const std::uint32_t last_mission = read_u32_le_safe(data, kOffLastMissionId);
    const std::uint32_t cur_chapter = read_u32_le_safe(data, kOffCurrentChapter);
    const std::uint8_t story_done_raw = data[kOffStoryCompleted];
    const std::uint32_t cash = read_u32_le_safe(data, kOffPlayerCash);
    const std::uint32_t stars = data[kOffStarsCollected];

    if (cur_chapter > 6u) return false;
    if (story_done_raw > 1u) return false;
    if (cash > 999999u) return false;
    if (stars > 125u) return false;

    // Verify garage table structure so uninitialized zeroed RAM is rejected cleanly.
    std::uint32_t initialized_slots = 0u;
    std::uint32_t owned_vehicles = 0u;
    for (std::size_t i = 0u; i < kGarageSlotCount; ++i) {
        const std::size_t slot_off = kOffGarageSlots + i * kGarageSlotStride;
        const std::uint32_t slot_state = read_u32_le_safe(data, slot_off);
        const std::uint32_t veh_id = read_u32_le_safe(data, slot_off + 4u);
        if (veh_id > kGarageEmptyVehId) return false;
        if (slot_state != 0u) {
            ++initialized_slots;
            if (veh_id < kGarageEmptyVehId) {
                ++owned_vehicles;
            }
        }
    }
    if (initialized_slots < 32u) return false;

    std::uint32_t chapters_done = 0u;
    std::uint32_t missions_done = 0u;
    if (story_done_raw != 0u) {
        chapters_done = 6u;
        missions_done = kTotalStoryMissions;
    } else if (cur_chapter >= 1u && cur_chapter <= 6u) {
        chapters_done = cur_chapter - 1u;
        for (std::uint32_t c = 0u; c < chapters_done; ++c) {
            missions_done += kChapterMissionCounts[c];
        }
        const std::uint32_t cur_max = kChapterMissionCounts[cur_chapter - 1u];
        for (std::uint32_t k = 0u; k < cur_max; ++k) {
            const std::uint32_t flag = read_u32_le_safe(data, kOffChapterMissions + k * 4u);
            if (flag != 0u) ++missions_done;
        }
    }

    std::uint32_t side_done = 0u;
    std::uint32_t side_perf = 0u;
    for (std::size_t i = 0u; i < 65u; ++i) {
        if (data[kOffSideMissions + i] != 0u) ++side_done;
        if (data[kOffSidePerfect + i] != 0u) ++side_perf;
    }

    std::uint32_t rewards = 0u;
    for (std::size_t i = 0u; i < 13u; ++i) {
        if (data[kOffGameUnlockables + i] != 0u) ++rewards;
    }

    out.valid = true;
    out.profile_name = name;
    out.last_mission_id = last_mission;
    out.current_chapter = cur_chapter;
    out.chapters_completed = chapters_done;
    out.story_missions_completed = missions_done;
    out.story_completed = (story_done_raw != 0u);
    out.side_missions_completed = side_done;
    out.side_missions_perfect = side_perf;
    out.game_unlockables = rewards;
    out.garage_vehicles = owned_vehicles;
    out.cash = cash;
    out.stars_collected = stars;
    return true;
}

inline bool load_save_file_progress(const std::filesystem::path &save_file, SaveProgress &out) {
    out = SaveProgress{};
    std::error_code ec;
    if (!std::filesystem::is_regular_file(save_file, ec) || ec) return false;
    if (std::filesystem::file_size(save_file, ec) != kSaveDataSize || ec) return false;
    std::ifstream in(save_file, std::ios::binary);
    if (!in.is_open()) return false;
    std::vector<std::uint8_t> bytes(kSaveDataSize);
    in.read(reinterpret_cast<char *>(bytes.data()), static_cast<std::streamsize>(bytes.size()));
    if (static_cast<std::size_t>(in.gcount()) != kSaveDataSize) return false;
    return parse_save_progress(bytes.data(), bytes.size(), out);
}

inline std::uint32_t achievement_current_value(AchievementId id, const SaveProgress &p) noexcept {
    if (!p.valid) return 0u;
    switch (id) {
    case AchievementId::FirstProfile:     return 1u;
    case AchievementId::FirstMission:     return p.story_missions_completed;
    case AchievementId::Chapter1Complete: return p.chapters_completed;
    case AchievementId::Chapter2Complete: return p.chapters_completed;
    case AchievementId::Chapter3Complete: return p.chapters_completed;
    case AchievementId::Chapter4Complete: return p.chapters_completed;
    case AchievementId::Chapter5Complete: return p.chapters_completed;
    case AchievementId::StoryComplete:    return p.story_completed ? 6u : p.chapters_completed;
    case AchievementId::FirstSideJob:     return p.side_missions_completed;
    case AchievementId::SideJobs10:       return p.side_missions_completed;
    case AchievementId::SideJobs25:       return p.side_missions_completed;
    case AchievementId::FirstStar:        return p.stars_collected;
    case AchievementId::Stars10:          return p.stars_collected;
    case AchievementId::FirstGarageCar:   return p.garage_vehicles;
    case AchievementId::Garage5:          return p.garage_vehicles;
    case AchievementId::Cash10000:        return p.cash;
    case AchievementId::FirstReward:      return p.game_unlockables;
    case AchievementId::PerfectSideJob:   return p.side_missions_perfect;
    default:                              return 0u;
    }
}

inline bool achievement_satisfied(AchievementId id, const SaveProgress &p) noexcept {
    if (!p.valid) return false;
    if (id == AchievementId::StoryComplete) return p.story_completed;
    return achievement_current_value(id, p) >= achievement_def(id).target;
}

struct AchievementEntryState {
    bool unlocked = false;
    std::string unlocked_at; // "YYYY-MM-DD HH:MM:SS"
};

struct AchievementStore {
    std::string profile_name;
    std::array<AchievementEntryState, kAchievementCount> entries{};

    bool is_unlocked(AchievementId id) const noexcept {
        const std::size_t idx = static_cast<std::size_t>(id);
        return idx < kAchievementCount && entries[idx].unlocked;
    }

    std::size_t unlocked_count() const noexcept {
        std::size_t n = 0u;
        for (const auto &e : entries) {
            if (e.unlocked) ++n;
        }
        return n;
    }
};

inline std::filesystem::path achievements_file_path(const std::filesystem::path &savedata_root) {
    return savedata_root / "achievements.ini";
}

inline std::string current_achievement_timestamp() {
    const auto now = std::chrono::system_clock::now();
    const std::time_t tt = std::chrono::system_clock::to_time_t(now);
    std::tm local_tm{};
#ifdef _WIN32
    localtime_s(&local_tm, &tt);
#else
    localtime_r(&tt, &local_tm);
#endif
    char buf[32]{};
    std::snprintf(buf, sizeof(buf), "%04d-%02d-%02d %02d:%02d:%02d",
                  local_tm.tm_year + 1900, local_tm.tm_mon + 1, local_tm.tm_mday,
                  local_tm.tm_hour, local_tm.tm_min, local_tm.tm_sec);
    return buf;
}

inline bool load_achievement_store(const std::filesystem::path &ini_path, AchievementStore &store) {
    store = AchievementStore{};
    std::ifstream in(ini_path);
    if (!in.is_open()) return false;

    auto trim = [](std::string s) {
        auto is_sp = [](unsigned char c) { return std::isspace(c) != 0; };
        while (!s.empty() && is_sp(static_cast<unsigned char>(s.front()))) s.erase(s.begin());
        while (!s.empty() && is_sp(static_cast<unsigned char>(s.back()))) s.pop_back();
        return s;
    };

    std::string line, section;
    while (std::getline(in, line)) {
        const std::string t = trim(line);
        if (t.empty() || t[0] == ';' || t[0] == '#') continue;
        if (t.front() == '[' && t.back() == ']') {
            section = trim(t.substr(1u, t.size() - 2u));
            continue;
        }
        const auto eq = t.find('=');
        if (eq == std::string::npos) continue;
        const std::string k = trim(t.substr(0u, eq));
        const std::string v = trim(t.substr(eq + 1u));
        if (section == "Meta") {
            if (k == "ProfileName") store.profile_name = v;
        } else if (section == "Unlocked") {
            if (v.empty() || v == "0" || v == "false") continue;
            for (std::size_t i = 0u; i < kAchievementCount; ++i) {
                if (k == kAchievementCatalog[i].key) {
                    store.entries[i].unlocked = true;
                    store.entries[i].unlocked_at = v;
                    break;
                }
            }
        }
    }
    return true;
}

inline bool save_achievement_store(const std::filesystem::path &ini_path, const AchievementStore &store) {
    std::error_code ec;
    if (ini_path.has_parent_path()) {
        std::filesystem::create_directories(ini_path.parent_path(), ec);
        if (ec) return false;
    }
    auto tmp_path = ini_path;
    tmp_path += ".tmp";
    {
        std::ofstream out(tmp_path, std::ios::binary | std::ios::trunc);
        if (!out.is_open()) return false;
        out << "[Meta]\r\n";
        out << "Version=1\r\n";
        if (!store.profile_name.empty()) {
            std::string clean_name = store.profile_name;
            clean_name.erase(std::remove_if(clean_name.begin(), clean_name.end(),
                                            [](unsigned char c) { return c < 0x20u; }),
                             clean_name.end());
            out << "ProfileName=" << clean_name << "\r\n";
        }
        out << "\r\n[Unlocked]\r\n";
        for (std::size_t i = 0u; i < kAchievementCount; ++i) {
            if (store.entries[i].unlocked) {
                out << kAchievementCatalog[i].key << "="
                    << (store.entries[i].unlocked_at.empty() ? "1" : store.entries[i].unlocked_at)
                    << "\r\n";
            }
        }
        out.flush();
        if (!out.good()) {
            out.close();
            std::filesystem::remove(tmp_path, ec);
            return false;
        }
    }
    std::filesystem::rename(tmp_path, ini_path, ec);
    if (ec) {
        // Fallback overwrite on Windows if destination exists across filesystems.
        std::filesystem::copy_file(tmp_path, ini_path, std::filesystem::copy_options::overwrite_existing, ec);
        std::filesystem::remove(tmp_path, ec);
        if (ec) return false;
    }
    return true;
}

inline std::size_t evaluate_and_unlock(const SaveProgress &progress,
                                       AchievementStore &store,
                                       std::vector<AchievementId> *newly_unlocked = nullptr,
                                       const std::string &timestamp_override = {}) {
    if (!progress.valid) return 0u;
    if (!progress.profile_name.empty()) {
        store.profile_name = progress.profile_name;
    }
    std::string ts;
    std::size_t added = 0u;
    for (std::size_t i = 0u; i < kAchievementCount; ++i) {
        const auto id = static_cast<AchievementId>(i);
        if (store.entries[i].unlocked) continue;
        if (!achievement_satisfied(id, progress)) continue;
        if (ts.empty()) {
            ts = timestamp_override.empty() ? current_achievement_timestamp() : timestamp_override;
        }
        store.entries[i].unlocked = true;
        store.entries[i].unlocked_at = ts;
        ++added;
        if (newly_unlocked) newly_unlocked->push_back(id);
    }
    return added;
}

// Inspect all Driver '76 save directories (ULES00740* / ULUS10235*) under `savedata_root`,
// reconcile existing progress into `savedata_root/achievements.ini`, and return
// the most recently modified valid SaveProgress snapshot.
inline bool sync_achievements_for_save_root(const std::filesystem::path &savedata_root,
                                            AchievementStore &store,
                                            SaveProgress &latest_progress,
                                            std::vector<AchievementId> *newly_unlocked = nullptr) {
    const auto ini_path = achievements_file_path(savedata_root);
    const bool had_ini = load_achievement_store(ini_path, store);
    latest_progress = SaveProgress{};

    std::error_code ec;
    if (!std::filesystem::is_directory(savedata_root, ec) || ec) {
        return had_ini;
    }

    struct FoundSave {
        std::filesystem::path file;
        std::filesystem::file_time_type mtime{};
        bool has_mtime = false;
    };
    std::vector<FoundSave> saves;

    for (const auto &entry : std::filesystem::directory_iterator(savedata_root, ec)) {
        if (ec || !entry.is_directory(ec) || ec) continue;
        const std::string dir_name = entry.path().filename().string();
        if (!is_driver76_save_dir(dir_name)) continue;
        const auto data_file = entry.path() / "00000000.000";
        std::error_code fec;
        if (!std::filesystem::is_regular_file(data_file, fec) || fec) continue;
        if (std::filesystem::file_size(data_file, fec) != kSaveDataSize || fec) continue;
        const auto mt = std::filesystem::last_write_time(data_file, fec);
        saves.push_back(FoundSave{data_file, mt, !fec});
    }

    if (saves.empty()) {
        return had_ini;
    }

    // Process oldest -> newest so the most recent save becomes `latest_progress`
    // while every existing save slot inside this playthrough contributes unlocks.
    std::sort(saves.begin(), saves.end(), [](const FoundSave &a, const FoundSave &b) {
        if (a.has_mtime != b.has_mtime) return !a.has_mtime;
        if (a.has_mtime && a.mtime != b.mtime) return a.mtime < b.mtime;
        return a.file < b.file;
    });

    std::size_t total_added = 0u;
    for (const auto &s : saves) {
        SaveProgress p{};
        if (!load_save_file_progress(s.file, p)) continue;
        total_added += evaluate_and_unlock(p, store, newly_unlocked);
        latest_progress = p;
    }

    if (latest_progress.valid && (total_added > 0u || (!had_ini && store.unlocked_count() > 0u))) {
        (void)save_achievement_store(ini_path, store);
    }
    return latest_progress.valid || had_ini;
}

} // namespace d76
