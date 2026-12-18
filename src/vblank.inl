// Present the latest rendered frame on both explicit VBlank waits and synthetic
// VBlank sub-interrupts. Driver '76 flips in-game frames via its VBlank
// sub-interrupt (#0) and skips sceDisplayWaitVblankStart when the flip ran.
bool present_vblank_frame(psprecomp::Runtime &rt, psprecomp::AllegrexContext &ctx) {
    { const HostSlowSection slow("audio_output_advance"); vcs::audio_output_advance(virtual_time_us); }
    if (vcs::d76_wait_while_unfocused()) {
        vcs::audio_output_advance(virtual_time_us);
        if (display_window_close_requested()) {
            ctx.set_gpr(2, 0u);
            rt.stop("Display window closed by the user");
            return false;
        }
    }
    report_vblank_timing();
    const FramebufferDescription displayed{
        display_state.frame_buffer,
        display_state.width,
        display_state.height,
        display_state.buffer_width,
        display_state.pixel_format,
    };
    capture_frame_if_requested(rt.memory(), displayed);
    dump_ram_if_requested(rt.memory());
    ge_gpu_backend_set_display_framebuffer(display_state.frame_buffer);
    project2dfx_render_frame(
        rt.memory(), ctx.gpr[28], display_vblank_index, display_state.frame_buffer);
    d76_achievements_poll_live(rt);
    fps_overlay_render_frame(display_state.frame_buffer);
    display_window_set_aspect_lock(
        !movie_output_buffers.empty() &&
        movie_output_buffers.count(normalize_ram_address(display_state.frame_buffer)) != 0u);
    const auto perf_present_start = std::chrono::steady_clock::now();
    static std::chrono::steady_clock::time_point perf_prev_start{};
    static std::chrono::steady_clock::time_point perf_prev_end{};
    static std::uint32_t perf_cached_w = 480u;
    static std::uint32_t perf_cached_h = 272u;
    static std::uint32_t perf_res_counter = 0u;
    const std::uint64_t perf_interval_ns =
        (perf_prev_start.time_since_epoch().count() != 0)
            ? static_cast<std::uint64_t>(std::chrono::duration_cast<std::chrono::nanoseconds>(
                  perf_present_start - perf_prev_start).count())
            : 0u;
    const std::uint64_t perf_cpu_draw_ns =
        (perf_prev_end.time_since_epoch().count() != 0 && perf_present_start >= perf_prev_end)
            ? static_cast<std::uint64_t>(std::chrono::duration_cast<std::chrono::nanoseconds>(
                  perf_present_start - perf_prev_end).count())
            : 0u;
    perf_prev_start = perf_present_start;

    const auto present_entry = frame_time_diag_enabled()
        ? perf_present_start : std::chrono::steady_clock::time_point{};
    bool gpu_frame_ready;
    {
        const HostSlowSection slow("finish_color_frame");
        gpu_frame_ready = ge_gpu_backend_finish_color_frame(display_vblank_index);
    }
    const auto perf_after_gpu = std::chrono::steady_clock::now();
    const std::uint64_t perf_gpu_ns = static_cast<std::uint64_t>(
        std::chrono::duration_cast<std::chrono::nanoseconds>(
            perf_after_gpu - perf_present_start).count());
    if (gpu_frame_ready && (perf_cached_w <= 480u || (perf_res_counter++ % 60u) == 0u)) {
        const GeGpuBackendReport gpu = ge_gpu_backend_report();
        if (gpu.offscreen_width != 0u && gpu.offscreen_height != 0u) {
            perf_cached_w = gpu.offscreen_width;
            perf_cached_h = gpu.offscreen_height;
        }
    }
    vcs::d76_perf_record_frame(perf_interval_ns, perf_cpu_draw_ns,
                               gpu_frame_ready ? perf_gpu_ns : 0u,
                               perf_cached_w, perf_cached_h);
    static std::uint64_t vblanks_since_gpu_frame = 0u;
    static bool holding_gpu_frame = false;
    if (gpu_frame_ready) {
        holding_gpu_frame = true;
        vblanks_since_gpu_frame = 0u;
    } else if (holding_gpu_frame && ++vblanks_since_gpu_frame > 4u) {
        holding_gpu_frame = false;
    }
    bool presented_gpu_frame = false;
    if (ge_gpu_backend_presents_directly()) {
        presented_gpu_frame = true;
    } else if ((gpu_frame_ready || holding_gpu_frame) &&
               (ge_gpu_backend_active() || gpu_color_preview_enabled())) {
        const GeGpuBackendReport gpu = ge_gpu_backend_report();
        const std::span<const std::byte> rgba = ge_gpu_backend_game_frame_rgba();
        if (!rgba.empty()) {
            display_window_present_rgba(rgba, gpu.offscreen_width, gpu.offscreen_height);
            ge_gpu_backend_mark_window_presented();
            presented_gpu_frame = true;
        }
    }
    if (!presented_gpu_frame) {
        holding_gpu_frame = false;
        ++software_presents;
        if (gpu_has_presented) ++software_presents_after_gpu;
        display_window_present(rt.memory(), displayed);
    } else if (ge_gpu_backend_presents_directly()) {
        gpu_has_presented = true;
        ++swapchain_presents;
    }
    if (gpu_frame_ready) dump_gpu_internal_frame_if_requested(display_vblank_index);
    if (frame_time_diag_enabled())
        frame_time_stats.present_time += std::chrono::steady_clock::now() - present_entry;
    d76_unlimited_frame_has_gpu = gpu_frame_ready;
    { const HostSlowSection slow("limit_frame_rate"); limit_frame_rate(); }
    perf_prev_end = std::chrono::steady_clock::now();
    if (display_window_close_requested()) {
        ctx.set_gpr(2, 0u);
        rt.stop("Display window closed by the user");
        return false;
    }
    static const std::uint64_t stop_vblank =
        parse_environment_u64("PSPRECOMP_STOP_VBLANK");
    if (stop_vblank != 0u && display_vblank_index >= stop_vblank) {
        ctx.set_gpr(2, 0u);
        rt.stop("VBlank diagnostic stop at " + std::to_string(display_vblank_index));
        return false;
    }
    return true;
}
