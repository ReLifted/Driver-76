#pragma once

#include <filesystem>
#include <string>
#include <vector>

namespace d76 {

struct SaveSlot {
    std::string id;                  // "" for Default (SAVEDATA), folder slug for SAVEDATA_SLOTS/<id>
    std::string display_name;        // Friendly label shown in launcher UI
    std::string profile_name;        // In-game profile name for this playthrough
    std::filesystem::path path;      // Full savedata root path passed as DRIVER76_SAVEDATA_DIR
    bool is_default = false;
    bool has_save = false;
    std::string last_modified_label; // "YYYY-MM-DD HH:MM" or "New Game"
};

std::filesystem::path save_slots_dir(const std::filesystem::path &bin_dir);

std::vector<SaveSlot> list_save_slots(const std::filesystem::path &bin_dir,
                                      const std::string &default_profile_name = "Player");

bool create_save_slot(const std::filesystem::path &bin_dir,
                      const std::string &display_name,
                      const std::string &profile_name,
                      SaveSlot &out_slot,
                      std::string &error);

bool duplicate_save_slot(const std::filesystem::path &bin_dir,
                         const SaveSlot &source,
                         const std::string &new_display_name,
                         SaveSlot &out_slot,
                         std::string &error);

bool delete_save_slot(const std::filesystem::path &bin_dir,
                      const std::string &slot_id,
                      std::string &error);

bool update_save_slot_profile_name(const std::filesystem::path &bin_dir,
                                   const std::string &slot_id,
                                   const std::string &profile_name);

std::string format_save_slot_combo_label(const SaveSlot &slot);

} // namespace d76
