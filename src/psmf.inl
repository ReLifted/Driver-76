// These are the six scePsmf calls imported by DriverPSP. Its movies have a
// single AVC stream and optionally one ATRAC stream, both on channel zero.
{
    constexpr std::uint32_t uninitialized = 0x80615001u, invalid_id = 0x80615100u;
    constexpr std::uint32_t bad_movie = 0x80615501u, bad_address = 0x800200D3u;
    struct MovieInfo {
        std::uint32_t width, height, channels, frequency;
        bool matches(std::uint32_t type) const {
            return type == 0u || ((type == 1u || type == 15u) && channels);
        }
    };
    // Keep metadata alive if the guest reuses its read buffer or copies a handle.
    auto movies = std::make_shared<std::unordered_map<std::uint32_t, MovieInfo>>();
    runtime.register_hle("scePsmf", 0xC22C8327u, // scePsmfSetPsmf
        [movies](psprecomp::Runtime &rt, psprecomp::AllegrexContext &ctx) {
            auto &mem = rt.memory();
            const auto out = ctx.gpr[4], addr = ctx.gpr[5];
            std::array<std::uint8_t, 2048> bytes{};
            if (!mem.contains(out, 32u) || !mem.contains(addr, bytes.size())) {
                ctx.set_gpr(2, bad_address);
                return;
            }
            mem.copy_out(addr, bytes);
            ParsedPsmfHeader header{};
            const auto count = (bytes[0x80] << 8) | bytes[0x81];
            if (!parse_psmf_header(bytes, header) || header.stream_offset != bytes.size() ||
                !header.stream_size || !header.width || !header.height ||
                (count != 1 && count != 2) || bytes[0x82] != 0xE0 ||
                (count == 2 && (bytes[0x92] != 0xBD || bytes[0x93] || !bytes[0xA0]))) {
                ctx.set_gpr(2, bad_movie);
                return;
            }
            (*movies)[addr] = {header.width, header.height, count == 2 ? bytes[0xA0] : 0u,
                               count == 2 ? bytes[0xA1] : 0u};
            mem.zero(out, 32u);
            mem.store32(out, header.raw_version);
            mem.store32(out + 4u, 2048u);
            mem.store32(out + 8u, addr);
            mem.store32(out + 12u, header.stream_size);
            mem.store32(out + 16u, header.stream_offset);
            set_success(ctx);
        });
    const auto query = [movies](auto operation) {
        return [movies, operation](psprecomp::Runtime &rt, psprecomp::AllegrexContext &ctx) {
            auto &mem = rt.memory();
            const auto handle = ctx.gpr[4];
            const auto it = mem.contains(handle, 32u) ? movies->find(mem.load32(handle + 8u)) : movies->end();
            if (it == movies->end()) {
                ctx.set_gpr(2, uninitialized);
                return;
            }
            ctx.set_gpr(2, operation(it->second, mem, handle, ctx.gpr[5], ctx.gpr[6]));
        };
    };
    // scePsmfGetNumberOfStreams
    runtime.register_hle("scePsmf", 0xEAED89CDu, query(
        [](const MovieInfo &info, auto &, auto, auto, auto) { return info.channels ? 2u : 1u; }));
    // scePsmfGetNumberOfSpecificStreams
    runtime.register_hle("scePsmf", 0x68D42328u, query(
        [](const MovieInfo &info, auto &, auto, auto type, auto) { return info.matches(type) ? 1u : 0u; }));
    // scePsmfSpecifyStreamWithStreamType
    runtime.register_hle("scePsmf", 0x1E6D9013u, query(
        [](const MovieInfo &info, auto &mem, auto handle, auto type, auto channel) {
            const auto index = info.matches(type) && channel == 0u ? (type == 0u ? 0u : 1u) : invalid_id;
            mem.store32(handle + 20u, index);
            return 0u;
        }));
    const auto stream_info = [](std::uint32_t stream) {
        return [stream](const MovieInfo &info, auto &mem, auto handle, auto out, auto) {
            const auto index = mem.load32(handle + 20u);
            if (index > 1u) return uninitialized;
            if (index != stream || !info.matches(stream)) return invalid_id;
            if (!mem.contains(out, 8u)) return bad_address;
            mem.store32(out, stream ? info.channels : info.width);
            mem.store32(out + 4u, stream ? info.frequency : info.height);
            return 0u;
        };
    };
    runtime.register_hle("scePsmf", 0x0BA514E5u, query(stream_info(0u))); // Video
    runtime.register_hle("scePsmf", 0xA83F7113u, query(stream_info(1u))); // Audio
}
