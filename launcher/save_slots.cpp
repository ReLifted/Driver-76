#include "save_slots.hpp"

#include <algorithm>
#include <cctype>
#include <chrono>
#include <cstdio>
#include <ctime>
#include <fstream>
#include <string_view>

namespace d76 {
namespace {

std::string trim_copy(std::string s) {
    auto is_sp = [](unsigned char c) { return std::isspace(c) != 0; };
    while (!s.empty() && is_sp(static_cast<unsigned char>(s.front()))) s.erase(s.begin());
    while (!s.empty() && is_sp(static_cast<unsigned char>(s.back()))) s.pop_back();
    return s;
}

std::string sanitize_profile_name(std::string s) {
    s = trim_copy(std::move(s));
    if (s.empty()) s = "Player";
    if (s.size() > 19u) s.resize(19u);
    return s;
}

std::string sanitize_display_name(std::string s) {
    s = trim_copy(std::move(s));
    // Strip control chars / newlines so slot.ini stays single-line clean.
    s.erase(std::remove_if(s.begin(), s.end(), [](unsigned char c) { return c < 0x20u; }), s.end());
    if (s.size() > 48u) s.resize(48u);
    return s;
}

std::string make_slug(std::string_view display_name) {
    std::string slug;
    slug.reserve(display_name.size());
    bool prev_sep = false;
    for (unsigned char c : display_name) {
        if ((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')) {
            slug.push_back(static_cast<char>(c));
            prev_sep = false;
        } else if (c >= 'A' && c <= 'Z') {
            slug.push_back(static_cast<char>(c - 'A' + 'a'));
            prev_sep = false;
        } else if (c == ' ' || c == '-' || c == '_') {
            if (!slug.empty() && !prev_sep) {
                slug.push_back('_');
                prev_sep = true;
            }
        }
    }
    while (!slug.empty() && slug.back() == '_') slug.pop_back();
    if (slug.empty()) slug = "playthrough";
    if (slug.size() > 36u) slug.resize(36u);
    return slug;
}

bool is_safe_slot_id(std::string_view id) noexcept {
    if (id.empty() || id.size() > 64u) return false;
    if (id == "." || id == "..") return false;
    for (unsigned char c : id) {
        if (c == '/' || c == '\\' || c == ':' || c < 0x20u) return false;
    }
    return id.find("..") == std::string_view::npos;
}

std::string format_file_time(std::filesystem::file_time_type ft) {
    using namespace std::chrono;
    const auto sys_now = system_clock::now();
    const auto file_now = std::filesystem::file_time_type::clock::now();
    const auto sys_tp = time_point_cast<seconds>(sys_now + (ft - file_now));
    const std::time_t tt = system_clock::to_time_t(sys_tp);
    std::tm local_tm{};
#ifdef _WIN32
    localtime_s(&local_tm, &tt);
#else
    localtime_r(&tt, &local_tm);
#endif
    char buf[32]{};
    std::snprintf(buf, sizeof(buf), "%04d-%02d-%02d %02d:%02d",
                  local_tm.tm_year + 1900, local_tm.tm_mon + 1, local_tm.tm_mday,
                  local_tm.tm_hour, local_tm.tm_min);
    return buf;
}

void read_slot_meta(const std::filesystem::path &slot_path, std::string &display_name, std::string &profile_name) {
    std::ifstream in(slot_path / "slot.ini");
    if (!in.is_open()) return;
    std::string line;
    while (std::getline(in, line)) {
        const std::string t = trim_copy(line);
        if (t.empty() || t[0] == ';' || t[0] == '#' || t[0] == '[') continue;
        const auto eq = t.find('=');
        if (eq == std::string::npos) continue;
        const std::string k = trim_copy(t.substr(0, eq));
        const std::string v = trim_copy(t.substr(eq + 1));
        if (k == "Name" && !v.empty()) display_name = sanitize_display_name(v);
        else if (k == "ProfileName" && !v.empty()) profile_name = sanitize_profile_name(v);
    }
}

bool write_slot_meta(const std::filesystem::path &slot_path,
                     const std::string &display_name,
                     const std::string &profile_name) {
    std::error_code ec;
    std::filesystem::create_directories(slot_path, ec);
    if (ec) return false;
    std::ofstream out(slot_path / "slot.ini", std::ios::binary | std::ios::trunc);
    if (!out.is_open()) return false;
    out << "[Slot]\r\n";
    out << "Name=" << sanitize_display_name(display_name) << "\r\n";
    out << "ProfileName=" << sanitize_profile_name(profile_name) << "\r\n";
    return out.good();
}

bool is_driver76_save_dir(const std::string &dir_name) {
    return dir_name.size() > 9u &&
           (dir_name.rfind("ULES00740", 0) == 0 || dir_name.rfind("ULUS10235", 0) == 0);
}

// Inspect Driver '76 PSP save slots (ULES00740* / ULUS10235*) inside `root`.
void inspect_slot_saves(SaveSlot &slot) {
    slot.has_save = false;
    slot.last_modified_label = "New Game";
    std::error_code ec;
    if (!std::filesystem::is_directory(slot.path, ec) || ec) return;

    bool has_time = false;
    std::filesystem::file_time_type newest{};
    for (const auto &entry : std::filesystem::directory_iterator(slot.path, ec)) {
        if (ec || !entry.is_directory(ec) || ec) continue;
        const std::string dir_name = entry.path().filename().string();
        if (!is_driver76_save_dir(dir_name)) continue;
        std::error_code fec;
        for (const auto &f : std::filesystem::directory_iterator(entry.path(), fec)) {
            if (fec || !f.is_regular_file(fec) || fec) continue;
            if (f.path().extension() == ".tmp") continue;
            if (f.file_size(fec) == 0u || fec) continue;
            slot.has_save = true;
            const auto mt = f.last_write_time(fec);
            if (!fec && (!has_time || mt > newest)) {
                newest = mt;
                has_time = true;
            }
        }
    }
    if (slot.has_save) {
        slot.last_modified_label = has_time ? ("Saved " + format_file_time(newest)) : "Saved";
    }
}

} // namespace

std::filesystem::path save_slots_dir(const std::filesystem::path &bin_dir) {
    return bin_dir / "SAVEDATA_SLOTS";
}

std::vector<SaveSlot> list_save_slots(const std::filesystem::path &bin_dir,
                                      const std::string &default_profile_name) {
    std::vector<SaveSlot> slots;

    // Slot 0: always the legacy/default SAVEDATA directory.
    SaveSlot def{};
    def.id = "";
    def.display_name = "Default";
    def.profile_name = sanitize_profile_name(default_profile_name);
    def.path = bin_dir / "SAVEDATA";
    def.is_default = true;
    inspect_slot_saves(def);
    slots.push_back(std::move(def));

    std::vector<SaveSlot> custom;
    const auto slots_root = save_slots_dir(bin_dir);
    std::error_code ec;
    if (std::filesystem::is_directory(slots_root, ec) && !ec) {
        for (const auto &entry : std::filesystem::directory_iterator(slots_root, ec)) {
            if (ec || !entry.is_directory(ec) || ec) continue;
            const std::string id = entry.path().filename().string();
            if (!is_safe_slot_id(id)) continue;
            SaveSlot s{};
            s.id = id;
            s.display_name = id;
            s.profile_name = sanitize_profile_name(default_profile_name);
            s.path = entry.path();
            s.is_default = false;
            read_slot_meta(s.path, s.display_name, s.profile_name);
            inspect_slot_saves(s);
            custom.push_back(std::move(s));
        }
    }
    std::sort(custom.begin(), custom.end(), [](const SaveSlot &a, const SaveSlot &b) {
        return a.display_name < b.display_name;
    });
    for (auto &s : custom) slots.push_back(std::move(s));
    return slots;
}

bool create_save_slot(const std::filesystem::path &bin_dir,
                      const std::string &display_name,
                      const std::string &profile_name,
                      SaveSlot &out_slot,
                      std::string &error) {
    const std::string clean_name = sanitize_display_name(display_name);
    if (clean_name.empty()) {
        error = "Please enter a name for the new playthrough.";
        return false;
    }
    const auto root = save_slots_dir(bin_dir);
    std::error_code ec;
    std::filesystem::create_directories(root, ec);
    if (ec) {
        error = "Could not create SAVEDATA_SLOTS directory.";
        return false;
    }

    const std::string base_slug = make_slug(clean_name);
    std::string candidate = base_slug;
    for (int suffix = 2; std::filesystem::exists(root / candidate, ec); ++suffix) {
        candidate = base_slug + "_" + std::to_string(suffix);
    }

    const auto slot_path = root / candidate;
    const std::string clean_profile = sanitize_profile_name(profile_name.empty() ? clean_name : profile_name);
    if (!write_slot_meta(slot_path, clean_name, clean_profile)) {
        error = "Failed to initialize the new playthrough folder.";
        return false;
    }

    out_slot = SaveSlot{};
    out_slot.id = candidate;
    out_slot.display_name = clean_name;
    out_slot.profile_name = clean_profile;
    out_slot.path = slot_path;
    out_slot.is_default = false;
    inspect_slot_saves(out_slot);
    return true;
}

bool duplicate_save_slot(const std::filesystem::path &bin_dir,
                         const SaveSlot &source,
                         const std::string &new_display_name,
                         SaveSlot &out_slot,
                         std::string &error) {
    if (!create_save_slot(bin_dir, new_display_name, source.profile_name, out_slot, error)) {
        return false;
    }
    std::error_code ec;
    if (std::filesystem::is_directory(source.path, ec) && !ec) {
        for (const auto &entry : std::filesystem::directory_iterator(source.path, ec)) {
            if (ec || !entry.is_directory(ec) || ec) continue;
            const std::string dir_name = entry.path().filename().string();
            if (!is_driver76_save_dir(dir_name)) continue;
            const auto dst_dir = out_slot.path / dir_name;
            std::filesystem::create_directories(dst_dir, ec);
            if (ec) {
                error = "Failed to copy save files to the new playthrough.";
                return false;
            }
            for (const auto &f : std::filesystem::directory_iterator(entry.path(), ec)) {
                if (ec || !f.is_regular_file(ec) || ec) continue;
                if (f.path().extension() == ".tmp") continue;
                std::filesystem::copy_file(f.path(), dst_dir / f.path().filename(),
                                           std::filesystem::copy_options::overwrite_existing, ec);
                if (ec) {
                    error = "Failed to copy save file: " + f.path().filename().string();
                    return false;
                }
            }
        }
        const auto src_ach = source.path / "achievements.ini";
        if (std::filesystem::is_regular_file(src_ach, ec) && !ec) {
            std::filesystem::copy_file(src_ach, out_slot.path / "achievements.ini",
                                       std::filesystem::copy_options::overwrite_existing, ec);
            ec.clear();
        }
    }
    inspect_slot_saves(out_slot);
    return true;
}

bool delete_save_slot(const std::filesystem::path &bin_dir,
                      const std::string &slot_id,
                      std::string &error) {
    if (!is_safe_slot_id(slot_id)) {
        error = "The Default playthrough cannot be deleted.";
        return false;
    }
    const auto target = save_slots_dir(bin_dir) / slot_id;
    std::error_code ec;
    if (!std::filesystem::is_directory(target, ec) || ec) {
        error = "Selected playthrough folder was not found.";
        return false;
    }
    std::filesystem::remove_all(target, ec);
    if (ec) {
        error = "Could not delete the selected playthrough folder.";
        return false;
    }
    return true;
}

bool update_save_slot_profile_name(const std::filesystem::path &bin_dir,
                                   const std::string &slot_id,
                                   const std::string &profile_name) {
    if (!is_safe_slot_id(slot_id)) return false;
    const auto slot_path = save_slots_dir(bin_dir) / slot_id;
    std::error_code ec;
    if (!std::filesystem::is_directory(slot_path, ec) || ec) return false;
    std::string display_name = slot_id;
    std::string old_profile = profile_name;
    read_slot_meta(slot_path, display_name, old_profile);
    return write_slot_meta(slot_path, display_name, profile_name);
}

std::string format_save_slot_combo_label(const SaveSlot &slot) {
    return slot.display_name + "  (" + slot.last_modified_label + ")";
}

} // namespace d76
