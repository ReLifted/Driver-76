const std::uint32_t output = ctx.gpr[8];
const std::uint32_t output_length = ctx.gpr[9];
if ((device == "ms0:" || device == "fatms0:") && command == 0x02425818u) {
    auto &mem = rt.memory();
    if (input_length < 4u || !mem.contains(input, 4u) || !mem.contains(mem.load32(input), 20u)) {
        ctx.set_gpr(2, 0x80010016u);
        return;
    }
    // The guest computes byte counts with signed 32-bit arithmetic. Model a
    // 1 GiB stick, limited by the actual available space on the save volume.
    const auto root = savedata_root(rt);
    std::error_code error;
    std::filesystem::create_directories(root, error);
    if (error) { ctx.set_gpr(2, 0x80010005u); return; }
    const auto space = std::filesystem::space(root, error);
    if (error) { ctx.set_gpr(2, 0x80010005u); return; }
    constexpr std::uint32_t sector = 512u, sectors_per_cluster = 64u;
    constexpr std::uint32_t cluster = sector * sectors_per_cluster;
    constexpr std::uint32_t capacity = (1u << 30) / cluster;
    const auto used = (directory_size_bytes(root) + cluster - 1) / cluster;
    const auto free = static_cast<std::uint32_t>(std::min<std::uint64_t>(
        used < capacity ? capacity - used : 0u, space.available / cluster));
    const auto info = mem.load32(input);
    mem.store32(info, capacity);
    mem.store32(info + 4u, free);
    mem.store32(info + 8u, capacity);
    mem.store32(info + 12u, sector);
    mem.store32(info + 16u, sectors_per_cluster);
    if (std::getenv("PSPRECOMP_IO_DIAG"))
        std::cerr << "[driver76] Memory Stick available KiB=" << free * (cluster / 1024u) << "\n";
    set_success(ctx);
    return;
}
