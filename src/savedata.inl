    // LIST (11), LISTLOAD (4), LISTSAVE (5), LISTDELETE (6), and DELETE (7):
    // - Filter out empty leftover directories and populate real ScePspDateTime
    //   timestamps in LIST so the game sees the most recent profile cleanly.
    // - Resolve saveNameList (offset 0x60) when saveName (0x4C) is empty or
    //   points to a missing slot, writing the resolved slot back to saveName
    //   so subsequent AUTOSAVE/WRITEDATASECURE calls target the right folder.
    const bool savedata_diag = std::getenv("PSPRECOMP_SAVEDATA_DIAG") != nullptr;
    if (savedata_diag) {
        const std::string diag_game = safe_savedata_component(read_fixed_string(
            runtime.memory(), parameter_address + kSavedataGameNameOffset, 13u));
        const std::string diag_save = safe_savedata_component(read_fixed_string(
            runtime.memory(), parameter_address + kSavedataSaveNameOffset, 20u));
        const std::uint32_t diag_list_ptr = runtime.memory().load32(parameter_address + 0x60u);
        const std::uint32_t diag_focus = runtime.memory().load32(parameter_address + 0x5C8u);
        std::fprintf(stderr, "[savedata-diag] mode=%u game=\"%s\" save=\"%s\" file=\"%s\" list=0x%08x focus=%u root=\"%s\"\n",
                     mode, diag_game.c_str(), diag_save.c_str(), file_name.c_str(),
                     diag_list_ptr, diag_focus, savedata_root(runtime).string().c_str());
    }
    const auto write_psp_datetime = [&](std::uint32_t addr, std::filesystem::file_time_type ft) {
        using namespace std::chrono;
        const auto sys_now = system_clock::now();
        const auto file_now = std::filesystem::file_time_type::clock::now();
        const auto sys_tp = time_point_cast<microseconds>(sys_now + (ft - file_now));
        const std::time_t tt = system_clock::to_time_t(time_point_cast<system_clock::duration>(sys_tp));
        const auto us = duration_cast<microseconds>(sys_tp.time_since_epoch()).count() % 1000000ll;
        std::tm local_tm{};
#ifdef _WIN32
        localtime_s(&local_tm, &tt);
#else
        localtime_r(&tt, &local_tm);
#endif
        runtime.memory().store16(addr + 0u, static_cast<std::uint16_t>(local_tm.tm_year + 1900));
        runtime.memory().store16(addr + 2u, static_cast<std::uint16_t>(local_tm.tm_mon + 1));
        runtime.memory().store16(addr + 4u, static_cast<std::uint16_t>(local_tm.tm_mday));
        runtime.memory().store16(addr + 6u, static_cast<std::uint16_t>(local_tm.tm_hour));
        runtime.memory().store16(addr + 8u, static_cast<std::uint16_t>(local_tm.tm_min));
        runtime.memory().store16(addr + 10u, static_cast<std::uint16_t>(local_tm.tm_sec));
        runtime.memory().store32(addr + 12u, static_cast<std::uint32_t>(us < 0 ? 0 : us));
    };
    if (mode == 11u) {
        const std::uint32_t info = runtime.memory().load32(parameter_address + kSavedataIdListOffset);
        if (info == 0u || !runtime.memory().contains(info, 12u)) return 0x80110328u;
        const std::int32_t max_count = static_cast<std::int32_t>(runtime.memory().load32(info));
        const std::uint32_t entries = runtime.memory().load32(info + 8u);
        if (max_count < 0 || (max_count > 0 && (entries == 0u || !runtime.memory().contains(entries, static_cast<std::size_t>(max_count) * 72u)))) {
            return 0x80110328u;
        }
        const std::string game = safe_savedata_component(read_fixed_string(
            runtime.memory(), parameter_address + kSavedataGameNameOffset, 13u));
        struct ListedSave {
            std::string name;
            std::filesystem::file_time_type mtime{};
            bool has_mtime{false};
        };
        std::vector<ListedSave> found;
        const auto root = savedata_root(runtime);
        std::error_code ec;
        if (std::filesystem::is_directory(root, ec) && !ec) {
            for (const auto &entry : std::filesystem::directory_iterator(root, ec)) {
                if (ec || !entry.is_directory()) continue;
                const std::string dir_name = entry.path().filename().string();
                if (dir_name.size() <= game.size() || !dir_name.starts_with(game)) continue;
                // Require at least one non-empty regular non-temporary file inside the slot.
                bool has_data = false;
                bool has_mtime = false;
                std::filesystem::file_time_type best_mtime{};
                std::error_code fec;
                for (const auto &f : std::filesystem::directory_iterator(entry.path(), fec)) {
                    if (fec || !f.is_regular_file(fec) || fec) continue;
                    if (f.path().extension() == ".tmp") continue;
                    if (f.file_size(fec) == 0u || fec) continue;
                    has_data = true;
                    const auto mt = f.last_write_time(fec);
                    if (!fec && (!has_mtime || mt > best_mtime)) {
                        best_mtime = mt;
                        has_mtime = true;
                    }
                }
                if (!has_data) continue;
                found.push_back(ListedSave{dir_name.substr(game.size()), best_mtime, has_mtime});
            }
        }
        std::sort(found.begin(), found.end(), [](const ListedSave &a, const ListedSave &b) {
            return a.name < b.name;
        });
        if (found.size() > static_cast<std::size_t>(max_count))
            found.resize(static_cast<std::size_t>(max_count));
        for (std::size_t index = 0; index < found.size(); ++index) {
            const std::uint32_t entry = entries + static_cast<std::uint32_t>(index * 72u);
            runtime.memory().zero(entry, 72u);
            runtime.memory().store32(entry, 0x11FFu);
            if (found[index].has_mtime) {
                write_psp_datetime(entry + 4u, found[index].mtime);
                write_psp_datetime(entry + 20u, found[index].mtime);
                write_psp_datetime(entry + 36u, found[index].mtime);
            }
            std::vector<std::uint8_t> bytes(found[index].name.begin(), found[index].name.end());
            if (bytes.size() > 19u) bytes.resize(19u);
            bytes.push_back(0u);
            runtime.memory().copy_in(entry + 52u, bytes);
        }
        runtime.memory().store32(info + 4u, static_cast<std::uint32_t>(found.size()));
        if (savedata_diag) {
            std::fprintf(stderr, "  -> LIST returned %zu save(s)\n", found.size());
        }
        return 0u;
    }
    if (mode == 4u || mode == 5u || mode == 6u || mode == 7u) {
        const std::string game = safe_savedata_component(read_fixed_string(
            runtime.memory(), parameter_address + kSavedataGameNameOffset, 13u));
        const std::string current_save = safe_savedata_component(read_fixed_string(
            runtime.memory(), parameter_address + kSavedataSaveNameOffset, 20u));
        const auto root = savedata_root(runtime);
        std::error_code cur_ec;
        const auto current_path = root / (game + current_save) / file_name;
        const bool current_exists = !current_save.empty() &&
            std::filesystem::is_regular_file(current_path, cur_ec) && !cur_ec &&
            std::filesystem::file_size(current_path, cur_ec) > 0u && !cur_ec;
        const bool need_resolve = (mode == 5u) ? current_save.empty() : !current_exists;
        if (need_resolve) {
            std::vector<std::string> candidates;
            const std::uint32_t list_ptr = runtime.memory().load32(parameter_address + 0x60u);
            if (list_ptr != 0u) {
                for (std::uint32_t i = 0u; i < 64u; ++i) {
                    const std::uint32_t entry_addr = list_ptr + i * 20u;
                    if (!runtime.memory().contains(entry_addr, 20u)) break;
                    const std::string entry = safe_savedata_component(
                        read_fixed_string(runtime.memory(), entry_addr, 20u));
                    if (entry.empty()) break;
                    candidates.push_back(entry);
                }
            }
            if (candidates.empty() && std::filesystem::is_directory(root)) {
                std::error_code ec;
                for (const auto &entry : std::filesystem::directory_iterator(root, ec)) {
                    if (ec || !entry.is_directory()) continue;
                    const std::string dir_name = entry.path().filename().string();
                    if (dir_name.size() > game.size() && dir_name.starts_with(game))
                        candidates.push_back(dir_name.substr(game.size()));
                }
                std::sort(candidates.begin(), candidates.end());
            }
            std::string chosen;
            bool has_best_time = false;
            std::filesystem::file_time_type best_time{};
            const std::uint32_t focus = runtime.memory().load32(parameter_address + 0x5C8u);
            if (mode == 5u && focus == 7u) {
                for (const std::string &cand : candidates) {
                    std::error_code ec;
                    if (!std::filesystem::is_regular_file(root / (game + cand) / file_name, ec)) {
                        chosen = cand;
                        break;
                    }
                }
            }
            if (chosen.empty()) {
                for (const std::string &cand : candidates) {
                    const auto path = root / (game + cand) / file_name;
                    std::error_code ec;
                    if (!std::filesystem::is_regular_file(path, ec) || ec) continue;
                    if (std::filesystem::file_size(path, ec) == 0u || ec) continue;
                    const auto mtime = std::filesystem::last_write_time(path, ec);
                    if (!has_best_time || (!ec && mtime > best_time)) {
                        chosen = cand;
                        if (!ec) { best_time = mtime; has_best_time = true; }
                    }
                }
            }
            if (chosen.empty() && mode == 5u && !candidates.empty())
                chosen = candidates.front();
            if (savedata_diag) {
                std::fprintf(stderr, "  -> resolved saveName=\"%s\" (candidates=%zu)\n",
                             chosen.c_str(), candidates.size());
            }
            if (!chosen.empty()) {
                runtime.memory().zero(parameter_address + kSavedataSaveNameOffset, 20u);
                std::vector<std::uint8_t> bytes(chosen.begin(), chosen.end());
                if (bytes.size() > 19u) bytes.resize(19u);
                bytes.push_back(0u);
                runtime.memory().copy_in(parameter_address + kSavedataSaveNameOffset, bytes);
            } else if (mode == 4u) {
                return 0x80110307u;
            } else if (mode == 6u || mode == 7u) {
                return 0x80110347u;
            }
        }
    }