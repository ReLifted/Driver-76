// Driver uses the 52-byte SceUtilityOskData layout. Supply a UTF-16 profile
// name without requiring the PSP software keyboard in a headless run.
[](psprecomp::Runtime &rt, std::uint32_t params) {
    auto &mem = rt.memory();
    if (!mem.contains(params, 0x40u)) return;
    const auto field = mem.load32(params + 0x34u);
    if (mem.load32(params + 0x30u) != 1u || !mem.contains(field, 0x34u)) {
        mem.store32(params + kUtilityCommonResultOffset, 0x80110004u);
        return;
    }
    const auto capacity = mem.load32(field + 0x24u);
    const auto output = mem.load32(field + 0x28u);
    const auto limit = mem.load32(field + 0x30u);
    const auto *configured = _wgetenv(L"DRIVER76_PROFILE_NAME");
    const std::wstring_view name = configured && *configured ? configured : L"Jugador";
    if (std::getenv("PSPRECOMP_IO_DIAG"))
        std::cerr << "[driver76] OSK capacity=" << capacity << " limit=" << limit << "\n";
    if (capacity < 2u || capacity > 1024u || !mem.contains(output, capacity * 2u)) {
        mem.store32(params + kUtilityCommonResultOffset, 0x80110004u);
        return;
    }
    const auto max_chars = std::min(capacity - 1u, limit ? limit : capacity - 1u);
    const auto length = static_cast<std::uint32_t>(std::min<std::size_t>(name.size(), max_chars));
    for (std::uint32_t i = 0u; i < length; ++i)
        mem.store16(output + i * 2u, name[i]);
    mem.store16(output + length * 2u, 0u);
    mem.store32(field + 0x2Cu, 2u); // PSP_UTILITY_OSK_RESULT_CHANGED
    mem.store32(params + kUtilityCommonResultOffset, 0u);
    mem.store32(params + 0x38u, 0u);
}
