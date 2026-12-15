// Look ahead only within this uninterrupted GE command stream. The renderer
// decides whether its hardware path can consume the whole run.
Driver76Strips strips;
static const bool batch_strips = [] {
    const char *value = std::getenv("DRIVER76_BATCH_STRIPS");
    return !value || std::strcmp(value, "0") != 0;
}();
constexpr auto through_or_indexed = (1u << 23u) | (3u << 11u);
if (batch_strips && prim == 4u && total_count >= 3u && !collect_ge_render_stats &&
    (ge_state.commands[0x12u] & through_or_indexed) == 0u && ge_gpu_backend_graphics_ready()) {
    strips.gather(op, next_pc, kMaximumCommandsPerRun - list.executed_commands,
        [&](std::uint32_t pc, std::uint32_t &word) {
            const auto stall = async_stall ? async_stall->load(std::memory_order_acquire) : list.stall;
            return (stall == 0u || pc != stall) && fetch_ge_command(pc, word);
        });
}
