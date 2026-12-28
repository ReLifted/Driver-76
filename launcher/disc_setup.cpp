#include "disc_setup.hpp"

#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <bcrypt.h>

#include <algorithm>
#include <array>
#include <cctype>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <unordered_set>

namespace d76 {
namespace {

class Sha256Hasher {
public:
    Sha256Hasher() {
        if (BCryptOpenAlgorithmProvider(&alg_, BCRYPT_SHA256_ALGORITHM, nullptr, 0) == 0) {
            DWORD obj_len = 0, res = 0;
            if (BCryptGetProperty(alg_, BCRYPT_OBJECT_LENGTH, reinterpret_cast<PUCHAR>(&obj_len),
                                  sizeof(obj_len), &res, 0) == 0) {
                obj_.resize(obj_len);
                ok_ = BCryptCreateHash(alg_, &hash_, obj_.data(), obj_len, nullptr, 0, 0) == 0;
            }
        }
    }
    ~Sha256Hasher() {
        if (hash_) BCryptDestroyHash(hash_);
        if (alg_) BCryptCloseAlgorithmProvider(alg_, 0);
    }
    Sha256Hasher(const Sha256Hasher &) = delete;
    Sha256Hasher &operator=(const Sha256Hasher &) = delete;

    bool update(const void *data, std::size_t len) {
        if (!ok_) return false;
        if (len == 0) return true;
        ok_ = BCryptHashData(hash_, reinterpret_cast<PUCHAR>(const_cast<void *>(data)),
                             static_cast<ULONG>(len), 0) == 0;
        return ok_;
    }

    std::string finish_hex() {
        if (!ok_) return {};
        std::array<std::uint8_t, 32> digest{};
        if (BCryptFinishHash(hash_, digest.data(), static_cast<ULONG>(digest.size()), 0) != 0) {
            ok_ = false;
            return {};
        }
        static constexpr char kHex[] = "0123456789abcdef";
        std::string out(64, '0');
        for (std::size_t i = 0; i < digest.size(); ++i) {
            out[i * 2] = kHex[digest[i] >> 4];
            out[i * 2 + 1] = kHex[digest[i] & 0xF];
        }
        return out;
    }

private:
    BCRYPT_ALG_HANDLE alg_ = nullptr;
    BCRYPT_HASH_HANDLE hash_ = nullptr;
    std::vector<std::uint8_t> obj_;
    bool ok_ = false;
};

std::string sha256_file(const std::filesystem::path &path,
                        const ProgressCallback &progress = nullptr,
                        int base_pct = 0,
                        int span_pct = 0,
                        const std::string &label = {}) {
    std::ifstream in(path, std::ios::binary);
    if (!in) return {};
    in.seekg(0, std::ios::end);
    const auto total = static_cast<std::uint64_t>(in.tellg());
    in.seekg(0, std::ios::beg);

    Sha256Hasher hasher;
    std::vector<char> buf(4 * 1024 * 1024);
    std::uint64_t done = 0;
    while (in) {
        in.read(buf.data(), static_cast<std::streamsize>(buf.size()));
        const auto got = static_cast<std::size_t>(in.gcount());
        if (got == 0) break;
        if (!hasher.update(buf.data(), got)) return {};
        done += got;
        if (progress && total > 0 && span_pct > 0) {
            const int pct = base_pct + static_cast<int>((done * static_cast<std::uint64_t>(span_pct)) / total);
            progress(pct, label);
        }
    }
    return hasher.finish_hex();
}

// Minimal strict JSON reader for profiles/ULES00740.json.
struct JsonCursor {
    const std::string &text;
    std::size_t pos = 0;

    void skip_ws() {
        while (pos < text.size() && std::isspace(static_cast<unsigned char>(text[pos]))) ++pos;
    }
    bool consume(char c) {
        skip_ws();
        if (pos < text.size() && text[pos] == c) {
            ++pos;
            return true;
        }
        return false;
    }
    bool parse_string(std::string &out) {
        skip_ws();
        if (pos >= text.size() || text[pos] != '"') return false;
        ++pos;
        out.clear();
        while (pos < text.size()) {
            const char c = text[pos++];
            if (c == '"') return true;
            if (c == '\\') {
                if (pos >= text.size()) return false;
                const char esc = text[pos++];
                switch (esc) {
                case '"': case '\\': case '/': out.push_back(esc); break;
                case 'n': out.push_back('\n'); break;
                case 'r': out.push_back('\r'); break;
                case 't': out.push_back('\t'); break;
                default: return false;
                }
            } else {
                out.push_back(c);
            }
        }
        return false;
    }
    bool parse_u64(std::uint64_t &out) {
        skip_ws();
        if (pos >= text.size() || !std::isdigit(static_cast<unsigned char>(text[pos]))) return false;
        std::uint64_t val = 0;
        while (pos < text.size() && std::isdigit(static_cast<unsigned char>(text[pos]))) {
            val = val * 10u + static_cast<std::uint64_t>(text[pos++] - '0');
        }
        out = val;
        return true;
    }
    bool skip_value() {
        skip_ws();
        if (pos >= text.size()) return false;
        if (text[pos] == '"') {
            std::string dummy;
            return parse_string(dummy);
        }
        if (text[pos] == '{') {
            ++pos;
            if (consume('}')) return true;
            while (true) {
                std::string k;
                if (!parse_string(k) || !consume(':') || !skip_value()) return false;
                if (consume('}')) return true;
                if (!consume(',')) return false;
            }
        }
        if (text[pos] == '[') {
            ++pos;
            if (consume(']')) return true;
            while (true) {
                if (!skip_value()) return false;
                if (consume(']')) return true;
                if (!consume(',')) return false;
            }
        }
        while (pos < text.size() && !std::isspace(static_cast<unsigned char>(text[pos])) &&
               text[pos] != ',' && text[pos] != '}' && text[pos] != ']') {
            ++pos;
        }
        return true;
    }
};

std::uint32_t read_u32_le(const std::uint8_t *p) {
    return static_cast<std::uint32_t>(p[0]) |
           (static_cast<std::uint32_t>(p[1]) << 8u) |
           (static_cast<std::uint32_t>(p[2]) << 16u) |
           (static_cast<std::uint32_t>(p[3]) << 24u);
}

std::uint16_t read_u16_le(const std::uint8_t *p) {
    return static_cast<std::uint16_t>(p[0]) | (static_cast<std::uint16_t>(p[1]) << 8u);
}

std::uint32_t read_u32_be(const std::uint8_t *p) {
    return (static_cast<std::uint32_t>(p[0]) << 24u) |
           (static_cast<std::uint32_t>(p[1]) << 16u) |
           (static_cast<std::uint32_t>(p[2]) << 8u) |
           static_cast<std::uint32_t>(p[3]);
}

bool copy_extent(std::ifstream &src,
                 const std::filesystem::path &dst,
                 std::uint64_t offset,
                 std::uint64_t size,
                 const std::string &expected_sha,
                 std::string &error) {
    std::error_code ec;
    if (std::filesystem::is_regular_file(dst, ec) && std::filesystem::file_size(dst, ec) == size) {
        if (expected_sha.empty() || sha256_file(dst) == expected_sha) return true;
    }
    if (dst.has_parent_path()) std::filesystem::create_directories(dst.parent_path(), ec);
    if (ec) {
        error = "Failed to create directory for " + dst.string();
        return false;
    }

    const auto part = dst.parent_path() / (dst.filename().string() + ".part");
    src.clear();
    src.seekg(static_cast<std::streamoff>(offset), std::ios::beg);
    if (!src) {
        error = "Seek failed while reading " + dst.filename().string();
        return false;
    }

    Sha256Hasher hasher;
    std::vector<char> buf(4 * 1024 * 1024);
    {
        std::ofstream out(part, std::ios::binary | std::ios::trunc);
        if (!out) {
            error = "Failed to open output file " + dst.string();
            return false;
        }
        std::uint64_t remaining = size;
        while (remaining > 0) {
            const auto chunk = static_cast<std::size_t>(std::min<std::uint64_t>(buf.size(), remaining));
            src.read(buf.data(), static_cast<std::streamsize>(chunk));
            const auto got = static_cast<std::size_t>(src.gcount());
            if (got != chunk) {
                error = "Truncated input while extracting " + dst.filename().string();
                std::filesystem::remove(part, ec);
                return false;
            }
            if (!expected_sha.empty() && !hasher.update(buf.data(), got)) {
                error = "SHA-256 hashing failed for " + dst.filename().string();
                std::filesystem::remove(part, ec);
                return false;
            }
            out.write(buf.data(), static_cast<std::streamsize>(got));
            if (!out) {
                error = "Disk write failed for " + dst.string();
                std::filesystem::remove(part, ec);
                return false;
            }
            remaining -= got;
        }
    }

    if (!expected_sha.empty() && hasher.finish_hex() != expected_sha) {
        std::filesystem::remove(part, ec);
        error = "Checksum mismatch while extracting " + dst.filename().string();
        return false;
    }
    std::filesystem::remove(dst, ec);
    ec.clear();
    std::filesystem::rename(part, dst, ec);
    if (ec) {
        std::filesystem::remove(part, ec);
        error = "Failed to finalize extracted file " + dst.string();
        return false;
    }
    return true;
}

std::size_t count_files_with_ext(const std::filesystem::path &dir, const char *ext) {
    std::error_code ec;
    std::size_t count = 0;
    for (const auto &entry : std::filesystem::directory_iterator(dir, ec)) {
        if (ec) break;
        if (entry.is_regular_file(ec) && entry.path().extension() == ext) ++count;
    }
    return count;
}

std::string format_profile_label(const DiscProfile &p) {
    std::string s = p.id + " v" + p.version;
    if (!p.region.empty()) s += " (" + p.region + ")";
    return s;
}

std::string format_supported_list(const std::vector<DiscProfile> &profiles) {
    std::string out;
    for (std::size_t i = 0; i < profiles.size(); ++i) {
        if (i > 0) out += ", ";
        out += format_profile_label(profiles[i]);
    }
    return out;
}

std::size_t expected_movies_for(const DiscProfile &p) {
    if (p.movies_expected > 0) return p.movies_expected;
    if (p.id == "ULES00740") return 52u;
    if (p.id == "ULUS10235") return 34u;
    return 1u;
}

std::size_t expected_audio_for(const DiscProfile &p) {
    if (p.audio_expected > 0) return p.audio_expected;
    if (p.id == "ULES00740") return 161u;
    if (p.id == "ULUS10235") return 123u;
    return 1u;
}

bool extract_verified_iso_to_data(const std::filesystem::path &iso_path,
                                  const std::filesystem::path &data_dir,
                                  const DiscProfile &profile,
                                  const ProgressCallback &progress,
                                  std::string &error) {
    std::error_code ec;
    std::ifstream iso(iso_path, std::ios::binary);
    if (!iso) {
        error = "Could not open ISO for reading.";
        return false;
    }

    const auto disc_dir = data_dir / "disc";
    for (std::size_t i = 0; i < profile.files.size(); ++i) {
        const auto &f = profile.files[i];
        if (f.relative_path.find("..") != std::string::npos) {
            error = "Unsafe relative path in disc profile: " + f.relative_path;
            return false;
        }
        const auto dst = disc_dir / std::filesystem::path(f.relative_path);
        const int pct = 35 + static_cast<int>((i * 35u) / std::max<std::size_t>(1, profile.files.size()));
        if (progress) progress(pct, "Extracting " + f.relative_path + "...");
        if (!copy_extent(iso, dst, f.lba * 2048ull, f.size, f.sha256, error)) return false;
    }
    iso.close();

    // Stage seekable PMF movies and ATRAC3 tracks from ALL.PSP.
    const auto archive_path = disc_dir / "PSP_GAME" / "USRDIR" / "ALL.PSP";
    std::ifstream archive(archive_path, std::ios::binary);
    if (!archive) {
        error = "Extracted ALL.PSP is missing.";
        return false;
    }
    const auto archive_size = std::filesystem::file_size(archive_path, ec);
    std::uint8_t hdr[16]{};
    archive.read(reinterpret_cast<char *>(hdr), sizeof(hdr));
    if (archive.gcount() != 16) {
        error = "ALL.PSP header is incomplete.";
        return false;
    }
    const std::uint32_t count = read_u32_le(hdr);
    if (read_u32_le(hdr + 4) != count || read_u32_le(hdr + 8) != count ||
        read_u32_le(hdr + 12) != count || count == 0 || count > 65536) {
        error = "Invalid ALL.PSP index count.";
        return false;
    }

    std::vector<std::uint8_t> table(static_cast<std::size_t>(count) * 16u);
    archive.read(reinterpret_cast<char *>(table.data()), static_cast<std::streamsize>(table.size()));
    if (static_cast<std::size_t>(archive.gcount()) != table.size()) {
        error = "ALL.PSP index table is truncated.";
        return false;
    }

    struct AssetExtent {
        std::uint64_t offset;
        std::uint64_t size;
        bool is_movie;
    };
    std::vector<AssetExtent> media;
    std::uint8_t probe[44]{};
    for (std::uint32_t i = 0; i < count; ++i) {
        const auto *rec = table.data() + static_cast<std::size_t>(i) * 16u;
        const std::uint64_t offset = read_u32_le(rec + 4);
        const std::uint64_t size = read_u32_le(rec + 8);
        const std::uint64_t size_copy = read_u32_le(rec + 12);
        if (size == 0 || size != size_copy || offset + size > archive_size) continue;
        archive.clear();
        archive.seekg(static_cast<std::streamoff>(offset), std::ios::beg);
        archive.read(reinterpret_cast<char *>(probe), sizeof(probe));
        if (archive.gcount() < 16) continue;
        if (std::memcmp(probe, "PSMF0014", 8) == 0 && size >= 2048 &&
            read_u32_be(probe + 8) == 2048u && read_u32_be(probe + 12) == size - 2048u) {
            media.push_back({offset, size, true});
        } else if (archive.gcount() >= 44 && std::memcmp(probe, "RIFF", 4) == 0 &&
                   std::memcmp(probe + 8, "WAVEfmt ", 8) == 0 &&
                   read_u32_le(probe + 4) + 8u == size && read_u16_le(probe + 20) == 0x0270u) {
            media.push_back({offset, size, false});
        }
    }

    const auto movies_dir = data_dir / "movies";
    const auto audio_dir = data_dir / "audio";
    std::unordered_set<std::string> expected_movies;
    std::unordered_set<std::string> expected_audio;
    for (std::size_t i = 0; i < media.size(); ++i) {
        const auto &m = media[i];
        const int pct = 70 + static_cast<int>((i * 29u) / std::max<std::size_t>(1, media.size()));
        if (progress && (i % 4 == 0 || i + 1 == media.size())) {
            progress(pct, m.is_movie ? "Staging PMF movies (" + std::to_string(i + 1) + "/" + std::to_string(media.size()) + ")..."
                                     : "Staging ATRAC3 audio (" + std::to_string(i + 1) + "/" + std::to_string(media.size()) + ")...");
        }
        const std::string name = std::to_string(m.offset) + (m.is_movie ? ".pmf" : ".at3");
        if (m.is_movie) expected_movies.insert(name);
        else expected_audio.insert(name);
        const auto dst = (m.is_movie ? movies_dir : audio_dir) / name;
        if (!copy_extent(archive, dst, m.offset, m.size, "", error)) return false;
    }

    // Remove stale media from any previously imported region/disc.
    auto prune_stale = [](const std::filesystem::path &dir, const char *ext,
                          const std::unordered_set<std::string> &keep) {
        std::error_code pec;
        if (!std::filesystem::is_directory(dir, pec) || pec) return;
        for (const auto &entry : std::filesystem::directory_iterator(dir, pec)) {
            if (pec || !entry.is_regular_file(pec) || pec) continue;
            if (entry.path().extension() != ext) continue;
            if (keep.find(entry.path().filename().string()) == keep.end()) {
                std::filesystem::remove(entry.path(), pec);
                pec.clear();
            }
        }
    };
    prune_stale(movies_dir, ".pmf", expected_movies);
    prune_stale(audio_dir, ".at3", expected_audio);

    if (progress) progress(100, "Game copy verified and ready to play.");
    return true;
}

} // namespace

bool load_disc_profile(const std::filesystem::path &json_path, DiscProfile &out, std::string &error) {
    std::ifstream in(json_path, std::ios::binary);
    if (!in) {
        error = "Could not open disc profile: " + json_path.string();
        return false;
    }
    std::string text((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
    JsonCursor cur{text, 0};
    out = DiscProfile{};

    if (!cur.consume('{')) {
        error = "Invalid JSON disc profile.";
        return false;
    }
    while (!cur.consume('}')) {
        std::string key;
        if (!cur.parse_string(key) || !cur.consume(':')) {
            error = "Malformed key in disc profile.";
            return false;
        }
        if (key == "id") {
            if (!cur.parse_string(out.id)) return false;
        } else if (key == "version") {
            if (!cur.parse_string(out.version)) return false;
        } else if (key == "region") {
            if (!cur.parse_string(out.region)) return false;
        } else if (key == "iso_size") {
            if (!cur.parse_u64(out.iso_size)) return false;
        } else if (key == "iso_sha256") {
            if (!cur.parse_string(out.iso_sha256)) return false;
        } else if (key == "boot") {
            if (!cur.parse_string(out.boot)) return false;
        } else if (key == "movies") {
            std::uint64_t val = 0;
            if (!cur.parse_u64(val)) return false;
            out.movies_expected = static_cast<std::size_t>(val);
        } else if (key == "audio") {
            std::uint64_t val = 0;
            if (!cur.parse_u64(val)) return false;
            out.audio_expected = static_cast<std::size_t>(val);
        } else if (key == "files") {
            if (!cur.consume('{')) return false;
            while (!cur.consume('}')) {
                DiscFileEntry entry;
                if (!cur.parse_string(entry.relative_path) || !cur.consume(':') || !cur.consume('{')) {
                    error = "Malformed file entry in disc profile.";
                    return false;
                }
                while (!cur.consume('}')) {
                    std::string fkey;
                    if (!cur.parse_string(fkey) || !cur.consume(':')) return false;
                    if (fkey == "lba") {
                        if (!cur.parse_u64(entry.lba)) return false;
                    } else if (fkey == "size") {
                        if (!cur.parse_u64(entry.size)) return false;
                    } else if (fkey == "sha256") {
                        if (!cur.parse_string(entry.sha256)) return false;
                    } else {
                        if (!cur.skip_value()) return false;
                    }
                    cur.consume(',');
                }
                out.files.push_back(std::move(entry));
                cur.consume(',');
            }
        } else {
            if (!cur.skip_value()) return false;
        }
        cur.consume(',');
    }

    if (out.id.empty() || out.iso_size == 0 || out.iso_sha256.size() != 64 || out.files.empty()) {
        error = "Disc profile is missing required fields.";
        return false;
    }
    return true;
}

bool load_disc_profiles(const std::filesystem::path &profiles_dir,
                        std::vector<DiscProfile> &out,
                        std::string &error) {
    out.clear();
    std::error_code ec;
    if (!std::filesystem::is_directory(profiles_dir, ec) || ec) {
        error = "Disc profiles directory not found: " + profiles_dir.string();
        return false;
    }
    std::vector<std::filesystem::path> json_files;
    for (const auto &entry : std::filesystem::directory_iterator(profiles_dir, ec)) {
        if (ec || !entry.is_regular_file(ec) || ec) continue;
        if (entry.path().extension() == ".json") json_files.push_back(entry.path());
    }
    std::sort(json_files.begin(), json_files.end());
    for (const auto &p : json_files) {
        DiscProfile prof;
        std::string perr;
        if (!load_disc_profile(p, prof, perr)) {
            error = perr;
            return false;
        }
        out.push_back(std::move(prof));
    }
    if (out.empty()) {
        error = "No disc profiles found in " + profiles_dir.string();
        return false;
    }
    return true;
}

DiscStatus inspect_disc_data(const std::filesystem::path &data_dir,
                             const DiscProfile &profile,
                             bool verify_hashes) {
    DiscStatus st{};
    st.matched_id = profile.id;
    st.matched_region = profile.region;
    st.files_expected = profile.files.size();
    const auto disc_dir = data_dir / "disc";
    std::error_code ec;

    for (const auto &f : profile.files) {
        const auto p = disc_dir / std::filesystem::path(f.relative_path);
        if (!std::filesystem::is_regular_file(p, ec)) continue;
        if (std::filesystem::file_size(p, ec) != f.size) continue;
        if (verify_hashes && sha256_file(p) != f.sha256) continue;
        ++st.files_present;
    }
    const std::size_t req_movies = expected_movies_for(profile);
    const std::size_t req_audio = expected_audio_for(profile);
    st.movies_present = count_files_with_ext(data_dir / "movies", ".pmf");
    st.audio_present = count_files_with_ext(data_dir / "audio", ".at3");
    st.ready = (st.files_present == st.files_expected &&
                st.movies_present >= req_movies &&
                st.audio_present >= req_audio);

    const std::string label = format_profile_label(profile);
    if (st.ready) {
        st.summary = label + " ready (" +
                     std::to_string(st.files_present) + " disc files, " +
                     std::to_string(st.movies_present) + " movies, " +
                     std::to_string(st.audio_present) + " ATRAC3 tracks)";
    } else if (st.files_present == 0) {
        st.summary = "No game copy configured yet. Click 'Select ISO...' to import your PSP ISO (" +
                     label + ").";
    } else {
        st.summary = "Incomplete game data (" + std::to_string(st.files_present) + "/" +
                     std::to_string(st.files_expected) + " files, " +
                     std::to_string(st.movies_present) + "/" + std::to_string(req_movies) + " movies, " +
                     std::to_string(st.audio_present) + "/" + std::to_string(req_audio) + " audio). Select your ISO to repair.";
    }
    return st;
}

DiscStatus inspect_installed_disc(const std::filesystem::path &data_dir,
                                  const std::vector<DiscProfile> &profiles,
                                  DiscProfile *matched_profile,
                                  bool verify_hashes) {
    DiscStatus best{};
    if (profiles.empty()) return best;

    const auto disc_dir = data_dir / "disc";
    std::error_code ec;
    // Prefer the profile whose BOOT.BIN matches the extracted disc.
    for (const auto &p : profiles) {
        const auto boot_path = disc_dir / std::filesystem::path(p.boot);
        if (!std::filesystem::is_regular_file(boot_path, ec) || ec) continue;
        const auto boot_sz = std::filesystem::file_size(boot_path, ec);
        if (ec) continue;
        for (const auto &f : p.files) {
            if (f.relative_path == p.boot && f.size == boot_sz) {
                if (!verify_hashes || sha256_file(boot_path) == f.sha256) {
                    if (matched_profile) *matched_profile = p;
                    return inspect_disc_data(data_dir, p, verify_hashes);
                }
            }
        }
    }

    // Fallback: pick whichever profile has the most matching files.
    const DiscProfile *best_prof = &profiles.front();
    best = inspect_disc_data(data_dir, profiles.front(), verify_hashes);
    for (std::size_t i = 1; i < profiles.size(); ++i) {
        DiscStatus st = inspect_disc_data(data_dir, profiles[i], verify_hashes);
        if (st.ready || st.files_present > best.files_present) {
            best = std::move(st);
            best_prof = &profiles[i];
        }
    }
    if (best.files_present == 0) {
        best.matched_id.clear();
        best.matched_region.clear();
        best.summary = "No game copy configured yet. Select your Driver '76 PSP ISO (" +
                       format_supported_list(profiles) + ").";
    } else if (matched_profile) {
        *matched_profile = *best_prof;
    }
    return best;
}

bool extract_iso_to_data(const std::filesystem::path &iso_path,
                         const std::filesystem::path &data_dir,
                         const DiscProfile &profile,
                         const ProgressCallback &progress,
                         std::string &error) {
    std::error_code ec;
    if (!std::filesystem::is_regular_file(iso_path, ec)) {
        error = "Selected ISO file does not exist.";
        return false;
    }
    const auto iso_len = std::filesystem::file_size(iso_path, ec);
    if (iso_len != profile.iso_size) {
        error = "ISO size mismatch. Expected " + std::to_string(profile.iso_size) +
                " bytes (" + format_profile_label(profile) + ").";
        return false;
    }

    if (progress) progress(2, "Verifying ISO SHA-256 (read-only)...");
    const auto actual_sha = sha256_file(iso_path, progress, 2, 33, "Verifying ISO SHA-256...");
    if (actual_sha != profile.iso_sha256) {
        error = "ISO SHA-256 mismatch. Expected Driver '76 " + format_profile_label(profile) + ".";
        return false;
    }
    return extract_verified_iso_to_data(iso_path, data_dir, profile, progress, error);
}

bool extract_iso_to_data_multi(const std::filesystem::path &iso_path,
                               const std::filesystem::path &data_dir,
                               const std::vector<DiscProfile> &profiles,
                               DiscProfile *matched_profile,
                               const ProgressCallback &progress,
                               std::string &error) {
    if (profiles.empty()) {
        error = "No disc profiles are available.";
        return false;
    }
    std::error_code ec;
    if (!std::filesystem::is_regular_file(iso_path, ec)) {
        error = "Selected ISO file does not exist.";
        return false;
    }
    const auto iso_len = std::filesystem::file_size(iso_path, ec);
    std::vector<const DiscProfile *> candidates;
    for (const auto &p : profiles) {
        if (p.iso_size == iso_len) candidates.push_back(&p);
    }
    if (candidates.empty()) {
        error = "Unrecognized ISO size (" + std::to_string(iso_len) +
                " bytes). Supported releases: " + format_supported_list(profiles) + ".";
        return false;
    }

    if (progress) progress(2, "Verifying ISO SHA-256 (read-only)...");
    const auto actual_sha = sha256_file(iso_path, progress, 2, 33, "Verifying ISO SHA-256...");
    const DiscProfile *matched = nullptr;
    for (const DiscProfile *p : candidates) {
        if (p->iso_sha256 == actual_sha) {
            matched = p;
            break;
        }
    }
    if (!matched) {
        error = "ISO SHA-256 mismatch. Supported Driver '76 releases: " +
                format_supported_list(profiles) + ".";
        return false;
    }
    if (matched_profile) *matched_profile = *matched;
    return extract_verified_iso_to_data(iso_path, data_dir, *matched, progress, error);
}

} // namespace d76
