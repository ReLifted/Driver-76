#include "config.hpp"
#include "disc_setup.hpp"
#include "save_slots.hpp"
#include "../src/achievements.hpp"
#include "../src/button_prompts.hpp"
#include "../src/gamepad_bindings.hpp"

#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <bcrypt.h>

#include <array>
#include <cassert>
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <vector>

namespace {

std::string sha256_bytes(const std::vector<std::uint8_t> &data) {
    BCRYPT_ALG_HANDLE alg = nullptr;
    BCRYPT_HASH_HANDLE hash = nullptr;
    DWORD obj_len = 0, res = 0;
    assert(BCryptOpenAlgorithmProvider(&alg, BCRYPT_SHA256_ALGORITHM, nullptr, 0) == 0);
    assert(BCryptGetProperty(alg, BCRYPT_OBJECT_LENGTH, reinterpret_cast<PUCHAR>(&obj_len), sizeof(obj_len), &res, 0) == 0);
    std::vector<std::uint8_t> obj(obj_len);
    assert(BCryptCreateHash(alg, &hash, obj.data(), obj_len, nullptr, 0, 0) == 0);
    if (!data.empty()) {
        assert(BCryptHashData(hash, const_cast<PUCHAR>(data.data()), static_cast<ULONG>(data.size()), 0) == 0);
    }
    std::array<std::uint8_t, 32> digest{};
    assert(BCryptFinishHash(hash, digest.data(), static_cast<ULONG>(digest.size()), 0) == 0);
    BCryptDestroyHash(hash);
    BCryptCloseAlgorithmProvider(alg, 0);
    static constexpr char kHex[] = "0123456789abcdef";
    std::string hex(64, '0');
    for (std::size_t i = 0; i < digest.size(); ++i) {
        hex[i * 2] = kHex[digest[i] >> 4];
        hex[i * 2 + 1] = kHex[digest[i] & 0xF];
    }
    return hex;
}

void write_u32_le(std::vector<std::uint8_t> &buf, std::size_t off, std::uint32_t v) {
    buf[off + 0] = static_cast<std::uint8_t>(v & 0xFFu);
    buf[off + 1] = static_cast<std::uint8_t>((v >> 8u) & 0xFFu);
    buf[off + 2] = static_cast<std::uint8_t>((v >> 16u) & 0xFFu);
    buf[off + 3] = static_cast<std::uint8_t>((v >> 24u) & 0xFFu);
}

void write_u32_be(std::vector<std::uint8_t> &buf, std::size_t off, std::uint32_t v) {
    buf[off + 0] = static_cast<std::uint8_t>((v >> 24u) & 0xFFu);
    buf[off + 1] = static_cast<std::uint8_t>((v >> 16u) & 0xFFu);
    buf[off + 2] = static_cast<std::uint8_t>((v >> 8u) & 0xFFu);
    buf[off + 3] = static_cast<std::uint8_t>(v & 0xFFu);
}

} // namespace

int main() {
    const auto tmp = std::filesystem::temp_directory_path() / "driver76_launcher_test";
    std::error_code ec;
    std::filesystem::remove_all(tmp, ec);
    std::filesystem::create_directories(tmp, ec);

    // 1. Round-trip PSPNative.ini preserving comments & unrelated keys.
    const auto ini = tmp / "PSPNative.ini";
    {
        std::ofstream out(ini);
        out << "; keep this comment\n[Display]\nFullscreen=false\nCustomKey=keep\n";
        out << "[Controls]\nGamepadDeadzone=15\n[Gamepad]\nHorn=RS\nReload=B\nHandbrake=None\n";
    }
    d76::LauncherSettings s = d76::default_settings();
    assert(s.frame_rate == 0);
    assert(d76::load_pspnative_ini(ini, s));
    assert(s.fullscreen == false);
    s.fullscreen = true;
    s.resolution_mode = "Custom";
    s.width = 3840;
    s.height = 2160;
    s.internal_resolution_mode = "Custom";
    s.internal_width = 3840;
    s.internal_height = 2160;
    s.msaa = 4;
    s.anisotropic_filtering = 16;
    s.monitor = 1;
    s.mouse_sensitivity = 18;
    s.invert_camera_y = true;
    s.modern_gamepad_triggers = true;
    s.show_controls_overlay = true;
    s.button_prompts = "xbox";
    s.key_bindings[d76::KeyAction::Handbrake] = VK_LSHIFT;
    s.key_bindings[d76::KeyAction::Horn] = 'G';
    s.key_bindings[d76::KeyAction::EnterExit] = 'E';
    s.key_bindings[d76::KeyAction::Fire] = VK_XBUTTON1;
    s.key_bindings[d76::KeyAction::Pause] = 0;
    assert(d76::save_pspnative_ini(ini, s));

    d76::LauncherSettings reloaded = d76::default_settings();
    assert(d76::load_pspnative_ini(ini, reloaded));
    assert(reloaded.fullscreen == true);
    assert(reloaded.width == 3840 && reloaded.height == 2160);
    assert(reloaded.internal_width == 3840 && reloaded.internal_height == 2160);
    assert(reloaded.msaa == 4 && reloaded.anisotropic_filtering == 16);
    assert(reloaded.monitor == 1);
    assert(reloaded.mouse_sensitivity == 18 && reloaded.invert_camera_y == true);
    assert(reloaded.modern_gamepad_triggers == true);
    assert(reloaded.show_controls_overlay == true);
    assert(reloaded.button_prompts == "xbox");
    assert(reloaded.key_bindings[d76::KeyAction::Handbrake] == VK_LSHIFT);
    assert(reloaded.key_bindings[d76::KeyAction::Horn] == 'G');
    assert(reloaded.key_bindings[d76::KeyAction::EnterExit] == 'E');
    assert(reloaded.key_bindings[d76::KeyAction::Fire] == VK_XBUTTON1);
    assert(reloaded.key_bindings[d76::KeyAction::MoveForward] == 'W');
    assert(reloaded.key_bindings[d76::KeyAction::Pause] == 0);

    // Verify standalone runtime loader and key/pad name round-trips.
    d76::KeyBindings rt_kb = d76::default_key_bindings();
    assert(d76::load_keyboard_section(ini, rt_kb));
    assert(rt_kb == reloaded.key_bindings);
    assert(d76::ini_name_to_vk(d76::vk_to_ini_name(0)) == 0);
    d76::GamepadBindings rt_gp = d76::default_gamepad_bindings(true);
    int rt_dz = 24;
    assert(d76::load_gamepad_section(ini, rt_gp, &rt_dz));
    assert(rt_gp[d76::PadAction::Accelerate] == d76::PadButton::RT);
    assert(rt_gp[d76::PadAction::Brake] == d76::PadButton::LT);
    assert(rt_gp[d76::PadAction::Horn] == d76::PadButton::RS);
    assert(rt_gp[d76::PadAction::Reload] == d76::PadButton::B);
    assert(rt_gp[d76::PadAction::Handbrake] == d76::PadButton::None);
    assert(rt_dz == 15);
    assert(d76::ini_name_to_pad_button("L1") == d76::PadButton::LB);
    assert(d76::ini_name_to_pad_button("R2") == d76::PadButton::RT);
    assert(d76::ini_name_to_pad_button("R3") == d76::PadButton::RS);
    assert(d76::ini_name_to_pad_button("None") == d76::PadButton::None);
    assert(d76::ini_name_to_vk(d76::vk_to_ini_name(VK_SPACE)) == VK_SPACE);
    assert(d76::ini_name_to_vk(d76::vk_to_ini_name(VK_LBUTTON)) == VK_LBUTTON);
    assert(d76::ini_name_to_vk(d76::vk_to_ini_name(VK_F10)) == VK_F10);
    assert(d76::ini_name_to_vk(d76::vk_to_ini_name(0xE2)) == 0xE2);

    std::ifstream check_in(ini);
    std::string raw((std::istreambuf_iterator<char>(check_in)), std::istreambuf_iterator<char>());
    assert(raw.find("; keep this comment") != std::string::npos);
    assert(raw.find("CustomKey=keep") != std::string::npos);
    assert(raw.find("Enabled=true") != std::string::npos);
    assert(raw.find("Volume=100") != std::string::npos);

    // 2. Round-trip launcher.ini.
    const auto lini = tmp / "launcher.ini";
    s.language = "es";
    s.profile_name = "Ray76";
    s.active_save_slot = "hard-mode";
    assert(d76::save_launcher_ini(lini, s));
    d76::LauncherSettings lreloaded = d76::default_settings();
    assert(d76::load_launcher_ini(lini, lreloaded));
    assert(lreloaded.language == "es" && lreloaded.profile_name == "Ray76" &&
           lreloaded.active_save_slot == "hard-mode");

    // 3. Parse the real ULES00740.json and ULUS10235.json profiles if present next to repo root.
    const auto prof_dir = std::filesystem::current_path() / "profiles";
    const auto prof_path = prof_dir / "ULES00740.json";
    if (std::filesystem::is_regular_file(prof_path)) {
        d76::DiscProfile prof;
        std::string err;
        assert(d76::load_disc_profile(prof_path, prof, err));
        assert(prof.id == "ULES00740");
        assert(prof.version == "1.01");
        assert(prof.region == "Europe");
        assert(prof.movies_expected == 52);
        assert(prof.audio_expected == 161);
        assert(prof.files.size() == 15);

        std::vector<d76::DiscProfile> all_profs;
        assert(d76::load_disc_profiles(prof_dir, all_profs, err));
        assert(all_profs.size() >= 2);
        bool saw_eu = false, saw_us = false;
        for (const auto &p : all_profs) {
            if (p.id == "ULES00740") saw_eu = true;
            if (p.id == "ULUS10235") {
                saw_us = true;
                assert(p.version == "1.01");
                assert(p.region == "USA");
                assert(p.movies_expected == 34);
                assert(p.audio_expected == 123);
                assert(p.files.size() == 15);
            }
        }
        assert(saw_eu && saw_us);
    }

    // 4. End-to-end synthetic ISO + ALL.PSP extraction (PMF movie + ATRAC3 audio).
    {
        // Build a minimal ALL.PSP with 2 entries: 1 PSMF0014 movie (2064 bytes) and 1 RIFF/0x0270 ATRAC3 (64 bytes).
        const std::uint32_t header_and_table = 16u + 2u * 16u; // 48 bytes
        const std::uint32_t movie_off = 64u;
        const std::uint32_t movie_sz = 2064u;
        const std::uint32_t audio_off = movie_off + movie_sz;
        const std::uint32_t audio_sz = 64u;
        std::vector<std::uint8_t> all_psp(audio_off + audio_sz, 0);
        write_u32_le(all_psp, 0, 2);
        write_u32_le(all_psp, 4, 2);
        write_u32_le(all_psp, 8, 2);
        write_u32_le(all_psp, 12, 2);
        // Entry 0: movie
        write_u32_le(all_psp, 16 + 0, 1);
        write_u32_le(all_psp, 16 + 4, movie_off);
        write_u32_le(all_psp, 16 + 8, movie_sz);
        write_u32_le(all_psp, 16 + 12, movie_sz);
        // Entry 1: audio
        write_u32_le(all_psp, 32 + 0, 2);
        write_u32_le(all_psp, 32 + 4, audio_off);
        write_u32_le(all_psp, 32 + 8, audio_sz);
        write_u32_le(all_psp, 32 + 12, audio_sz);
        (void)header_and_table;

        std::memcpy(all_psp.data() + movie_off, "PSMF0014", 8);
        write_u32_be(all_psp, movie_off + 8, 2048u);
        write_u32_be(all_psp, movie_off + 12, movie_sz - 2048u);

        std::memcpy(all_psp.data() + audio_off, "RIFF", 4);
        write_u32_le(all_psp, audio_off + 4, audio_sz - 8u);
        std::memcpy(all_psp.data() + audio_off + 8, "WAVEfmt ", 8);
        all_psp[audio_off + 20] = 0x70;
        all_psp[audio_off + 21] = 0x02;

        // Place ALL.PSP at LBA 1 (offset 2048) inside a synthetic ISO.
        std::vector<std::uint8_t> iso_bytes(2048u + all_psp.size(), 0);
        std::memcpy(iso_bytes.data() + 2048u, all_psp.data(), all_psp.size());
        const auto iso_path = tmp / "synthetic.iso";
        {
            std::ofstream out(iso_path, std::ios::binary);
            out.write(reinterpret_cast<const char *>(iso_bytes.data()), static_cast<std::streamsize>(iso_bytes.size()));
        }

        d76::DiscProfile synth{};
        synth.id = "TEST00001";
        synth.version = "1.00";
        synth.iso_size = iso_bytes.size();
        synth.iso_sha256 = sha256_bytes(iso_bytes);
        synth.boot = "PSP_GAME/USRDIR/ALL.PSP";
        synth.files.push_back({"PSP_GAME/USRDIR/ALL.PSP", 1, all_psp.size(), sha256_bytes(all_psp)});

        const auto data_dir = tmp / "data";
        std::string err;
        int last_pct = -1;
        const bool ok = d76::extract_iso_to_data(
            iso_path, data_dir, synth,
            [&](int pct, const std::string &) { last_pct = pct; },
            err);
        assert(ok && err.empty());
        assert(last_pct == 100);
        assert(std::filesystem::is_regular_file(data_dir / "disc" / "PSP_GAME" / "USRDIR" / "ALL.PSP"));
        assert(std::filesystem::is_regular_file(data_dir / "movies" / (std::to_string(movie_off) + ".pmf")));
        assert(std::filesystem::is_regular_file(data_dir / "audio" / (std::to_string(audio_off) + ".at3")));

        const auto st = d76::inspect_disc_data(data_dir, synth, true);
        assert(st.files_present == 1 && st.files_expected == 1);
        assert(st.movies_present == 1 && st.audio_present == 1);
        assert(st.ready);

        // Multi-profile auto-detection and stale media cleanup.
        d76::DiscProfile other{};
        other.id = "OTHER0001";
        other.version = "1.00";
        other.region = "Other";
        other.iso_size = iso_bytes.size() + 1024u;
        other.iso_sha256 = std::string(64, '0');
        other.boot = "PSP_GAME/SYSDIR/BOOT.BIN";
        other.files.push_back({"PSP_GAME/SYSDIR/BOOT.BIN", 0, 16, std::string(64, '0')});

        const auto multi_dir = tmp / "data_multi";
        std::filesystem::create_directories(multi_dir / "movies", ec);
        { std::ofstream stale(multi_dir / "movies" / "999999.pmf", std::ios::binary); stale << "stale"; }
        d76::DiscProfile matched{};
        assert(d76::extract_iso_to_data_multi(iso_path, multi_dir, {other, synth}, &matched, nullptr, err));
        assert(matched.id == "TEST00001");
        assert(!std::filesystem::exists(multi_dir / "movies" / "999999.pmf"));
        d76::DiscProfile detected{};
        const auto mst = d76::inspect_installed_disc(multi_dir, {other, synth}, &detected, true);
        assert(mst.ready && detected.id == "TEST00001");

        // Corrupt ISO should be rejected by SHA-256 verification.
        synth.iso_sha256[0] = (synth.iso_sha256[0] == 'a') ? 'b' : 'a';
        assert(!d76::extract_iso_to_data(iso_path, data_dir, synth, nullptr, err));
        assert(err.find("SHA-256") != std::string::npos);
    }

    // 5. Multi-save playthrough slots (list, create, duplicate, update profile, delete, guards).
    {
        const auto bin_dir = tmp / "bin_slots";
        std::filesystem::create_directories(bin_dir / "SAVEDATA" / "ULES00740001", ec);
        {
            std::ofstream sf(bin_dir / "SAVEDATA" / "ULES00740001" / "00000000.000", std::ios::binary);
            sf << "dummy-save-data-1234";
        }
        auto slots = d76::list_save_slots(bin_dir, "Ray");
        assert(slots.size() == 1);
        assert(slots[0].is_default && slots[0].id.empty() && slots[0].has_save);
        assert(d76::format_save_slot_combo_label(slots[0]).find("Default") == 0);

        d76::SaveSlot s1{}, s2{}, dup{};
        std::string err;
        assert(d76::create_save_slot(bin_dir, "Partida 2!", "Slink", s1, err));
        assert(s1.id == "partida_2" && !s1.has_save && s1.profile_name == "Slink");
        // Duplicate display name must produce a unique folder slug (_2).
        assert(d76::create_save_slot(bin_dir, "Partida 2!", "Zhou", s2, err));
        assert(s2.id == "partida_2_2" && s2.profile_name == "Zhou");

        // Update profile name persisted in slot.ini.
        assert(d76::update_save_slot_profile_name(bin_dir, s1.id, "Ray76"));
        slots = d76::list_save_slots(bin_dir, "Ray");
        assert(slots.size() == 3);
        bool found_s1 = false;
        for (const auto &sl : slots) {
            if (sl.id == s1.id) {
                assert(sl.profile_name == "Ray76");
                found_s1 = true;
            }
        }
        assert(found_s1);

        // Duplicate Default slot into a custom slot, verifying save payload is copied.
        assert(d76::duplicate_save_slot(bin_dir, slots[0], "Backup Run", dup, err));
        assert(dup.id == "backup_run" && dup.has_save);
        assert(std::filesystem::is_regular_file(dup.path / "ULES00740001" / "00000000.000"));
        assert(std::filesystem::file_size(dup.path / "ULES00740001" / "00000000.000") == 20);

        // Guard against deleting Default or path-traversal IDs.
        assert(!d76::delete_save_slot(bin_dir, "", err));
        assert(!d76::delete_save_slot(bin_dir, "../SAVEDATA", err));
        assert(std::filesystem::is_regular_file(bin_dir / "SAVEDATA" / "ULES00740001" / "00000000.000"));

        // Delete custom slot cleanly.
        assert(d76::delete_save_slot(bin_dir, dup.id, err));
        assert(!std::filesystem::exists(dup.path));

        // Verify USA (ULUS10235*) save directories are also detected and duplicated.
        const auto us_bin = tmp / "bin_slots_usa";
        std::filesystem::create_directories(us_bin / "SAVEDATA" / "ULUS10235001", ec);
        {
            std::ofstream sf(us_bin / "SAVEDATA" / "ULUS10235001" / "00000000.000", std::ios::binary);
            sf << "usa-save-data-567890";
        }
        auto us_slots = d76::list_save_slots(us_bin, "Ray");
        assert(us_slots.size() == 1 && us_slots[0].has_save);
        d76::SaveSlot us_dup{};
        assert(d76::duplicate_save_slot(us_bin, us_slots[0], "USA Backup", us_dup, err));
        assert(us_dup.has_save && std::filesystem::is_regular_file(us_dup.path / "ULUS10235001" / "00000000.000"));
    }

    // 6. Local achievements: save parsing, progression milestones, monotonic persistence,
    //    slot duplication, and retroactive sync with existing ULES00740 save files.
    {
        // Reject all-zero uninitialized buffer (guards live RAM polling before profile load).
        std::vector<std::uint8_t> raw(d76::kSaveDataSize, 0u);
        d76::SaveProgress p{};
        assert(!d76::parse_save_progress(raw.data(), raw.size(), p));

        auto make_blank_save = [&](const std::string &name) {
            std::vector<std::uint8_t> buf(d76::kSaveDataSize, 0u);
            for (std::size_t i = 0u; i < name.size() && i < 19u; ++i) {
                buf[i * 2u] = static_cast<std::uint8_t>(name[i]);
            }
            for (std::size_t i = 0u; i < d76::kGarageSlotCount; ++i) {
                const std::size_t off = d76::kOffGarageSlots + i * d76::kGarageSlotStride;
                write_u32_le(buf, off, 2u);
                write_u32_le(buf, off + 4u, d76::kGarageEmptyVehId);
            }
            return buf;
        };

        // Fresh profile: only FirstProfile unlocks.
        auto fresh = make_blank_save("Ray76");
        assert(d76::parse_save_progress(fresh.data(), fresh.size(), p));
        assert(p.valid && p.profile_name == "Ray76");
        assert(p.story_missions_completed == 0u && p.chapters_completed == 0u && !p.story_completed);
        assert(p.garage_vehicles == 0u && p.stars_collected == 0u && p.cash == 0u);

        d76::AchievementStore store{};
        std::vector<d76::AchievementId> newly;
        assert(d76::evaluate_and_unlock(p, store, &newly, "2026-12-16 12:00:00") == 1u);
        assert(newly.size() == 1u && newly[0] == d76::AchievementId::FirstProfile);

        // First mission + Chapter 1 complete + cash $10,000 + 5 garage cars + 10 stars + 25 side jobs + story complete.
        auto progressed = make_blank_save("Ray76");
        write_u32_le(progressed, d76::kOffCurrentChapter, 1u);
        write_u32_le(progressed, d76::kOffChapterMissions, 1u); // Ch 1 mission 1
        assert(d76::parse_save_progress(progressed.data(), progressed.size(), p));
        assert(p.story_missions_completed == 1u && p.chapters_completed == 0u);
        newly.clear();
        assert(d76::evaluate_and_unlock(p, store, &newly, "2026-12-16 12:05:00") == 1u);
        assert(newly[0] == d76::AchievementId::FirstMission);

        // Advance to Chapter 2 (Chapter 1 finished = 4 missions) + $12,000 cash.
        write_u32_le(progressed, d76::kOffCurrentChapter, 2u);
        write_u32_le(progressed, d76::kOffChapterMissions, 0u);
        write_u32_le(progressed, d76::kOffPlayerCash, 12000u);
        assert(d76::parse_save_progress(progressed.data(), progressed.size(), p));
        assert(p.chapters_completed == 1u && p.story_missions_completed == 4u && p.cash == 12000u);
        newly.clear();
        assert(d76::evaluate_and_unlock(p, store, &newly, "2026-12-16 12:10:00") == 2u);
        assert(store.is_unlocked(d76::AchievementId::Chapter1Complete));
        assert(store.is_unlocked(d76::AchievementId::Cash10000));

        // Spend cash down to $200 and persist -> Cash10000 must stay unlocked (monotonic).
        const auto ach_root = tmp / "ach_slot_test";
        std::filesystem::create_directories(ach_root / "ULES00740001", ec);
        write_u32_le(progressed, d76::kOffPlayerCash, 200u);
        {
            std::ofstream sf(ach_root / "ULES00740001" / "00000000.000", std::ios::binary);
            sf.write(reinterpret_cast<const char *>(progressed.data()), static_cast<std::streamsize>(progressed.size()));
        }
        assert(d76::save_achievement_store(d76::achievements_file_path(ach_root), store));

        d76::AchievementStore synced{};
        d76::SaveProgress latest{};
        newly.clear();
        assert(d76::sync_achievements_for_save_root(ach_root, synced, latest, &newly));
        assert(newly.empty());
        assert(synced.is_unlocked(d76::AchievementId::Cash10000));
        assert(synced.unlocked_count() == 4u);

        // Endgame save unlocks all 18 achievements retroactively in one sync.
        auto endgame = make_blank_save("King76");
        write_u32_le(endgame, d76::kOffCurrentChapter, 6u);
        endgame[d76::kOffStoryCompleted] = 1u;
        for (std::size_t i = 0u; i < 25u; ++i) endgame[d76::kOffSideMissions + i] = 1u;
        endgame[d76::kOffSidePerfect] = 1u;
        endgame[d76::kOffGameUnlockables] = 1u;
        for (std::size_t i = 1u; i <= 5u; ++i) {
            write_u32_le(endgame, d76::kOffGarageSlots + i * d76::kGarageSlotStride + 4u, static_cast<std::uint32_t>(10u + i));
        }
        write_u32_le(endgame, d76::kOffPlayerCash, 50000u);
        endgame[d76::kOffStarsCollected] = 15u;

        const auto end_root = tmp / "ach_endgame";
        std::filesystem::create_directories(end_root / "ULES00740001", ec);
        {
            std::ofstream sf(end_root / "ULES00740001" / "00000000.000", std::ios::binary);
            sf.write(reinterpret_cast<const char *>(endgame.data()), static_cast<std::streamsize>(endgame.size()));
        }
        d76::AchievementStore end_store{};
        newly.clear();
        assert(d76::sync_achievements_for_save_root(end_root, end_store, latest, &newly));
        assert(latest.valid && latest.story_missions_completed == 26u && latest.chapters_completed == 6u);
        assert(newly.size() == d76::kAchievementCount);
        assert(end_store.unlocked_count() == d76::kAchievementCount);
        assert(std::filesystem::is_regular_file(end_root / "achievements.ini"));

        // Also verify USA save prefix (ULUS10235*) syncs achievements identically.
        const auto us_ach_root = tmp / "ach_usa_endgame";
        std::filesystem::create_directories(us_ach_root / "ULUS10235001", ec);
        {
            std::ofstream sf(us_ach_root / "ULUS10235001" / "00000000.000", std::ios::binary);
            sf.write(reinterpret_cast<const char *>(endgame.data()), static_cast<std::streamsize>(endgame.size()));
        }
        d76::AchievementStore us_store{};
        d76::SaveProgress us_latest{};
        newly.clear();
        assert(d76::sync_achievements_for_save_root(us_ach_root, us_store, us_latest, &newly));
        assert(us_latest.valid && us_store.unlocked_count() == d76::kAchievementCount);

        // Duplicating a save slot must also copy its achievements.ini.
        const auto dup_bin = tmp / "dup_ach_bin";
        std::filesystem::create_directories(dup_bin / "SAVEDATA" / "ULES00740001", ec);
        std::filesystem::copy_file(end_root / "ULES00740001" / "00000000.000",
                                   dup_bin / "SAVEDATA" / "ULES00740001" / "00000000.000", ec);
        std::filesystem::copy_file(end_root / "achievements.ini",
                                   dup_bin / "SAVEDATA" / "achievements.ini", ec);
        auto dup_slots = d76::list_save_slots(dup_bin, "King76");
        d76::SaveSlot cloned{};
        std::string err;
        assert(d76::duplicate_save_slot(dup_bin, dup_slots[0], "Cloned Run", cloned, err));
        assert(std::filesystem::is_regular_file(cloned.path / "achievements.ini"));

        // Real existing save verification (copied to temp dir so workspace save is untouched).
        const auto real_save = std::filesystem::current_path() / "build" / "native" / "bin" / "SAVEDATA" / "ULES00740001" / "00000000.000";
        if (std::filesystem::is_regular_file(real_save, ec)) {
            const auto real_tmp = tmp / "real_existing_save";
            std::filesystem::create_directories(real_tmp / "ULES00740001", ec);
            std::filesystem::copy_file(real_save, real_tmp / "ULES00740001" / "00000000.000", ec);
            d76::AchievementStore real_store{};
            d76::SaveProgress real_prog{};
            newly.clear();
            assert(d76::sync_achievements_for_save_root(real_tmp, real_store, real_prog, &newly));
            assert(real_prog.valid && !real_prog.profile_name.empty());
            assert(real_store.is_unlocked(d76::AchievementId::FirstProfile));
            if (real_prog.story_missions_completed >= 1u) {
                assert(real_store.is_unlocked(d76::AchievementId::FirstMission));
            }
            // Second sync must be idempotent (0 newly unlocked).
            newly.clear();
            assert(d76::sync_achievements_for_save_root(real_tmp, real_store, real_prog, &newly));
            assert(newly.empty());
        }
    }

    // 7. Dynamic on-screen button prompts: mode parsing, Sony vs Xbox/non-Sony detection,
    //    and 4x RGBA8 atlas synthesis across devices & contexts.
    {
        assert(d76::parse_prompt_mode("auto") == d76::PromptMode::Auto);
        assert(d76::parse_prompt_mode("  KEYBOARD ") == d76::PromptMode::Keyboard);
        assert(d76::parse_prompt_mode("teclado") == d76::PromptMode::Keyboard);
        assert(d76::parse_prompt_mode("xbox") == d76::PromptMode::Xbox);
        assert(d76::parse_prompt_mode("xbox360") == d76::PromptMode::Xbox);
        assert(d76::parse_prompt_mode("playstation") == d76::PromptMode::PlayStation);
        assert(d76::parse_prompt_mode("ps5") == d76::PromptMode::PlayStation);
        assert(d76::parse_prompt_mode("original") == d76::PromptMode::Original);

        // Sony controllers (by USB VID 0x054C in SDL3 GUID or controller name) -> PlayStation prompts.
        assert(d76::is_sony_controller("Generic HID", "030000004c050000e60c000000000000"));
        assert(d76::is_sony_controller("Generic BT",  "050000004C050000C405000000010000"));
        assert(d76::is_sony_controller("DualSense Wireless Controller", ""));
        assert(d76::is_sony_controller("DualShock 4", nullptr));
        assert(d76::is_sony_controller("PS4 Controller", nullptr));
        assert(d76::is_sony_controller("PS3 Sixaxis", nullptr));
        assert(d76::is_sony_controller("Wireless Controller", nullptr));

        // Xbox and all non-Sony controllers -> Xbox prompts (false).
        assert(!d76::is_sony_controller("Xbox 360 Controller", "030000005e0400008e02000000000000"));
        assert(!d76::is_sony_controller("Xbox Series X Controller", "030000005e040000120b000000000000"));
        assert(!d76::is_sony_controller("XInput Controller", ""));
        assert(!d76::is_sony_controller("Nintendo Switch Pro Controller", "030000007e0500000920000000000000"));
        assert(!d76::is_sony_controller("8BitDo Ultimate Controller", "03000000c82d00000631000000000000"));
        assert(!d76::is_sony_controller("Logitech Gamepad F310", "030000006d0400001dc2000000000000"));
        assert(!d76::is_sony_controller("Generic USB Joystick", ""));
        assert(!d76::is_sony_controller(nullptr, nullptr));

        // Atlas synthesis: preserve non-prompt regions, replace button slots cleanly,
        // and vary between Xbox, Keyboard, and Menu vs In-Vehicle / On-Foot contexts.
        std::vector<std::byte> orig(static_cast<std::size_t>(d76::kPromptAtlasOrigWidth) *
                                    d76::kPromptAtlasOrigHeight * 4u, std::byte{0});
        // Paint a recognizable marker inside the PSP diagram area (x=150, y=50) outside all 13 button slots.
        const std::size_t marker_off = (50u * d76::kPromptAtlasOrigWidth + 150u) * 4u;
        orig[marker_off + 0u] = std::byte{0x44};
        orig[marker_off + 1u] = std::byte{0x88};
        orig[marker_off + 2u] = std::byte{0xCC};
        orig[marker_off + 3u] = std::byte{0xFF};

        const auto kb = d76::default_key_bindings();
        const auto gp_modern = d76::default_gamepad_bindings(true);
        const auto xb_menu = d76::build_prompt_atlas_rgba8(orig, d76::PromptDevice::Xbox, 0, kb, gp_modern, true);
        const auto xb_foot = d76::build_prompt_atlas_rgba8(orig, d76::PromptDevice::Xbox, 1, kb, gp_modern, true);
        const auto xb_veh  = d76::build_prompt_atlas_rgba8(orig, d76::PromptDevice::Xbox, 2, kb, gp_modern, true);
        const auto kb_menu = d76::build_prompt_atlas_rgba8(orig, d76::PromptDevice::Keyboard, 0, kb, gp_modern, true);
        const auto kb_veh  = d76::build_prompt_atlas_rgba8(orig, d76::PromptDevice::Keyboard, 2, kb, gp_modern, true);

        const std::size_t expected_hi = static_cast<std::size_t>(d76::kPromptAtlasHiWidth) *
                                        d76::kPromptAtlasHiHeight * 4u;
        assert(xb_menu.size() == expected_hi);
        assert(xb_foot.size() == expected_hi);
        assert(xb_veh.size() == expected_hi);
        assert(kb_menu.size() == expected_hi);
        assert(kb_veh.size() == expected_hi);

        // Non-prompt diagram marker must survive bilinear 4x upscale intact.
        const std::size_t hi_marker = ((50u * 4u + 1u) * d76::kPromptAtlasHiWidth + (150u * 4u + 1u)) * 4u;
        assert(std::to_integer<int>(xb_menu[hi_marker + 2u]) > 150);
        assert(std::to_integer<int>(xb_menu[hi_marker + 3u]) > 200);

        // Cross slot must differ between Xbox (green A), Xbox vehicle modern (amber RT),
        // Keyboard menu (ENT), and Keyboard vehicle (W); On-Foot modern matches Menu (A/X).
        assert(xb_menu != kb_menu);
        assert(xb_menu != xb_veh);
        assert(xb_foot == xb_menu);
        assert(kb_menu != kb_veh);
    }

    std::filesystem::remove_all(tmp, ec);
    std::cout << "Launcher unit tests passed.\n";
    return 0;
}
