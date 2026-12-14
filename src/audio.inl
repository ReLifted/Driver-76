state.source_path = identify_atrac_source(header_bytes, parsed);
if (state.source_path.empty()) {
    const auto audio_dir = rt.game_root().parent_path() / "audio";
    const std::size_t prefix_len = std::min<std::size_t>(header_bytes.size(), 4096u);
    auto matches_prefix = [&](const std::filesystem::path &path) -> bool {
        std::error_code error;
        if (std::filesystem::file_size(path, error) != parsed.file_size || error) return false;
        std::vector<std::uint8_t> candidate(prefix_len);
        std::ifstream input(path, std::ios::binary);
        return input.read(reinterpret_cast<char *>(candidate.data()),
                          static_cast<std::streamsize>(candidate.size()))
            && std::equal(candidate.begin(), candidate.end(), header_bytes.begin());
    };
    const auto archive = rt.game_root() / "PSP_GAME/USRDIR/ALL.PSP";
    if (const auto *file = register_virtual_disc_file(archive)) {
        const std::uint64_t base = static_cast<std::uint64_t>(file->start_sector) * 2048u;
        for (const auto &[fd, handle] : file_table.virtual_disc_handles) {
            if (handle.length != parsed.file_size || handle.base_offset < base) continue;
            const auto offset = handle.base_offset - base;
            if (offset > file->size || parsed.file_size > file->size - offset) continue;
            const auto path = audio_dir / (std::to_string(offset) + ".at3");
            if (matches_prefix(path)) {
                state.source_path = path;
                break;
            }
        }
    }
    if (state.source_path.empty()) {
        std::error_code error;
        for (const auto &entry : std::filesystem::directory_iterator(audio_dir, error)) {
            if (error || !entry.is_regular_file()) continue;
            if (entry.path().extension() == ".at3" && matches_prefix(entry.path())) {
                state.source_path = entry.path();
                break;
            }
        }
    }
}
