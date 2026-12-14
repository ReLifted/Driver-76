// Several localized movies have identical 2048-byte headers. Only use the
// matching open extent in ALL.PSP, whose virtual LBA is assigned at runtime.
const auto source = [&]() -> std::filesystem::path {
    const auto archive = rt.game_root() / "PSP_GAME/USRDIR/ALL.PSP";
    const auto *file = register_virtual_disc_file(archive);
    if (!file) return {};
    const std::uint64_t base = static_cast<std::uint64_t>(file->start_sector) * 2048u;
    const std::uint64_t size = header.stream_offset + static_cast<std::uint64_t>(header.stream_size);
    std::filesystem::path match;
    for (const auto &[fd, handle] : file_table.virtual_disc_handles) {
        if (handle.length != size || handle.base_offset < base) continue;
        const auto offset = handle.base_offset - base;
        if (offset > file->size || size > file->size - offset) continue;
        const auto path = rt.game_root().parent_path() / "movies" / (std::to_string(offset) + ".pmf");
        std::error_code error;
        if (std::filesystem::file_size(path, error) != size || error) continue;
        std::array<std::uint8_t, 2048> candidate{};
        std::ifstream input(path, std::ios::binary);
        if (!input.read(reinterpret_cast<char *>(candidate.data()), candidate.size()) || candidate != bytes)
            continue;
        if (!match.empty() && match != path) return {};
        match = path;
    }
    return match;
}();
if (source.empty()) {
    std::cerr << "[driver76] Could not match movie to an open ALL.PSP extent\n";
    ctx.set_gpr(2, 0x806101FEu);
    return;
}
