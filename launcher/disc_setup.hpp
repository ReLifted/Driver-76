#pragma once

#include <cstdint>
#include <filesystem>
#include <functional>
#include <string>
#include <vector>

namespace d76 {

struct DiscFileEntry {
    std::string relative_path;
    std::uint64_t lba = 0;
    std::uint64_t size = 0;
    std::string sha256;
};

struct DiscProfile {
    std::string id;
    std::string version;
    std::uint64_t iso_size = 0;
    std::string iso_sha256;
    std::string boot;
    std::vector<DiscFileEntry> files;
};

struct DiscStatus {
    bool ready = false;
    std::size_t files_present = 0;
    std::size_t files_expected = 0;
    std::size_t movies_present = 0;
    std::size_t audio_present = 0;
    std::string summary;
};

using ProgressCallback = std::function<void(int percent, const std::string &message)>;

bool load_disc_profile(const std::filesystem::path &json_path, DiscProfile &out, std::string &error);

DiscStatus inspect_disc_data(const std::filesystem::path &data_dir,
                             const DiscProfile &profile,
                             bool verify_hashes = false);

bool extract_iso_to_data(const std::filesystem::path &iso_path,
                         const std::filesystem::path &data_dir,
                         const DiscProfile &profile,
                         const ProgressCallback &progress,
                         std::string &error);

} // namespace d76
