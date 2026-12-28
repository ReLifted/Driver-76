# Extend the pinned generic host without modifying the dependency checkout.
# The module table and guest clock are private to the host translation unit.
function(driver76_profile)
    if(NOT TARGET PSPNative)
        message(FATAL_ERROR "PSPRecomp did not create its generic host")
    endif()
    set(original "${CMAKE_SOURCE_DIR}/host/vcs_profile.cpp")
    set(src "${CMAKE_CURRENT_FUNCTION_LIST_DIR}/../src")
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${original}"
        "${src}/driver76.inl" "${src}/psmf.inl" "${src}/movies.inl" "${src}/audio.inl"
        "${src}/profile_name.inl" "${src}/vblank.inl" "${src}/savedata.inl"
        "${src}/sim_controls_patch.inl" "${src}/achievements.hpp" "${src}/achievements_runtime.inl")
    file(READ "${original}" host)
    file(READ "${src}/driver76.inl" driver)
    file(READ "${src}/psmf.inl" psmf)
    file(READ "${src}/sim_controls_patch.inl" sim_controls_patch)
    file(READ "${src}/achievements_runtime.inl" achievements_runtime)
    string(REPLACE "#include \"vcs_camera_input.hpp\""
        "#include \"vcs_camera_input.hpp\"\n#include \"vcs_fps_overlay.hpp\"\n#include \"vcs_runtime_log.hpp\"\n#include \"${src}/achievements.hpp\"\nnamespace vcs { void d76_note_savedata_activity() noexcept; bool d76_wait_while_unfocused() noexcept; void d76_perf_record_frame(std::uint64_t, std::uint64_t, std::uint64_t, std::uint32_t, std::uint32_t) noexcept; }"
        host "${host}")
    set(anchor "static const auto tick_now = current_tick;")
    string(FIND "${host}" "${anchor}" pos)
    if(pos EQUAL -1)
        message(FATAL_ERROR "Unexpected PSPRecomp host version")
    endif()
    string(REPLACE "${anchor}" "${anchor}\n${driver}\n${psmf}" host "${host}")
    set(io_virt_anchor "const std::size_t read = read_virtual_disc(\n                    virtual_handle->second,\n                    std::span<std::uint8_t>(guest_destination, static_cast<std::size_t>(size)));")
    set(io_file_anchor "const auto read = static_cast<std::size_t>(it->second.gcount());")
    string(FIND "${host}" "${io_virt_anchor}" iov_pos)
    string(FIND "${host}" "${io_file_anchor}" iof_pos)
    if(iov_pos EQUAL -1 OR iof_pos EQUAL -1)
        message(FATAL_ERROR "Cannot find sceIoRead hooks in PSPRecomp host")
    endif()
    string(REPLACE "${io_virt_anchor}"
        "${io_virt_anchor}\n                d76_patch_sim_controls_if_present(guest_destination, read);"
        host "${host}")
    string(REPLACE "${io_file_anchor}"
        "${io_file_anchor}\n            d76_patch_sim_controls_if_present(guest_destination, read);"
        host "${host}")
    set(movie "const auto source = identify_pmf_source(bytes, header);")
    string(FIND "${host}" "${movie}" pos)
    if(pos EQUAL -1)
        message(FATAL_ERROR "Cannot find the PSPRecomp movie handler")
    endif()
    file(READ "${src}/movies.inl" movies)
    string(REPLACE "${movie}" "${movies}" host "${host}")
    set(audio "state.source_path = identify_atrac_source(header_bytes, parsed);")
    string(FIND "${host}" "${audio}" pos)
    if(pos EQUAL -1)
        message(FATAL_ERROR "Cannot find the PSPRecomp ATRAC3 handler")
    endif()
    file(READ "${src}/audio.inl" audio_match)
    string(REPLACE "${audio}" "${audio_match}" host "${host}")
    # Keep the host's dialog state machine and replace its field layout.
    set(osk "0x4B85C861u, 0xF3F76017u, complete_osk);")
    string(FIND "${host}" "${osk}" pos)
    if(pos EQUAL -1)
        message(FATAL_ERROR "Cannot find the PSPRecomp on-screen keyboard")
    endif()
    file(READ "${src}/profile_name.inl" name_input)
    string(REPLACE "${osk}" "0x4B85C861u, 0xF3F76017u, ${name_input});" host "${host}")
    # sceIoReadAsync invokes sceIoRead with a *copy* of the CPU registers.
    # Switching guest threads there discards the resumed state with that copy,
    # leaving a pending read forever on the first resource in ALL.PSP.
    set(worker "const std::int32_t worker_uid = thread_table.current_uid;")
    string(FIND "${host}" "${worker}" pos)
    if(pos EQUAL -1)
        message(FATAL_ERROR "Cannot find the PSPRecomp I/O handoff")
    endif()
    string(REPLACE "${worker}"
        "if (&ctx != &runtime.cpu()) { ctx.set_gpr(2, return_value); return false; }\n    ${worker}"
        host "${host}")
    # This title passes the 5th and 6th sceIoDevctl arguments in t0/t1.
    set(start "const std::uint32_t output = rt.memory().contains(ctx.gpr[29] + 16u, 8u)")
    set(end "// Register a memory-stick insert/eject callback")
    string(FIND "${host}" "${start}" first)
    string(FIND "${host}" "${end}" last)
    if(first EQUAL -1 OR last LESS_EQUAL first)
        message(FATAL_ERROR "Cannot find the PSPRecomp devctl handler")
    endif()
    string(SUBSTRING "${host}" 0 ${first} before)
    string(SUBSTRING "${host}" ${last} -1 after)
    set(stick "${CMAKE_CURRENT_FUNCTION_LIST_DIR}/../src/memory_stick.inl")
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${stick}")
    file(READ "${stick}" devctl)
    set(host "${before}${devctl}\n${after}")
    if(NOT DEFINED DRIVER76_DISC_ID OR DRIVER76_DISC_ID STREQUAL "")
        set(DRIVER76_DISC_ID "ULES00740")
    endif()
    if(NOT DRIVER76_DISC_ID STREQUAL "ULES00740" AND NOT DRIVER76_DISC_ID STREQUAL "ULUS10235")
        message(FATAL_ERROR "Unsupported DRIVER76_DISC_ID: ${DRIVER76_DISC_ID} (expected ULES00740 or ULUS10235)")
    endif()
    target_compile_definitions(PSPNative PRIVATE "DRIVER76_EDITION_${DRIVER76_DISC_ID}=1")

    if(DRIVER76_DISC_ID STREQUAL "ULUS10235")
        set(d76_lang_switch "case 8u: {\n                    const char *lang = std::getenv(\"DRIVER76_LANGUAGE\");\n                    value = 1u;\n                    if (lang) {\n                        if (std::strcmp(lang, \"fr\") == 0) value = 2u;\n                        else if (std::strcmp(lang, \"es\") == 0) value = 3u;\n                    }\n                    break;\n                }")
    else()
        set(d76_lang_switch "case 8u: {\n                    const char *lang = std::getenv(\"DRIVER76_LANGUAGE\");\n                    value = 1u;\n                    if (lang) {\n                        if (std::strcmp(lang, \"fr\") == 0) value = 2u;\n                        else if (std::strcmp(lang, \"es\") == 0) value = 3u;\n                        else if (std::strcmp(lang, \"de\") == 0) value = 4u;\n                        else if (std::strcmp(lang, \"it\") == 0) value = 5u;\n                    }\n                    break;\n                }")
    endif()
    string(REPLACE "case 8u: value = 1u; break;                     // language: English"
                   "${d76_lang_switch}" host "${host}")
    # PSPRecomp only dispatches VBlank sub-interrupt #15 (GTA VCS) and only
    # presents inside sceDisplayWaitVblankStart. Driver '76 flips in-game frames
    # via VBlank sub-interrupt #0 and skips WaitVblankStart when the flip ran.
    set(vblank_key "const auto interrupt = sub_interrupts.find(sub_interrupt_key(30u, 15u));")
    string(FIND "${host}" "${vblank_key}" pos)
    if(pos EQUAL -1)
        message(FATAL_ERROR "Cannot find the PSPRecomp VBlank sub-interrupt lookup")
    endif()
    set(vblank_helper "std::uint64_t sub_interrupt_key(std::uint32_t interrupt_number, std::uint32_t sub_number) {")
    string(FIND "${host}" "${vblank_helper}" pos)
    if(pos EQUAL -1)
        message(FATAL_ERROR "Cannot find sub_interrupt_key in PSPRecomp host")
    endif()
    string(REPLACE "${vblank_helper}"
        "bool present_vblank_frame(psprecomp::Runtime &rt, psprecomp::AllegrexContext &ctx);\nauto find_enabled_vblank_subintr() {\n    auto best = sub_interrupts.end();\n    for (auto it = sub_interrupts.begin(); it != sub_interrupts.end(); ++it) {\n        if ((it->first >> 32u) == 30u && it->second.enabled && it->second.handler != 0u) {\n            if (best == sub_interrupts.end() || it->first < best->first) best = it;\n        }\n    }\n    return best;\n}\n${vblank_helper}"
        host "${host}")
    string(REPLACE "${vblank_key}" "const auto interrupt = find_enabled_vblank_subintr();" host "${host}")
    string(REPLACE "ctx.set_gpr(4, 15u);" "ctx.set_gpr(4, static_cast<std::uint32_t>(interrupt->first));" host "${host}")
    string(REPLACE "handler.set_gpr(4, 15u);" "handler.set_gpr(4, static_cast<std::uint32_t>(interrupt->first));" host "${host}")
    set(synth_sig "bool fire_synthetic_vblank(psprecomp::AllegrexContext &ctx) {")
    set(synth_call "if (fire_synthetic_vblank(ctx)) return true;")
    set(synth_inc "next_synthetic_vblank_us = (virtual_time_us / period + 1u) * period;\n    ++display_vblank_index;")
    set(synth_push "async_return_frames[thread_table.current_uid].push_back(\n        AsyncReturnFrame{AsyncReturnKind::SubInterrupt, make_wait_context(ctx)});")
    set(delay_end "    if (!activate_next_thread(ctx, \"delay\")) {\n        runtime.stop(\"PSP scheduler deadlock while delaying thread\");\n        return false;\n    }\n    return true;")
    foreach(needle IN ITEMS "${synth_sig}" "${synth_call}" "${synth_inc}" "${synth_push}" "${delay_end}")
        string(FIND "${host}" "${needle}" pos)
        if(pos EQUAL -1)
            message(FATAL_ERROR "Cannot find synthetic VBlank hook in PSPRecomp host: ${needle}")
        endif()
    endforeach()
    string(REPLACE "${synth_sig}" "bool fire_synthetic_vblank(psprecomp::Runtime &rt, psprecomp::AllegrexContext &ctx, bool ctx_is_resumed = false) {" host "${host}")
    string(REPLACE "${synth_push}" "async_return_frames[thread_table.current_uid].push_back(\n        AsyncReturnFrame{AsyncReturnKind::SubInterrupt, ctx_is_resumed ? ctx : make_wait_context(ctx)});" host "${host}")
    # Do not abort delay_current_thread when a synthetic VBlank is due: put the
    # calling thread into Delayed state first so blocking audio/sleep calls keep
    # their exact return value and wake time, then fire VBlank on the active thread.
    string(REPLACE "    ${synth_call}\n" "" host "${host}")
    string(REPLACE "${delay_end}" "    if (!activate_next_thread(ctx, \"delay\")) {\n        runtime.stop(\"PSP scheduler deadlock while delaying thread\");\n        return false;\n    }\n    (void)fire_synthetic_vblank(runtime, ctx, true);\n    return true;" host "${host}")
    # As in the explicit wait path, finish outstanding GE work before reading
    # its counters or submitting the frame when the optional worker is active.
    string(REPLACE "${synth_inc}" "if (!ge_async_wait_idle(rt)) return true;\n    ${synth_inc}\n    if (!present_vblank_frame(rt, ctx)) return true;" host "${host}")
    # Keep the audio mixer's virtual clock current before submitting future-scheduled buffers.
    string(REPLACE "vcs::audio_output_submit(pcm, state.sample_count, channels == 2u, left, right,"
                   "vcs::audio_output_advance(virtual_time_us);\n            vcs::audio_output_submit(pcm, state.sample_count, channels == 2u, left, right," host "${host}")
    string(REPLACE "vcs::audio_output_submit(pcm, state.sample_count, true,"
                   "vcs::audio_output_advance(virtual_time_us);\n                vcs::audio_output_submit(pcm, state.sample_count, true," host "${host}")
    # Keep audio channels sample-contiguous across small virtual_time_us catch-up
    # leaps (up to 40 ms, inside the host mixer's 46.4 ms safety window) instead of
    # punching silence gaps and timeline resync clicks whenever a heavy frame misses
    # 60 Hz VSync. Only re-anchor when the channel genuinely stopped/drained >40 ms.
    set(aqb_anchor "    if (!channel.queue_active || start < virtual_time_us) {")
    string(FIND "${host}" "${aqb_anchor}" aqb_pos)
    if(aqb_pos EQUAL -1)
        message(FATAL_ERROR "Cannot find audio_queue_buffer re-anchor check in PSPRecomp host")
    endif()
    string(REPLACE "${aqb_anchor}"
        "    constexpr std::uint64_t kMaxSeamlessSlipUs = 40000u;\n    if (!channel.queue_active || start + kMaxSeamlessSlipUs < virtual_time_us) {"
        host "${host}")
    # Driver's city frames usually arrive via sub-interrupt #0. Account for
    # them in the same timing counters as explicit waits, once per VBlank.
    set(present_start "{ const HostSlowSection slow(\"audio_output_advance\"); vcs::audio_output_advance(virtual_time_us); }")
    string(FIND "${host}" "report_realtime_speed_if_requested();" diag_first)
    string(FIND "${host}" "const FramebufferDescription displayed{" diag_end)
    set(present_end "const std::uint64_t period = virtual_vblank_period_us();\n        const std::uint32_t delay")
    string(FIND "${host}" "${present_start}" pfirst)
    string(FIND "${host}" "${present_end}" plast)
    if(pfirst EQUAL -1 OR diag_first LESS_EQUAL pfirst OR diag_end LESS_EQUAL diag_first OR plast LESS_EQUAL diag_end)
        message(FATAL_ERROR "Cannot find VBlank presentation block in PSPRecomp host")
    endif()
    math(EXPR diag_len "${diag_end} - ${diag_first}")
    string(SUBSTRING "${host}" ${diag_first} ${diag_len} vblank_diagnostics)
    string(SUBSTRING "${host}" 0 ${pfirst} pbefore)
    string(SUBSTRING "${host}" ${plast} -1 pafter)
    set(host "${pbefore}if (!present_vblank_frame(rt, ctx)) return;\n        ${pafter}")
    set(present_anchor "bool execute_ge_list(psprecomp::Runtime &runtime, GeListRecord &list,")
    string(FIND "${host}" "${present_anchor}" pos)
    if(pos EQUAL -1)
        message(FATAL_ERROR "Cannot find execute_ge_list in PSPRecomp host")
    endif()
    file(READ "${src}/vblank.inl" vblank_present)
    string(REPLACE "${present_anchor}" "${sim_controls_patch}\n\nvoid report_vblank_timing() {\n    ${vblank_diagnostics}}\n\n${vblank_present}\n${present_anchor}" host "${host}")
    # Recover cleanly from transient invalid GE PC / malformed chunk errors instead
    # of permanently freezing the display window during extended gameplay.
    # Also guard ge_async_worker_main against any uncaught C++ exception (which
    # would otherwise invoke std::terminate() and vanish silently) and keep
    # ge_list_table.queue bounded when list IDs are recycled.
    set(ge_async_exec_anchor "        std::vector<GuestCallbackInvocation> callbacks;\n        const bool ok = execute_ge_list(*runtime, local, callbacks, task.stall.get());")
    set(ge_queue_push_anchor "            auto [found, inserted] = ge_list_table.lists.insert_or_assign(guest_id, std::move(record));\n            (void)inserted;\n            if (head)\n                ge_list_table.queue.insert(ge_list_table.queue.begin(), guest_id);\n            else\n                ge_list_table.queue.push_back(guest_id);")
    foreach(needle IN ITEMS "${ge_async_exec_anchor}" "${ge_queue_push_anchor}")
        string(FIND "${host}" "${needle}" gapos)
        if(gapos EQUAL -1)
            message(FATAL_ERROR "Cannot find GE async guard anchor in vcs_profile.cpp: ${needle}")
        endif()
    endforeach()
    string(REPLACE "GeState ge_state{};"
                   "GeState ge_state{};\nGeState d76_clean_ge_state{};\nbool d76_has_clean_ge_state{};" host "${host}")
    string(REPLACE "    ge_state = GeState{};"
                   "    ge_state = GeState{};\n    d76_has_clean_ge_state = false;" host "${host}")
    string(REPLACE "${ge_async_exec_anchor}" [=[        std::vector<GuestCallbackInvocation> callbacks;
        bool ok = false;
        for (;;) {
            const std::uint64_t d76_async_entry_cmds = local.executed_commands;
            const GeState d76_async_entry_ge_state = ge_state;
            try {
                ok = execute_ge_list(*runtime, local, callbacks, task.stall.get());
            } catch (const std::exception &e) {
                vcs::runtime_log_error("ge-async-exception", e.what());
                static const bool d76_strict_ge_async = std::getenv("PSPRECOMP_STRICT_GE") != nullptr;
                if (d76_strict_ge_async) {
                    ge_async_record_fatal(std::string("GE async exception: ") + e.what());
                    local.state = GeListState::Error;
                    ok = false;
                } else {
                    ge_state = (d76_async_entry_cmds != 0u && d76_has_clean_ge_state)
                        ? d76_clean_ge_state : d76_async_entry_ge_state;
                    ++ge_draw_state_revision;
                    ++ge_lighting_state_revision;
                    ++ge_camera_state_revision;
                    local.stack.clear();
                    local.state = GeListState::Completed;
                    restore_ge_list_context(local);
                    (void)append_ge_callback(local, false, local.callback_token, local.pc, callbacks);
                    ok = true;
                }
            } catch (...) {
                vcs::runtime_log_error("ge-async-exception", "unknown non-std exception on GE worker thread");
                ge_state = (d76_async_entry_cmds != 0u && d76_has_clean_ge_state)
                    ? d76_clean_ge_state : d76_async_entry_ge_state;
                ++ge_draw_state_revision;
                ++ge_lighting_state_revision;
                ++ge_camera_state_revision;
                local.stack.clear();
                local.state = GeListState::Completed;
                restore_ge_list_context(local);
                (void)append_ge_callback(local, false, local.callback_token, local.pc, callbacks);
                ok = true;
            }
            if (ok && local.state == GeListState::Stalled && task.stall) {
                const std::uint32_t latest_stall = task.stall->load(std::memory_order_acquire);
                if (latest_stall != local.stall && latest_stall != local.pc) {
                    local.stall = latest_stall;
                    continue;
                }
            }
            break;
        }]=] host "${host}")
    string(REPLACE "${ge_queue_push_anchor}" [=[            auto [found, inserted] = ge_list_table.lists.insert_or_assign(guest_id, std::move(record));
            (void)inserted;
            ge_list_table.queue.erase(
                std::remove(ge_list_table.queue.begin(), ge_list_table.queue.end(), guest_id),
                ge_list_table.queue.end());
            if (head)
                ge_list_table.queue.insert(ge_list_table.queue.begin(), guest_id);
            else
                ge_list_table.queue.push_back(guest_id);]=] host "${host}")
    set(ge_loop_start "    list.state = GeListState::Running;\n    while (list.executed_commands < kMaximumCommandsPerRun) {")
    set(ge_bad_pc "        if ((list.pc & 3u) != 0u || !fetch_ge_command(list.pc, op)) {\n            list.state = GeListState::Error;\n            ge_execution_stop(runtime, \"GE display list PC is invalid: \" + psprecomp::hex32(list.pc));\n            return false;\n        }")
    set(ge_bad_rast "                list.state = GeListState::Error;\n                ge_execution_stop(runtime, \"GE rasterizer failed at \" + psprecomp::hex32(op_pc) + \": \" + render_error);\n                return false;")
    set(ge_bad_bbox "                list.state = GeListState::Error;\n                ge_execution_stop(runtime, \"GE BBOX failed at \" + psprecomp::hex32(op_pc) + \": \" + bbox_error);\n                return false;")
    set(ge_call_ovf "                list.state = GeListState::Error;\n                ge_execution_stop(runtime, \"GE display-list CALL stack overflow at \" + psprecomp::hex32(op_pc));\n                return false;")
    set(ge_ret_empty "                list.state = GeListState::Error;\n                ge_execution_stop(runtime, \"GE display-list RET with empty stack at \" + psprecomp::hex32(op_pc));\n                return false;")
    set(ge_sig_call_ovf "                        list.state = GeListState::Error;\n                        ge_execution_stop(runtime, \"GE SIGNAL CALL stack overflow at \" + psprecomp::hex32(op_pc));\n                        return false;")
    set(ge_sig_ret_empty "                        list.state = GeListState::Error;\n                        ge_execution_stop(runtime, \"GE SIGNAL RET with empty stack at \" + psprecomp::hex32(op_pc));\n                        return false;")
    set(ge_sig_bad "                    list.state = GeListState::Error;\n                    ge_execution_stop(runtime, \"Unsupported GE SIGNAL behavior \" + std::to_string(behavior) +\n                                 \" at \" + psprecomp::hex32(op_pc));\n                    return false;")
    set(ge_finish_ok "                list.pc = next_pc;\n                log_ge_histogram(list);\n                return true;")
    set(ge_cmd_limit "    list.state = GeListState::Error;\n    ge_execution_stop(runtime, \"GE display list exceeded the command safety limit at \" + psprecomp::hex32(list.pc));\n    return false;")
    set(ge_step_end "        list.pc = next_pc;\n    }")
    foreach(needle IN ITEMS "${ge_loop_start}" "${ge_bad_pc}" "${ge_bad_rast}" "${ge_bad_bbox}"
            "${ge_call_ovf}" "${ge_ret_empty}" "${ge_sig_call_ovf}" "${ge_sig_ret_empty}"
            "${ge_sig_bad}" "${ge_finish_ok}" "${ge_cmd_limit}" "${ge_step_end}")
        string(FIND "${host}" "${needle}" gpos)
        if(gpos EQUAL -1)
            message(FATAL_ERROR "Cannot find GE recovery anchor in vcs_profile.cpp: ${needle}")
        endif()
    endforeach()
    string(REPLACE "${ge_loop_start}" [=[    static const bool d76_strict_ge = std::getenv("PSPRECOMP_STRICT_GE") != nullptr;
    static std::uint32_t d76_ge_recover_logs = 0u;
    static std::uint32_t d76_ge_consecutive_aborts = 0u;
    const std::uint64_t d76_entry_cmds = list.executed_commands;
    const GeState d76_entry_ge_state = ge_state;
    std::uint32_t d76_prev_pc = 0u;
    std::uint32_t d76_prev_op = 0u;
    std::uint32_t d76_prev_base = 0u;
    std::uint32_t d76_prev_offset = 0u;
    std::uint32_t d76_list_errors = 0u;
    auto d76_abort_corrupted_list = [&](const std::string &reason) -> bool {
        if (d76_ge_recover_logs < 64u) {
            ++d76_ge_recover_logs;
            char msg[320]{};
            std::snprintf(msg, sizeof(msg),
                "%s pc=0x%08x prev_pc=0x%08x prev_op=0x%08x base=0x%08x off=0x%08x start=0x%08x stack=%zu cmds=%llu",
                reason.c_str(), list.pc, d76_prev_pc, d76_prev_op, d76_prev_base, d76_prev_offset,
                list.start_pc, list.stack.size(), static_cast<unsigned long long>(list.executed_commands));
            vcs::runtime_log_error("ge-recover", msg);
        }
        if (!d76_strict_ge && ++d76_ge_consecutive_aborts < 64u) {
            // Restore the full GE register file and transform state from the
            // last clean list boundary so garbage commands executed before the
            // invalid PC (e.g. MINZ/MAXZ 0xD6/0xD7, FFACE 0x9B, stencil, masks,
            // or matrices) cannot permanently poison subsequent frames.
            ge_state = (d76_entry_cmds != 0u && d76_has_clean_ge_state)
                ? d76_clean_ge_state : d76_entry_ge_state;
            ++ge_draw_state_revision;
            ++ge_lighting_state_revision;
            ++ge_camera_state_revision;
            list.stack.clear();
            list.state = GeListState::Completed;
            restore_ge_list_context(list);
            (void)append_ge_callback(list, false, list.callback_token, list.pc, callbacks);
            log_ge_histogram(list);
            return true;
        }
        list.state = GeListState::Error;
        ge_execution_stop(runtime, reason + " at " + psprecomp::hex32(list.pc));
        return false;
    };
    list.state = GeListState::Running;
    while (list.executed_commands < kMaximumCommandsPerRun) {]=] host "${host}")
    string(REPLACE "${ge_bad_pc}" [=[        if ((list.pc & 3u) != 0u || !fetch_ge_command(list.pc, op)) {
            return d76_abort_corrupted_list("GE invalid display-list PC");
        }]=] host "${host}")
    string(REPLACE "${ge_bad_rast}" [=[                if (d76_ge_recover_logs < 64u) {
                    ++d76_ge_recover_logs;
                    vcs::runtime_log_error("ge-recover", "rasterizer at " + psprecomp::hex32(op_pc) + ": " + render_error);
                }
                if (d76_strict_ge) {
                    list.state = GeListState::Error;
                    ge_execution_stop(runtime, "GE rasterizer failed at " + psprecomp::hex32(op_pc) + ": " + render_error);
                    return false;
                }
                if (++d76_list_errors >= 4u) {
                    return d76_abort_corrupted_list("GE repeated rasterizer failures");
                }
                break;]=] host "${host}")
    string(REPLACE "${ge_bad_bbox}" [=[                if (d76_ge_recover_logs < 64u) {
                    ++d76_ge_recover_logs;
                    vcs::runtime_log_error("ge-recover", "bbox at " + psprecomp::hex32(op_pc) + ": " + bbox_error);
                }
                if (d76_strict_ge) {
                    list.state = GeListState::Error;
                    ge_execution_stop(runtime, "GE BBOX failed at " + psprecomp::hex32(op_pc) + ": " + bbox_error);
                    return false;
                }
                if (++d76_list_errors >= 4u) {
                    return d76_abort_corrupted_list("GE repeated BBOX failures");
                }
                ge_state.bounding_box_result = false;
                break;]=] host "${host}")
    string(REPLACE "${ge_call_ovf}" "                return d76_abort_corrupted_list(\"GE CALL stack overflow\");" host "${host}")
    string(REPLACE "${ge_ret_empty}" "                return d76_abort_corrupted_list(\"GE RET with empty stack\");" host "${host}")
    string(REPLACE "${ge_sig_call_ovf}" "                        return d76_abort_corrupted_list(\"GE SIGNAL CALL stack overflow\");" host "${host}")
    string(REPLACE "${ge_sig_ret_empty}" "                        return d76_abort_corrupted_list(\"GE SIGNAL RET with empty stack\");" host "${host}")
    string(REPLACE "${ge_sig_bad}" "                    return d76_abort_corrupted_list(\"Unsupported GE SIGNAL behavior \" + std::to_string(behavior));" host "${host}")
    string(REPLACE "${ge_finish_ok}" "                if (list.state == GeListState::Completed) {\n                    d76_clean_ge_state = ge_state;\n                    d76_has_clean_ge_state = true;\n                }\n                d76_ge_consecutive_aborts = 0u;\n                list.pc = next_pc;\n                log_ge_histogram(list);\n                return true;" host "${host}")
    string(REPLACE "${ge_cmd_limit}" "    return d76_abort_corrupted_list(\"GE display list exceeded command safety limit\");" host "${host}")
    string(REPLACE "${ge_step_end}" [=[        list.pc = next_pc;
    }]=] host "${host}")
    # Savedata robustness: atomic writes (temp file + rename) so a crash during
    # autosave can never truncate/corrupt an existing profile, real timestamps
    # + empty-directory filtering in LIST (11), saveNameList fallback in
    # LISTLOAD/LISTSAVE/LISTDELETE/DELETE (4/5/6/7), and DELETE (7) handling.
    set(wgf_anchor "    std::filesystem::create_directories(path.parent_path());\n    std::ofstream output(path, std::ios::binary | std::ios::trunc);\n    if (!output) return false;\n    std::vector<std::uint8_t> data(size);\n    for (std::uint32_t index = 0u; index < size; ++index)\n        data[index] = runtime.memory().load8(buffer + index);\n    output.write(reinterpret_cast<const char *>(data.data()), static_cast<std::streamsize>(data.size()));\n    return output.good();")
    string(FIND "${host}" "${wgf_anchor}" wgf_pos)
    if(wgf_pos EQUAL -1)
        message(FATAL_ERROR "Cannot find write_guest_file in PSPRecomp host")
    endif()
    string(REPLACE "${wgf_anchor}"
        "    std::error_code ec;\n    std::filesystem::create_directories(path.parent_path(), ec);\n    auto tmp_path = path;\n    tmp_path += \".tmp\";\n    std::vector<std::uint8_t> data(size);\n    for (std::uint32_t index = 0u; index < size; ++index)\n        data[index] = runtime.memory().load8(buffer + index);\n    {\n        std::ofstream output(tmp_path, std::ios::binary | std::ios::trunc);\n        if (!output) return false;\n        output.write(reinterpret_cast<const char *>(data.data()), static_cast<std::streamsize>(data.size()));\n        output.flush();\n        if (!output.good()) {\n            output.close();\n            std::filesystem::remove(tmp_path, ec);\n            return false;\n        }\n    }\n    std::filesystem::rename(tmp_path, path, ec);\n    if (ec) {\n        std::filesystem::remove(tmp_path, ec);\n        return false;\n    }\n    return true;"
        host "${host}")
    set(sd_root_anchor "    const ::vcs::VcsConfiguration &config = ::vcs::vcs_configuration();\n    if (config.initialized && !config.executable_directory.empty())\n        return config.executable_directory / \"SAVEDATA\";")
    string(FIND "${host}" "${sd_root_anchor}" sdr_pos)
    if(sdr_pos EQUAL -1)
        message(FATAL_ERROR "Cannot find savedata_root in PSPRecomp host")
    endif()
    string(REPLACE "${sd_root_anchor}"
        "#ifdef _WIN32\n    if (const wchar_t *d76_sd = _wgetenv(L\"DRIVER76_SAVEDATA_DIR\"); d76_sd && *d76_sd)\n        return std::filesystem::path(d76_sd);\n#else\n    if (const char *d76_sd = std::getenv(\"DRIVER76_SAVEDATA_DIR\"); d76_sd && *d76_sd)\n        return std::filesystem::path(d76_sd);\n#endif\n${sd_root_anchor}"
        host "${host}")
    set(sd_anchor "    const auto directory = savedata_directory(runtime, parameter_address);\n    const auto data_path = directory / file_name;")
    string(FIND "${host}" "${sd_anchor}" sd_pos)
    if(sd_pos EQUAL -1)
        message(FATAL_ERROR "Cannot find execute_savedata_operation directory lookup in PSPRecomp host")
    endif()
    set(sd_exec_sig "std::uint32_t execute_savedata_operation(psprecomp::Runtime &runtime, std::uint32_t parameter_address) {")
    set(sd_load_anchor "        return load_savedata_file(runtime, parameter_address, data_path, false);")
    set(sd_save_anchor "        return save_savedata_file(runtime, parameter_address, data_path, false);")
    set(sd_wsec_anchor "        return save_savedata_file(runtime, parameter_address, data_path, true);")
    set(sd_rsec_anchor "        return load_savedata_file(runtime, parameter_address, data_path, true);")
    set(disc_stats_anchor "void report_disc_read_stats() {")
    foreach(needle IN ITEMS "${sd_exec_sig}" "${sd_load_anchor}" "${sd_save_anchor}" "${sd_wsec_anchor}" "${sd_rsec_anchor}" "${disc_stats_anchor}")
        string(FIND "${host}" "${needle}" ach_pos)
        if(ach_pos EQUAL -1)
            message(FATAL_ERROR "Cannot find achievements anchor in vcs_profile.cpp: ${needle}")
        endif()
    endforeach()
    string(REPLACE "${sd_exec_sig}" "${achievements_runtime}\n\n${sd_exec_sig}" host "${host}")
    file(READ "${src}/savedata.inl" savedata_inl)
    string(REPLACE "${sd_anchor}" "    vcs::d76_note_savedata_activity();\n${savedata_inl}\n${sd_anchor}" host "${host}")
    string(REPLACE "${sd_load_anchor}"
        "        { const std::uint32_t res = load_savedata_file(runtime, parameter_address, data_path, false); if (res == 0u) d76_achievements_on_savedata_file(savedata_root(runtime), data_path); return res; }"
        host "${host}")
    string(REPLACE "${sd_save_anchor}"
        "        { const std::uint32_t res = save_savedata_file(runtime, parameter_address, data_path, false); if (res == 0u) d76_achievements_on_savedata_file(savedata_root(runtime), data_path); return res; }"
        host "${host}")
    string(REPLACE "${sd_wsec_anchor}"
        "        { const std::uint32_t res = save_savedata_file(runtime, parameter_address, data_path, true); if (res == 0u) d76_achievements_on_savedata_file(savedata_root(runtime), data_path); return res; }"
        host "${host}")
    string(REPLACE "${sd_rsec_anchor}"
        "        { const std::uint32_t res = load_savedata_file(runtime, parameter_address, data_path, true); if (res == 0u) d76_achievements_on_savedata_file(savedata_root(runtime), data_path); return res; }"
        host "${host}")
    string(REPLACE "${disc_stats_anchor}" [=[bool d76_achievement_toast_active() noexcept {
    return d76_achievements_runtime().toast_active.load(std::memory_order_acquire);
}

bool d76_achievement_toast_snapshot(std::string &header, std::string &title,
                                    std::string &subtitle, float &alpha) noexcept {
    auto &rt = d76_achievements_runtime();
    if (!rt.toast_active.load(std::memory_order_acquire)) return false;
    std::lock_guard<std::mutex> lock(rt.mutex);
    const auto now = std::chrono::steady_clock::now();
    constexpr float kTotalSec = 4.2f;
    constexpr float kFadeInSec = 0.25f;
    constexpr float kFadeOutSec = 0.50f;
    while (rt.has_active && !rt.queue.empty()) {
        const float elapsed = std::chrono::duration<float>(now - rt.active_started).count();
        if (elapsed >= kTotalSec) {
            rt.queue.erase(rt.queue.begin());
            if (rt.queue.empty()) {
                rt.has_active = false;
                rt.toast_active.store(false, std::memory_order_release);
                return false;
            }
            rt.active_started = now;
            continue;
        }
        const auto &cur = rt.queue.front();
        header = cur.header;
        title = cur.title;
        subtitle = cur.subtitle;
        if (elapsed < kFadeInSec) alpha = std::clamp(elapsed / kFadeInSec, 0.0f, 1.0f);
        else if (elapsed > kTotalSec - kFadeOutSec) alpha = std::clamp((kTotalSec - elapsed) / kFadeOutSec, 0.0f, 1.0f);
        else alpha = 1.0f;
        return true;
    }
    rt.has_active = false;
    rt.toast_active.store(false, std::memory_order_release);
    return false;
}

void report_disc_read_stats() {]=] host "${host}")
    string(REPLACE "    case 9u: // AUTODELETE\n    case 10u: // DELETE"
                   "    case 6u: // LISTDELETE\n    case 7u: // DELETE\n    case 9u: // AUTODELETE\n    case 10u: // DELETE" host "${host}")

    # Include texture matrix commands 0x40..0x41 in transform updates (upstream stops at 0x3F).
    string(REPLACE "if (command >= 0x2Au && command <= 0x3Fu)\n            update_ge_transform_state(ge_state.transform, command, data);"
                   "if (command >= 0x2Au && command <= 0x41u)\n            update_ge_transform_state(ge_state.transform, command, data);" host "${host}")
    # Include stencil (0x24, 0xDC, 0xDD) and depth-range clip (0xD6, 0xD7) commands in GPU draw state revision tracking.
    string(REPLACE "case 0x21u: case 0x22u: case 0x23u: // blend/alpha/depth enable"
                   "case 0x21u: case 0x22u: case 0x23u: case 0x24u: // blend/alpha/depth/stencil enable" host "${host}")
    string(REPLACE "case 0xD2u: case 0xD3u: case 0xD4u: case 0xD5u:"
                   "case 0xD2u: case 0xD3u: case 0xD4u: case 0xD5u: case 0xD6u: case 0xD7u:" host "${host}")
    string(REPLACE "case 0xDBu: case 0xDEu: case 0xDFu:"
                   "case 0xDBu: case 0xDCu: case 0xDDu: case 0xDEu: case 0xDFu:" host "${host}")
    # Optional single-vblank diagnostic trigger (zero overhead unless DRIVER76_DUMP_VB1 is set).
    string(REPLACE "static const bool collect_ge_render_stats =\n                std::getenv(\"PSPRECOMP_GE_RENDER_TRACE\") != nullptr ||\n                std::getenv(\"PSPRECOMP_GE_RENDER_DIAG\") != nullptr;"
                   "static const std::uint64_t d76_dump_vb1 = parse_environment_u64(\"DRIVER76_DUMP_VB1\", 0u);\n            const bool d76_dump_now = d76_dump_vb1 != 0u && display_vblank_index == d76_dump_vb1;\n            static const bool collect_ge_render_stats_env =\n                std::getenv(\"PSPRECOMP_GE_RENDER_TRACE\") != nullptr ||\n                std::getenv(\"PSPRECOMP_GE_RENDER_DIAG\") != nullptr;\n            const bool collect_ge_render_stats = collect_ge_render_stats_env || d76_dump_now;" host "${host}")
    # Replace per-command GE flag switches in execute_ge_list with a 256-byte LUT.
    set(ge_flags_anchor "        const std::uint32_t previous_command = ge_state.commands[command];\n        ge_state.commands[command] = op;\n        if (op != previous_command && ge_command_affects_gpu_draw_descriptor(command))\n            ++ge_draw_state_revision;\n        if (op != previous_command && ge_command_affects_lighting(command))\n            ++ge_lighting_state_revision;\n        // Camera matrices are streaming DATA registers: even an identical 24-bit\n        // payload advances the cursor and can update a different matrix element.\n        // View/projection cursor/data therefore always advance the camera\n        // generation; viewport/offset registers do so only when their value changes.\n        if (command >= 0x3Cu && command <= 0x3Fu)\n            ++ge_camera_state_revision;\n        else if (((command >= 0x42u && command <= 0x47u) ||\n                  command == 0x4Cu || command == 0x4Du) && op != previous_command)\n            ++ge_camera_state_revision;\n        // Only matrix/morph commands 0x2A..0x3F are consumed here. Avoid a\n        // function call + switch for the much larger population of unrelated\n        // GE state commands on every display-list word.\n        if (command >= 0x2Au && command <= 0x41u)\n            update_ge_transform_state(ge_state.transform, command, data);")
    string(FIND "${host}" "${ge_flags_anchor}" gf_pos)
    if(gf_pos EQUAL -1)
        message(FATAL_ERROR "Cannot find GE command flag update block in vcs_profile.cpp")
    endif()
    string(REPLACE "${ge_flags_anchor}"
        "        static constexpr std::array<std::uint8_t, 256> kD76GeCmdFlags = []() constexpr {\n            std::array<std::uint8_t, 256> t{};\n            for (std::uint32_t c = 0u; c < 256u; ++c) {\n                std::uint8_t f = 0u;\n                if (ge_command_affects_gpu_draw_descriptor(c)) f |= 1u;\n                if (c == 0x17u || (c >= 0x18u && c <= 0x1Bu) || c == 0x53u || (c >= 0x54u && c <= 0x58u) || (c >= 0x5Bu && c <= 0x5Du) || (c >= 0x5Fu && c <= 0x9Au)) f |= 2u;\n                if (c >= 0x3Cu && c <= 0x3Fu) f |= 4u;\n                else if ((c >= 0x42u && c <= 0x47u) || c == 0x4Cu || c == 0x4Du) f |= 8u;\n                if (c >= 0x2Au && c <= 0x41u) f |= 16u;\n                if (c == 0xC4u) f |= 32u;\n                t[c] = f;\n            }\n            return t;\n        }();\n        const std::uint32_t previous_command = ge_state.commands[command];\n        ge_state.commands[command] = op;\n        const std::uint8_t cmd_flags = kD76GeCmdFlags[command];\n        if (cmd_flags != 0u) {\n            if (op != previous_command) {\n                if (cmd_flags & 1u) ++ge_draw_state_revision;\n                if (cmd_flags & 2u) ++ge_lighting_state_revision;\n                if (cmd_flags & 8u) ++ge_camera_state_revision;\n            }\n            if (cmd_flags & 4u) ++ge_camera_state_revision;\n            if (cmd_flags & 32u) ++ge_draw_state_revision;\n            if (cmd_flags & 16u) {\n                const bool d76_can_burst = (effective_stall == 0u && !ge_histogram);\n                if (command == 0x3Bu) {\n                    std::uint32_t wi = ge_state.transform.world_cursor & 0xFu;\n                    if (wi < 12u) ge_state.transform.world[wi] = std::bit_cast<float>(data << 8u);\n                    wi = (wi + 1u) & 0xFu;\n                    if (d76_can_burst) {\n                        std::uint32_t cur_pc = (op_pc + 4u) & 0x0FFFFFFFu;\n                        std::uint32_t burst = 0u;\n                        while (list.executed_commands + 1u + burst < kMaximumCommandsPerRun) {\n                            const std::uint32_t off = (cur_pc & 0x1FFFFFFFu) - psprecomp::GuestMemory::kPhysicalBase;\n                            if (off > ge_ram_limit4) break;\n                            std::uint32_t nxt{};\n                            std::memcpy(&nxt, ge_ram_data + off, 4u);\n                            if ((nxt >> 24u) != 0x3Bu) break;\n                            if (wi < 12u) ge_state.transform.world[wi] = std::bit_cast<float>((nxt & 0x00FFFFFFu) << 8u);\n                            wi = (wi + 1u) & 0xFu;\n                            op = nxt;\n                            cur_pc = (cur_pc + 4u) & 0x0FFFFFFFu;\n                            ++burst;\n                        }\n                        if (burst != 0u) {\n                            ge_state.commands[0x3Bu] = op;\n                            list.executed_commands += burst;\n                            if (count_ge_commands) ge_commands_this_vblank += burst;\n                            list.pc = (op_pc + burst * 4u) & 0x0FFFFFFFu;\n                        }\n                    }\n                    ge_state.transform.world_cursor = wi;\n                } else if (command == 0x3Au) {\n                    ge_state.transform.world_cursor = data & 0xFu;\n                } else if (command == 0x2Bu) {\n                    std::uint32_t bi = ge_state.transform.bone_cursor & 0x7Fu;\n                    if (bi < ge_state.transform.bones.size()) ge_state.transform.bones[bi] = std::bit_cast<float>(data << 8u);\n                    bi = (bi + 1u) & 0x7Fu;\n                    if (d76_can_burst) {\n                        std::uint32_t cur_pc = (op_pc + 4u) & 0x0FFFFFFFu;\n                        std::uint32_t burst = 0u;\n                        while (list.executed_commands + 1u + burst < kMaximumCommandsPerRun) {\n                            const std::uint32_t off = (cur_pc & 0x1FFFFFFFu) - psprecomp::GuestMemory::kPhysicalBase;\n                            if (off > ge_ram_limit4) break;\n                            std::uint32_t nxt{};\n                            std::memcpy(&nxt, ge_ram_data + off, 4u);\n                            if ((nxt >> 24u) != 0x2Bu) break;\n                            if (bi < ge_state.transform.bones.size()) ge_state.transform.bones[bi] = std::bit_cast<float>((nxt & 0x00FFFFFFu) << 8u);\n                            bi = (bi + 1u) & 0x7Fu;\n                            op = nxt;\n                            cur_pc = (cur_pc + 4u) & 0x0FFFFFFFu;\n                            ++burst;\n                        }\n                        if (burst != 0u) {\n                            ge_state.commands[0x2Bu] = op;\n                            list.executed_commands += burst;\n                            if (count_ge_commands) ge_commands_this_vblank += burst;\n                            list.pc = (op_pc + burst * 4u) & 0x0FFFFFFFu;\n                        }\n                    }\n                    ge_state.transform.bone_cursor = bi;\n                } else if (command == 0x2Au) {\n                    ge_state.transform.bone_cursor = data & 0x7Fu;\n                } else if (command == 0x3Du) {\n                    std::uint32_t vi = ge_state.transform.view_cursor & 0xFu;\n                    if (vi < 12u) ge_state.transform.view[vi] = std::bit_cast<float>(data << 8u);\n                    vi = (vi + 1u) & 0xFu;\n                    if (d76_can_burst) {\n                        std::uint32_t cur_pc = (op_pc + 4u) & 0x0FFFFFFFu;\n                        std::uint32_t burst = 0u;\n                        while (list.executed_commands + 1u + burst < kMaximumCommandsPerRun) {\n                            const std::uint32_t off = (cur_pc & 0x1FFFFFFFu) - psprecomp::GuestMemory::kPhysicalBase;\n                            if (off > ge_ram_limit4) break;\n                            std::uint32_t nxt{};\n                            std::memcpy(&nxt, ge_ram_data + off, 4u);\n                            if ((nxt >> 24u) != 0x3Du) break;\n                            if (vi < 12u) ge_state.transform.view[vi] = std::bit_cast<float>((nxt & 0x00FFFFFFu) << 8u);\n                            vi = (vi + 1u) & 0xFu;\n                            op = nxt;\n                            cur_pc = (cur_pc + 4u) & 0x0FFFFFFFu;\n                            ++burst;\n                        }\n                        if (burst != 0u) {\n                            ge_state.commands[0x3Du] = op;\n                            list.executed_commands += burst;\n                            if (count_ge_commands) ge_commands_this_vblank += burst;\n                            list.pc = (op_pc + burst * 4u) & 0x0FFFFFFFu;\n                        }\n                    }\n                    ge_state.transform.view_cursor = vi;\n                } else if (command == 0x3Cu) {\n                    ge_state.transform.view_cursor = data & 0xFu;\n                } else if (command == 0x3Fu) {\n                    std::uint32_t pi = ge_state.transform.projection_cursor & 0xFu;\n                    ge_state.transform.projection[pi] = std::bit_cast<float>(data << 8u);\n                    pi = (pi + 1u) & 0xFu;\n                    if (d76_can_burst) {\n                        std::uint32_t cur_pc = (op_pc + 4u) & 0x0FFFFFFFu;\n                        std::uint32_t burst = 0u;\n                        while (list.executed_commands + 1u + burst < kMaximumCommandsPerRun) {\n                            const std::uint32_t off = (cur_pc & 0x1FFFFFFFu) - psprecomp::GuestMemory::kPhysicalBase;\n                            if (off > ge_ram_limit4) break;\n                            std::uint32_t nxt{};\n                            std::memcpy(&nxt, ge_ram_data + off, 4u);\n                            if ((nxt >> 24u) != 0x3Fu) break;\n                            ge_state.transform.projection[pi] = std::bit_cast<float>((nxt & 0x00FFFFFFu) << 8u);\n                            pi = (pi + 1u) & 0xFu;\n                            op = nxt;\n                            cur_pc = (cur_pc + 4u) & 0x0FFFFFFFu;\n                            ++burst;\n                        }\n                        if (burst != 0u) {\n                            ge_state.commands[0x3Fu] = op;\n                            list.executed_commands += burst;\n                            if (count_ge_commands) ge_commands_this_vblank += burst;\n                            list.pc = (op_pc + burst * 4u) & 0x0FFFFFFFu;\n                        }\n                    }\n                    ge_state.transform.projection_cursor = pi;\n                } else {\n                    update_ge_transform_state(ge_state.transform, command, data);\n                }\n            }\n        }"
        host "${host}")
    string(REPLACE "        std::uint32_t next_pc = (op_pc + 4u) & 0x0FFFFFFFu;"
                   "        std::uint32_t next_pc = (list.pc + 4u) & 0x0FFFFFFFu;" host "${host}")
    # Fast sequential state-register inner loop in execute_ge_list() when no stall
    # or diagnostic histogram is active: consumes consecutive state commands (>=0x15,
    # non-matrix) directly from guest RAM without re-entering the switch or stall check.
    set(ge_default_anchor "        default:\n            // State-setting commands are retained in ge_state.commands and are\n            // consumed by the renderer as support is added.\n            break;")
    string(FIND "${host}" "${ge_default_anchor}" gdef_pos)
    if(gdef_pos EQUAL -1)
        message(FATAL_ERROR "Cannot find execute_ge_list default case in vcs_profile.cpp")
    endif()
    string(REPLACE "${ge_default_anchor}" [=[        default:
            if (effective_stall == 0u && !ge_histogram && !count_ge_commands &&
                command >= 0x15u && (cmd_flags & 16u) == 0u) {
                const std::uint32_t cur_pc = next_pc;
                std::uint32_t off = (cur_pc & 0x1FFFFFFFu) - psprecomp::GuestMemory::kPhysicalBase;
                const std::uint64_t remaining = kMaximumCommandsPerRun - list.executed_commands;
                std::uint32_t burst = 0u;
                while (burst < remaining && off <= ge_ram_limit4) {
                    std::uint32_t nxt{};
                    std::memcpy(&nxt, ge_ram_data + off, 4u);
                    const std::uint32_t nc = nxt >> 24u;
                    const std::uint8_t nf = kD76GeCmdFlags[nc];
                    if (nc < 0x15u || (nf & 16u) != 0u) break;
                    const std::uint32_t prev = ge_state.commands[nc];
                    ge_state.commands[nc] = nxt;
                    if (nf != 0u) {
                        if (nxt != prev) {
                            if (nf & 1u) ++ge_draw_state_revision;
                            if (nf & 2u) ++ge_lighting_state_revision;
                            if (nf & 8u) ++ge_camera_state_revision;
                        }
                        if (nf & 32u) ++ge_draw_state_revision;
                    }
                    off += 4u;
                    ++burst;
                }
                if (burst != 0u) {
                    list.executed_commands += burst;
                    next_pc = (cur_pc + burst * 4u) & 0x0FFFFFFFu;
                }
            }
            break;]=] host "${host}")

    # Enable async GE execution by default (overridable via PSPRECOMP_GE_ASYNC=0)
    # and fix the scheduler deadlock where a blocking semaphore/event wait never
    # received the GE FINISH callback from a sleeping submitter thread.
    set(ge_async_en_anchor "bool ge_async_enabled() noexcept {\n    static const bool enabled = [] {\n        const char *value = std::getenv(\"PSPRECOMP_GE_ASYNC\");\n        return value != nullptr && *value != '\\0' && std::strcmp(value, \"0\") != 0;\n    }();\n    return enabled;\n}")
    set(ge_async_drain_anchor "    while (!ready.empty()) {\n        GeAsyncCompletion completion = std::move(ready.front());\n        ready.pop_front();\n        auto &pending = pending_guest_callbacks[completion.submitter_uid];\n        pending.insert(pending.end(), completion.callbacks.begin(), completion.callbacks.end());\n    }")
    set(ge_sem_block_anchor "        const psprecomp::AllegrexContext suspended = make_wait_context(ctx);\n        const std::uint64_t deadline = timeout_ptr != 0u\n            ? virtual_time_us + rt.memory().load32(timeout_ptr) : 0u;\n        it->second.waiters.push_back(SemaphoreWaiter{thread_table.current_uid, suspended, amount,")
    set(ge_ev_block_anchor "        const psprecomp::AllegrexContext suspended = make_wait_context(ctx);\n        const std::uint64_t deadline = timeout_ptr != 0u\n            ? virtual_time_us + rt.memory().load32(timeout_ptr) : 0u;\n        it->second.waiters.push_back(EventFlagWaiter{")
    foreach(needle IN ITEMS "${ge_async_en_anchor}" "${ge_async_drain_anchor}" "${ge_sem_block_anchor}" "${ge_ev_block_anchor}")
        string(FIND "${host}" "${needle}" gapos2)
        if(gapos2 EQUAL -1)
            message(FATAL_ERROR "Cannot find GE async fix anchor in vcs_profile.cpp: ${needle}")
        endif()
    endforeach()
    string(REPLACE "${ge_async_en_anchor}" [=[bool ge_async_enabled() noexcept {
    static const bool enabled = [] {
        const char *value = std::getenv("PSPRECOMP_GE_ASYNC");
        if (value == nullptr || *value == '\0') return true;
        return std::strcmp(value, "0") != 0 && std::strcmp(value, "false") != 0 &&
               std::strcmp(value, "off") != 0;
    }();
    return enabled;
}]=] host "${host}")
    string(REPLACE "${ge_async_drain_anchor}" [=[    while (!ready.empty()) {
        GeAsyncCompletion completion = std::move(ready.front());
        ready.pop_front();
        std::int32_t target_uid = completion.submitter_uid;
        const auto sub_it = thread_table.threads.find(target_uid);
        if (sub_it == thread_table.threads.end() || sub_it->second.state != ThreadState::Running) {
            const auto cur_it = thread_table.threads.find(thread_table.current_uid);
            if (cur_it != thread_table.threads.end() && cur_it->second.state == ThreadState::Running)
                target_uid = thread_table.current_uid;
        }
        auto &pending = pending_guest_callbacks[target_uid];
        pending.insert(pending.end(), completion.callbacks.begin(), completion.callbacks.end());
    }
}

bool d76_try_service_ge_async_before_block(psprecomp::Runtime &rt, psprecomp::AllegrexContext &ctx) {
    if (!ge_async_running()) return false;
    const bool has_completions = ge_async.completion_count.load(std::memory_order_acquire) != 0u;
    const bool has_inflight = ge_async.outstanding.load(std::memory_order_acquire) != 0u;
    if (has_completions) {
        ge_async_drain_completions();
        if (!ge_async_check_fatal(rt)) return true;
    } else if (thread_table.continuations.empty() && has_inflight) {
        if (!ge_async_wait_idle(rt)) return true;
    } else if (!thread_table.continuations.empty() || pending_guest_callbacks.empty()) {
        return false;
    }
    return maybe_start_pending_guest_callback(ctx);]=] host "${host}")
    # Adopt stranded GE callbacks owned by sleeping/delayed threads on any running thread
    # so an async GE FINISH callback can never deadlock behind a sleeping submitter.
    set(ge_cb_adopt_anchor "    return start_next_guest_callback(ctx, true);\n}")
    string(FIND "${host}" "${ge_cb_adopt_anchor}" gcb_pos)
    if(gcb_pos EQUAL -1)
        message(FATAL_ERROR "Cannot find maybe_start_pending_guest_callback return in vcs_profile.cpp")
    endif()
    string(REPLACE "${ge_cb_adopt_anchor}" [=[    if (!pending_guest_callbacks.empty() && !pending_guest_callbacks.contains(thread_table.current_uid)) {
        for (auto it = pending_guest_callbacks.begin(); it != pending_guest_callbacks.end(); ) {
            const auto owner = thread_table.threads.find(it->first);
            if (owner == thread_table.threads.end() || owner->second.state != ThreadState::Running) {
                auto &dst = pending_guest_callbacks[thread_table.current_uid];
                dst.insert(dst.end(), it->second.begin(), it->second.end());
                it = pending_guest_callbacks.erase(it);
            } else {
                ++it;
            }
        }
    }
    return start_next_guest_callback(ctx, true);
}]=] host "${host}")
    string(REPLACE "${ge_sem_block_anchor}"
        "        if (d76_try_service_ge_async_before_block(rt, ctx)) return;\n${ge_sem_block_anchor}"
        host "${host}")
    string(REPLACE "${ge_ev_block_anchor}"
        "        if (d76_try_service_ge_async_before_block(rt, ctx)) return;\n${ge_ev_block_anchor}"
        host "${host}")

    # Direct 32 MB RAM command fetch in execute_ge_list (eliminates ~7,000
    # 64 KiB window misses/frame on CALL/RET) + bump draw revision on list entry
    # so per-PRIM CLUT checksum caching stays exact across lists.
    set(ge_fetch_anchor "    const std::uint8_t *ge_fetch_pointer = nullptr;\n    std::uint32_t ge_fetch_guest_base = 0u;\n    std::size_t ge_fetch_bytes = 0u;\n    const auto read_le32_unaligned = [](const std::uint8_t *source) noexcept {\n        std::uint32_t value{};\n        std::memcpy(&value, source, sizeof(value));\n        if constexpr (std::endian::native == std::endian::big) {\n            value = ((value & 0x000000FFu) << 24u) |\n                    ((value & 0x0000FF00u) << 8u) |\n                    ((value & 0x00FF0000u) >> 8u) |\n                    ((value & 0xFF000000u) >> 24u);\n        }\n        return value;\n    };\n    const auto fetch_ge_command = [&](std::uint32_t pc, std::uint32_t &value) {\n        if (ge_fetch_pointer != nullptr && pc >= ge_fetch_guest_base) {\n            const std::size_t offset = static_cast<std::size_t>(pc - ge_fetch_guest_base);\n            if (offset <= ge_fetch_bytes && ge_fetch_bytes - offset >= 4u) {\n                value = read_le32_unaligned(ge_fetch_pointer + offset);\n                return true;\n            }\n        }\n\n        ge_fetch_pointer = nullptr;\n        ge_fetch_bytes = 0u;\n        ge_fetch_guest_base = pc;\n        constexpr std::array<std::size_t, 7> kFetchSizes{\n            65536u, 16384u, 4096u, 1024u, 256u, 64u, 4u};\n        for (const std::size_t bytes : kFetchSizes) {\n            if (const std::uint8_t *pointer = runtime.memory().raw_pointer(pc, bytes)) {\n                ge_fetch_pointer = pointer;\n                ge_fetch_bytes = bytes;\n                value = read_le32_unaligned(pointer);\n                return true;\n            }\n        }\n        return false;\n    };")
    string(FIND "${host}" "${ge_fetch_anchor}" gfp_pos)
    if(gfp_pos EQUAL -1)
        message(FATAL_ERROR "Cannot find fetch_ge_command block in vcs_profile.cpp")
    endif()
    string(REPLACE "${ge_fetch_anchor}"
        "    const auto &ge_ram_vec = runtime.memory().bytes();\n    const std::uint8_t *const ge_ram_data = ge_ram_vec.data();\n    const std::uint32_t ge_ram_limit4 = ge_ram_vec.size() >= 4u\n        ? static_cast<std::uint32_t>(ge_ram_vec.size() - 4u) : 0u;\n    const auto fetch_ge_command = [&](std::uint32_t pc, std::uint32_t &value) noexcept -> bool {\n        const std::uint32_t offset = (pc & 0x1FFFFFFFu) - psprecomp::GuestMemory::kPhysicalBase;\n        if (offset <= ge_ram_limit4) {\n            std::memcpy(&value, ge_ram_data + offset, 4u);\n            return true;\n        }\n        if (const std::uint8_t *pointer = runtime.memory().raw_pointer(pc, 4u)) {\n            std::memcpy(&value, pointer, 4u);\n            return true;\n        }\n        return false;\n    };\n    ++ge_draw_state_revision;\n    vcs::d76_bump_clut_cache_generation(async_stall == nullptr);"
        host "${host}")

    # Fast-path promote_expired_delays() & vcs_starvation_tick(): track earliest
    # active timer deadline and reuse a static buffer so the starvation tick
    # (every 256 dispatches/backedges) avoids a ~15 KB heap alloc + 4 hash-map
    # traversals when no timers have expired.
    set(ped_anchor "void promote_expired_delays() {\n    struct ExpiredDelay {\n        std::int32_t uid{};\n        std::uint64_t deadline{};\n        std::uint64_t sequence{};\n        psprecomp::AllegrexContext context{};\n    };\n    std::vector<ExpiredDelay> expired;\n    expired.reserve(thread_table.threads.size());\n    for (const auto &[uid, thread] : thread_table.threads) {\n        if (thread.state == ThreadState::Delayed && thread.delay_until_us <= virtual_time_us)\n            expired.push_back(ExpiredDelay{uid, thread.delay_until_us, thread.delay_sequence,\n                                           thread.suspended_context});\n    }\n    auto collect_timeouts = [&](auto &objects, const char *tag, const char *object_name) {\n        for (auto &[object_uid, object] : objects) {\n            auto waiter = object.waiters.begin();\n            while (waiter != object.waiters.end()) {\n                if (waiter->timeout_ptr == 0u || waiter->deadline > virtual_time_us) {\n                    ++waiter;\n                    continue;\n                }\n                finish_timed_wait(*waiter, 0x800201A8u);\n                if (std::getenv(\"PSPRECOMP_SCHED_DIAG\") != nullptr) {\n                    std::cerr << tag << \" uid=\" << waiter->uid << object_name\n                              << psprecomp::hex32(static_cast<std::uint32_t>(object_uid))\n                              << \" deadline=\" << waiter->deadline\n                              << \" v0=\" << psprecomp::hex32(waiter->context.gpr[2]) << \"\\n\";\n                }\n                expired.push_back(ExpiredDelay{waiter->uid, waiter->deadline,\n                                               waiter->sequence, waiter->context});\n                waiter = object.waiters.erase(waiter);\n            }\n        }\n    };\n    collect_timeouts(semaphore_table.semaphores, \"[sem-timeout]\", \" sema=\");\n    collect_timeouts(event_flag_table.flags, \"[event-timeout]\", \" flag=\");\n    for (auto it = timed_waits.begin(); it != timed_waits.end();) {\n        const auto thread = thread_table.threads.find(it->uid);\n        if (thread == thread_table.threads.end() || thread->second.wait_token != it->token) {\n            it = timed_waits.erase(it);\n            continue;\n        }\n        if (it->deadline > virtual_time_us) { ++it; continue; }\n        psprecomp::AllegrexContext context{};\n        if (it->take(context)) {\n            context.set_gpr(2, 0x800201A8u);\n            it->runtime->memory().store32(it->timeout_ptr, 0u);\n            if (std::getenv(\"PSPRECOMP_SCHED_DIAG\") != nullptr)\n                std::cerr << \"[timed-wait] uid=\" << it->uid << \" expired\" << \"\\n\";\n            expired.push_back(ExpiredDelay{it->uid, it->deadline, it->token, context});\n        }\n        it = timed_waits.erase(it);\n    }\n    // unordered_map iteration must never decide PSP scheduling order.  Kernel\n    // wakeups are replayed by deadline and by the order in which the waits were\n    // armed, with UID only as a final total-order guard.\n    std::sort(expired.begin(), expired.end(), [](const ExpiredDelay &left, const ExpiredDelay &right) {\n        if (left.deadline != right.deadline) return left.deadline < right.deadline;\n        if (left.sequence != right.sequence) return left.sequence < right.sequence;\n        return left.uid < right.uid;\n    });\n    for (const ExpiredDelay &item : expired) {\n        const auto thread = thread_table.threads.find(item.uid);\n        if (thread != thread_table.threads.end()) enqueue_continuation(item.uid, item.context);\n    }\n}")
    string(FIND "${host}" "${ped_anchor}" ped_pos)
    if(ped_pos EQUAL -1)
        message(FATAL_ERROR "Cannot find promote_expired_delays in vcs_profile.cpp")
    endif()
    string(REPLACE "std::vector<TimedWait> timed_waits;"
                   "std::vector<TimedWait> timed_waits;\nstd::uint64_t d76_next_deadline_us = 0u;\nstd::atomic<std::uint64_t> d76_main_loop_activity_epoch{0u};" host "${host}")
    string(REPLACE "${ped_anchor}"
        "void promote_expired_delays() {\n    if (virtual_time_us < d76_next_deadline_us) return;\n    struct ExpiredDelay {\n        std::int32_t uid{};\n        std::uint64_t deadline{};\n        std::uint64_t sequence{};\n        psprecomp::AllegrexContext context{};\n    };\n    static std::vector<ExpiredDelay> expired;\n    expired.clear();\n    std::uint64_t next_deadline = UINT64_MAX;\n    for (const auto &[uid, thread] : thread_table.threads) {\n        if (thread.state == ThreadState::Delayed) {\n            if (thread.delay_until_us <= virtual_time_us) {\n                expired.push_back(ExpiredDelay{uid, thread.delay_until_us, thread.delay_sequence,\n                                               thread.suspended_context});\n            } else if (thread.delay_until_us < next_deadline) {\n                next_deadline = thread.delay_until_us;\n            }\n        }\n    }\n    auto collect_timeouts = [&](auto &objects, const char *tag, const char *object_name) {\n        for (auto &[object_uid, object] : objects) {\n            auto waiter = object.waiters.begin();\n            while (waiter != object.waiters.end()) {\n                if (waiter->timeout_ptr == 0u) {\n                    ++waiter;\n                    continue;\n                }\n                if (waiter->deadline > virtual_time_us) {\n                    if (waiter->deadline < next_deadline) next_deadline = waiter->deadline;\n                    ++waiter;\n                    continue;\n                }\n                finish_timed_wait(*waiter, 0x800201A8u);\n                if (std::getenv(\"PSPRECOMP_SCHED_DIAG\") != nullptr) {\n                    std::cerr << tag << \" uid=\" << waiter->uid << object_name\n                              << psprecomp::hex32(static_cast<std::uint32_t>(object_uid))\n                              << \" deadline=\" << waiter->deadline\n                              << \" v0=\" << psprecomp::hex32(waiter->context.gpr[2]) << \"\\n\";\n                }\n                expired.push_back(ExpiredDelay{waiter->uid, waiter->deadline,\n                                               waiter->sequence, waiter->context});\n                waiter = object.waiters.erase(waiter);\n            }\n        }\n    };\n    collect_timeouts(semaphore_table.semaphores, \"[sem-timeout]\", \" sema=\");\n    collect_timeouts(event_flag_table.flags, \"[event-timeout]\", \" flag=\");\n    for (auto it = timed_waits.begin(); it != timed_waits.end();) {\n        const auto thread = thread_table.threads.find(it->uid);\n        if (thread == thread_table.threads.end() || thread->second.wait_token != it->token) {\n            it = timed_waits.erase(it);\n            continue;\n        }\n        if (it->deadline > virtual_time_us) {\n            if (it->deadline < next_deadline) next_deadline = it->deadline;\n            ++it;\n            continue;\n        }\n        psprecomp::AllegrexContext context{};\n        if (it->take(context)) {\n            context.set_gpr(2, 0x800201A8u);\n            it->runtime->memory().store32(it->timeout_ptr, 0u);\n            if (std::getenv(\"PSPRECOMP_SCHED_DIAG\") != nullptr)\n                std::cerr << \"[timed-wait] uid=\" << it->uid << \" expired\" << \"\\n\";\n            expired.push_back(ExpiredDelay{it->uid, it->deadline, it->token, context});\n        }\n        it = timed_waits.erase(it);\n    }\n    d76_next_deadline_us = next_deadline;\n    if (expired.empty()) return;\n    if (expired.size() > 1u) {\n        std::sort(expired.begin(), expired.end(), [](const ExpiredDelay &left, const ExpiredDelay &right) {\n            if (left.deadline != right.deadline) return left.deadline < right.deadline;\n            if (left.sequence != right.sequence) return left.sequence < right.sequence;\n            return left.uid < right.uid;\n        });\n    }\n    for (const ExpiredDelay &item : expired) {\n        const auto thread = thread_table.threads.find(item.uid);\n        if (thread != thread_table.threads.end()) enqueue_continuation(item.uid, item.context);\n    }\n}"
        host "${host}")
    string(REPLACE "    timed_waits.push_back(TimedWait{uid, token, virtual_time_us + timeout, timeout_ptr, &rt, std::move(take)});"
                   "    timed_waits.push_back(TimedWait{uid, token, virtual_time_us + timeout, timeout_ptr, &rt, std::move(take)});\n    d76_next_deadline_us = 0u;" host "${host}")
    string(REPLACE "    current->second.delay_until_us = virtual_time_us + delay_microseconds;"
                   "    current->second.delay_until_us = virtual_time_us + delay_microseconds;\n    d76_next_deadline_us = 0u;" host "${host}")
    string(REPLACE "        it->second.waiters.push_back(SemaphoreWaiter{thread_table.current_uid, suspended, amount,\n            timeout_ptr, deadline, thread_table.next_delay_sequence++, &rt});"
                   "        it->second.waiters.push_back(SemaphoreWaiter{thread_table.current_uid, suspended, amount,\n            timeout_ptr, deadline, thread_table.next_delay_sequence++, &rt});\n        if (timeout_ptr != 0u) d76_next_deadline_us = 0u;" host "${host}")
    string(REPLACE "        it->second.waiters.push_back(EventFlagWaiter{\n            thread_table.current_uid, suspended, requested, mode, ctx.gpr[7],\n            timeout_ptr, deadline, thread_table.next_delay_sequence++, &rt});"
                   "        it->second.waiters.push_back(EventFlagWaiter{\n            thread_table.current_uid, suspended, requested, mode, ctx.gpr[7],\n            timeout_ptr, deadline, thread_table.next_delay_sequence++, &rt});\n        if (timeout_ptr != 0u) d76_next_deadline_us = 0u;" host "${host}")
    string(REPLACE "        current->second.delay_until_us = virtual_time_us + delay;"
                   "        current->second.delay_until_us = virtual_time_us + delay;\n        d76_next_deadline_us = 0u;" host "${host}")
    string(REPLACE "            record.delay_until_us = 100u;"
                   "            record.delay_until_us = 100u;\n            d76_next_deadline_us = 0u;" host "${host}")
    string(REPLACE "    ++ge_draw_state_revision;\n    vcs::d76_bump_clut_cache_generation(async_stall == nullptr);"
                   "    ++ge_draw_state_revision;\n    d76_main_loop_activity_epoch.fetch_add(1u, std::memory_order_relaxed);\n    vcs::d76_bump_clut_cache_generation(list.stall == 0u && (async_stall == nullptr || async_stall->load(std::memory_order_acquire) == 0u));" host "${host}")
    string(REPLACE "    thread_table = ThreadTable{};"
                   "    thread_table = ThreadTable{};\n    d76_next_deadline_us = 0u;\n    d76_cpu_intr_enabled = true;\n    d76_unlimited_period_us = 1000u;\n    d76_unlimited_last_vblank_guest_us = 0u;\n    d76_main_loop_activity_epoch.store(0u, std::memory_order_relaxed);" host "${host}")
    string(REPLACE "std::uint64_t next_synthetic_vblank_us = 0u;"
                   "std::uint64_t next_synthetic_vblank_us = 0u;\nbool d76_cpu_intr_enabled = true;" host "${host}")
    string(REPLACE "    const std::int32_t previous_uid = thread_table.current_uid;"
                   "    d76_main_loop_activity_epoch.fetch_add(1u, std::memory_order_relaxed);\n    const std::int32_t previous_uid = thread_table.current_uid;" host "${host}")
    string(REPLACE "    runtime.register_hle(\"Kernel_Library\", 0x092968F4u, // sceKernelCpuSuspendIntr\n        [](psprecomp::Runtime &, psprecomp::AllegrexContext &ctx) { ctx.set_gpr(2, 1u); });\n    runtime.register_hle(\"Kernel_Library\", 0x5F10D406u, // sceKernelCpuResumeIntr\n        [](psprecomp::Runtime &, psprecomp::AllegrexContext &ctx) { set_success(ctx); });\n    runtime.register_hle(\"Kernel_Library\", 0x3B84732Du, // sceKernelCpuResumeIntrWithSync\n        [](psprecomp::Runtime &, psprecomp::AllegrexContext &ctx) { set_success(ctx); });"
                   "    runtime.register_hle(\"Kernel_Library\", 0x092968F4u, // sceKernelCpuSuspendIntr\n        [](psprecomp::Runtime &, psprecomp::AllegrexContext &ctx) {\n            ctx.set_gpr(2, d76_cpu_intr_enabled ? 1u : 0u);\n            d76_cpu_intr_enabled = false;\n        });\n    runtime.register_hle(\"Kernel_Library\", 0x5F10D406u, // sceKernelCpuResumeIntr\n        [](psprecomp::Runtime &, psprecomp::AllegrexContext &ctx) {\n            d76_cpu_intr_enabled = (ctx.gpr[4] != 0u);\n            set_success(ctx);\n        });\n    runtime.register_hle(\"Kernel_Library\", 0x3B84732Du, // sceKernelCpuResumeIntrWithSync\n        [](psprecomp::Runtime &, psprecomp::AllegrexContext &ctx) {\n            d76_cpu_intr_enabled = (ctx.gpr[4] != 0u);\n            set_success(ctx);\n        });" host "${host}")
    set(starve_anchor "void vcs_starvation_tick(psprecomp::Runtime &, psprecomp::AllegrexContext &ctx) {\n    virtual_time_us += starvation_tick_microseconds;\n    promote_expired_delays();\n\n    const auto current = thread_table.threads.find(thread_table.current_uid);\n    if (current == thread_table.threads.end() || current->second.state != ThreadState::Running) return;\n    const auto best = best_ready_thread();\n    if (best == thread_table.continuations.end()) return;")
    string(FIND "${host}" "${starve_anchor}" st_pos)
    if(st_pos EQUAL -1)
        message(FATAL_ERROR "Cannot find vcs_starvation_tick in vcs_profile.cpp")
    endif()
    # True Unlimited FPS (FrameRate=0): adapt the virtual VBlank period to the
    # host's actual frame work time (with headroom so limit_frame_rate never
    # sleeps to enforce an artificial 300 Hz cap) while keeping virtual_time_us
    # synchronized 1:1 with real wall-clock time (100% game & audio speed).
    set(vdisp_anchor "std::uint32_t virtual_display_refresh_hz() noexcept {\n    // 30 FPS is the stock game running on the PSP's 60 Hz display. Every\n    // unlocked mode renders once per virtual vblank.\n    return std::max(60u, configured_game_frame_rate());\n}\n\nstd::uint64_t virtual_vblank_period_us() noexcept {\n    // Preserve the port's existing 59.94 Hz PSP period exactly at 30/60.\n    const std::uint64_t refresh = virtual_display_refresh_hz();\n    return std::max<std::uint64_t>(1u, (16683u * 60u + refresh / 2u) / refresh);\n}")
    set(fps_log_anchor "    std::cerr << \"[frame-rate] target=\" << configured_game_frame_rate()\n              << \" virtual_display=\" << virtual_display_refresh_hz() << \" Hz\\n\";")
    set(limit_anchor "    static bool anchored = false;\n    static std::chrono::steady_clock::time_point wall_anchor{};\n    static std::uint64_t guest_anchor = 0u;\n    if (!anchored) {\n        anchored = true;\n        wall_anchor = std::chrono::steady_clock::now();\n        guest_anchor = virtual_time_us;\n        return;\n    }\n\n    auto target = wall_anchor + std::chrono::microseconds(virtual_time_us - guest_anchor);\n    const auto now = std::chrono::steady_clock::now();")
    set(wait_delay_anchor "        const std::uint64_t period = virtual_vblank_period_us();\n        const std::uint32_t delay = static_cast<std::uint32_t>(period - (virtual_time_us % period));")
    foreach(needle IN ITEMS "${vdisp_anchor}" "${fps_log_anchor}" "${limit_anchor}" "${wait_delay_anchor}")
        string(FIND "${host}" "${needle}" upos)
        if(upos EQUAL -1)
            message(FATAL_ERROR "Cannot find unlimited FPS anchor in vcs_profile.cpp: ${needle}")
        endif()
    endforeach()
    string(REPLACE "${vdisp_anchor}"
                   "std::uint64_t d76_unlimited_period_us = 1000u;\nstd::uint64_t d76_unlimited_last_vblank_guest_us = 0u;\nbool d76_unlimited_frame_has_gpu = false;\n\nstd::uint32_t virtual_display_refresh_hz() noexcept {\n    const std::uint32_t rate = configured_game_frame_rate();\n    if (rate == 0u) {\n        const std::uint64_t p = std::max<std::uint64_t>(250u, d76_unlimited_period_us);\n        return static_cast<std::uint32_t>(std::clamp<std::uint64_t>((1000000u + p / 2u) / p, 60u, 4000u));\n    }\n    return std::max(60u, rate);\n}\n\nstd::uint64_t virtual_vblank_period_us() noexcept {\n    if (configured_game_frame_rate() == 0u)\n        return std::max<std::uint64_t>(250u, d76_unlimited_period_us);\n    // Preserve the port's existing 59.94 Hz PSP period exactly at 30/60.\n    const std::uint64_t refresh = virtual_display_refresh_hz();\n    return std::max<std::uint64_t>(1u, (16683u * 60u + refresh / 2u) / refresh);\n}" host "${host}")
    string(REPLACE "${fps_log_anchor}"
                   "    if (configured_game_frame_rate() == 0u) {\n        std::cerr << \"[frame-rate] target=0 (unlimited) virtual_display=unlimited (dynamic)\\n\";\n    } else {\n        std::cerr << \"[frame-rate] target=\" << configured_game_frame_rate()\n                  << \" virtual_display=\" << virtual_display_refresh_hz() << \" Hz\\n\";\n    }" host "${host}")
    string(REPLACE "${limit_anchor}"
                   "    static bool anchored = false;\n    static std::chrono::steady_clock::time_point wall_anchor{};\n    static std::uint64_t guest_anchor = 0u;\n    static bool d76_has_work_exit = false;\n    static std::chrono::steady_clock::time_point d76_last_work_exit{};\n    struct D76LimitExitGuard {\n        ~D76LimitExitGuard() {\n            d76_last_work_exit = std::chrono::steady_clock::now();\n            d76_has_work_exit = true;\n            d76_unlimited_last_vblank_guest_us = virtual_time_us;\n        }\n    } d76_exit_guard;\n    if (!anchored) {\n        anchored = true;\n        wall_anchor = std::chrono::steady_clock::now();\n        guest_anchor = virtual_time_us;\n        return;\n    }\n\n    auto target = wall_anchor + std::chrono::microseconds(virtual_time_us - guest_anchor);\n    const auto now = std::chrono::steady_clock::now();\n    if (configured_game_frame_rate() == 0u && d76_has_work_exit) {\n        const std::uint64_t min_period = d76_unlimited_frame_has_gpu ? 250u : 1000u;\n        const auto work_us = std::chrono::duration_cast<std::chrono::microseconds>(\n            now - d76_last_work_exit).count();\n        const std::uint64_t sample_us = std::clamp<std::uint64_t>(\n            static_cast<std::uint64_t>(std::max<std::int64_t>(1, work_us)), min_period, 16683u);\n        const std::uint64_t target_period = std::max<std::uint64_t>(min_period, (sample_us * 3u) / 4u);\n        if (target_period < d76_unlimited_period_us) {\n            d76_unlimited_period_us = (d76_unlimited_period_us + target_period * 3u) / 4u;\n        } else {\n            d76_unlimited_period_us = (d76_unlimited_period_us * 3u + target_period) / 4u;\n        }\n    }" host "${host}")
    string(REPLACE "${wait_delay_anchor}"
                   "        const std::uint64_t period = virtual_vblank_period_us();\n        const std::uint32_t delay = (configured_game_frame_rate() == 0u)\n            ? static_cast<std::uint32_t>(\n                  virtual_time_us >= d76_unlimited_last_vblank_guest_us + period\n                      ? 1u\n                      : (d76_unlimited_last_vblank_guest_us + period - virtual_time_us))\n            : static_cast<std::uint32_t>(period - (virtual_time_us % period));" host "${host}")
    string(REPLACE "    next_synthetic_vblank_us = (virtual_time_us / period + 1u) * period;\n    ++display_vblank_index;\n    if (!present_vblank_frame(rt, ctx)) return true;"
                   "    ++display_vblank_index;\n    if (!present_vblank_frame(rt, ctx)) return true;\n    const std::uint64_t next_period = virtual_vblank_period_us();\n    next_synthetic_vblank_us = (configured_game_frame_rate() == 0u)\n        ? (virtual_time_us + next_period)\n        : ((virtual_time_us / next_period + 1u) * next_period);" host "${host}")
    string(REPLACE "            const std::uint64_t cap = virtual_vblank_period_us() * 4u;"
                   "            const std::uint64_t cap = std::max<std::uint64_t>(virtual_vblank_period_us() * 4u, 33366u);" host "${host}")
    string(REPLACE "    starvation_tick_microseconds = std::max<std::uint64_t>(1u, interval / 4u);"
                   "    const std::uint64_t d76_tick_div = (configured_game_frame_rate() == 0u) ? 32u : 8u;\n    const std::uint64_t d76_default_tick_us = std::max<std::uint64_t>(1u, interval / d76_tick_div);\n    starvation_tick_microseconds = std::max<std::uint64_t>(1u, parse_environment_u64(\"PSPRECOMP_TIME_TICK_US\", d76_default_tick_us));"
                   host "${host}")
    string(REPLACE "    ++display_vblank_index;\n    if (!present_vblank_frame(rt, ctx)) return true;"
                   "    ++display_vblank_index;\n    d76_main_loop_activity_epoch.fetch_add(1u, std::memory_order_relaxed);\n    if (!present_vblank_frame(rt, ctx)) return true;" host "${host}")
    string(REPLACE "${starve_anchor}"
        "bool d76_main_loop_tick_impl(psprecomp::Runtime &runtime, psprecomp::AllegrexContext &ctx) {\n    if (runtime.memory().load32(0x08C0118Cu) == 0u) {\n        ctx.set_gpr(2, 0u);\n        return true;\n    }\n    static bool d76_lod_globals_patched = false;\n    if (!d76_lod_globals_patched) {\n        d76_lod_globals_patched = true;\n        runtime.memory().store32(0x08BFEF48u, 0x43070000u);\n        runtime.memory().store32(0x08BFEF4Cu, 0x42E60000u);\n        runtime.memory().store32(0x08BFEF50u, 0x43340000u);\n        runtime.memory().store32(0x08BF9374u, 0x3F400000u);\n    }\n    if (ge_async_running() && ge_async.completion_count.load(std::memory_order_acquire) != 0u) {\n        ge_async_drain_completions();\n        if (!ge_async_check_fatal(runtime)) return false;\n        ctx.pc = 0x08A39080u;\n        if (maybe_start_pending_guest_callback(ctx)) {\n            ++psprecomp::g_runtime_thread_switch_generation_fast;\n            return false;\n        }\n    }\n    static const bool d76_idle_yield_enabled = []() {\n        const char *v = std::getenv(\"DRIVER76_IDLE_YIELD\");\n        return v == nullptr || std::strcmp(v, \"0\") != 0;\n    }();\n    static std::uint64_t last_vb = ~0ULL;\n    static std::uint64_t last_epoch = ~0ULL;\n    static std::uint32_t idle_spins = 0u;\n    const std::uint64_t cur_epoch = d76_main_loop_activity_epoch.load(std::memory_order_relaxed);\n    if (display_vblank_index != last_vb || cur_epoch != last_epoch) {\n        last_vb = display_vblank_index;\n        last_epoch = cur_epoch;\n        idle_spins = 0u;\n    } else if (d76_idle_yield_enabled && ++idle_spins >= 2u &&\n               d76_cpu_intr_enabled && thread_table.continuations.empty() &&\n               deferred_ge_callbacks.empty()) {\n        const std::uint64_t period = virtual_vblank_period_us();\n        if (period != 0u && virtual_time_us >= last_waited_vblank_us + 2u * period) {\n            const auto interrupt = find_enabled_vblank_subintr();\n            if (interrupt != sub_interrupts.end() && interrupt->second.enabled && interrupt->second.handler != 0u) {\n                if (d76_next_deadline_us <= virtual_time_us) promote_expired_delays();\n                if (thread_table.continuations.empty()) {\n                    std::uint64_t target = next_synthetic_vblank_us;\n                    if (d76_next_deadline_us > virtual_time_us && d76_next_deadline_us < target)\n                        target = d76_next_deadline_us;\n                    if (target > virtual_time_us) {\n                        virtual_time_us += std::min<std::uint64_t>(target - virtual_time_us, 2000u);\n                    }\n                    if (virtual_time_us >= d76_next_deadline_us) promote_expired_delays();\n                    if (virtual_time_us >= next_synthetic_vblank_us) {\n                        ctx.pc = 0x08A39080u;\n                        if (fire_synthetic_vblank(runtime, ctx, true)) {\n                            ++psprecomp::g_runtime_thread_switch_generation_fast;\n                            return false;\n                        }\n                    }\n                }\n                if (!thread_table.continuations.empty()) {\n                    const auto current = thread_table.threads.find(thread_table.current_uid);\n                    if (current != thread_table.threads.end() && current->second.state == ThreadState::Running) {\n                        const auto best = best_ready_thread();\n                        if (best != thread_table.continuations.end() &&\n                            thread_priority(best->uid) < thread_priority(thread_table.current_uid)) {\n                            ctx.pc = 0x08A39080u;\n                            enqueue_continuation(thread_table.current_uid, ctx);\n                            (void)activate_next_thread(ctx, \"idle-yield\");\n                            return false;\n                        }\n                    }\n                }\n            }\n        }\n    }\n    const std::uint64_t usec = virtual_time_us;\n    ctx.set_gpr(2, static_cast<std::uint32_t>(usec));\n    ctx.set_gpr(3, static_cast<std::uint32_t>(usec >> 32u));\n    return true;\n}\n\nvoid vcs_starvation_tick(psprecomp::Runtime &runtime, psprecomp::AllegrexContext &ctx) {\n    virtual_time_us += starvation_tick_microseconds;\n    if (virtual_time_us >= d76_next_deadline_us) promote_expired_delays();\n    if (ge_async_running() && ge_async.completion_count.load(std::memory_order_acquire) != 0u) {\n        ge_async_drain_completions();\n        if (!ge_async_check_fatal(runtime)) return;\n        if (maybe_start_pending_guest_callback(ctx)) {\n            ++psprecomp::g_runtime_thread_switch_generation_fast;\n            return;\n        }\n    }\n    // Fire synthetic VBlank immediately when its period elapses instead of\n    // waiting for an unrelated audio thread's sceKernelDelayThread (~11.6 ms).\n    if (d76_cpu_intr_enabled && virtual_time_us >= next_synthetic_vblank_us &&\n        fire_synthetic_vblank(runtime, ctx, true)) {\n        ++psprecomp::g_runtime_thread_switch_generation_fast;\n        return;\n    }\n    if (thread_table.continuations.empty()) return;\n\n    const auto current = thread_table.threads.find(thread_table.current_uid);\n    if (current == thread_table.threads.end() || current->second.state != ThreadState::Running) return;\n    const auto best = best_ready_thread();\n    if (best == thread_table.continuations.end()) return;"
        host "${host}")
    string(REPLACE "bool d76_achievement_toast_active() noexcept {"
                   "bool d76_main_loop_tick(psprecomp::Runtime &rt, psprecomp::AllegrexContext &ctx) noexcept {\n    return d76_main_loop_tick_impl(rt, ctx);\n}\n\nbool d76_achievement_toast_active() noexcept {" host "${host}")

    include("${CMAKE_CURRENT_FUNCTION_LIST_DIR}/Driver76Strips.cmake")
    driver76_batch_commands(host)
    set(adapted "${CMAKE_BINARY_DIR}/driver76_profile.cpp")
    file(CONFIGURE OUTPUT "${adapted}" CONTENT "${host}" @ONLY)
    get_target_property(sources PSPNative SOURCES)
    if(NOT original IN_LIST sources)
        message(FATAL_ERROR "Cannot find the generic profile in PSPNative")
    endif()
    list(REMOVE_ITEM sources "${original}")
    list(APPEND sources "${adapted}")

    # Replace the generic GTA VCS keyboard/gamepad bindings with Driver '76's
    # customizable PC keyboard/mouse controls ([Keyboard] in PSPNative.ini),
    # native mouse/right-stick on-foot camera, separate Horn (H / L3), and
    # native PSP 1:1 gamepad controls (with optional ModernControlScheme=true).
    set(orig_window "${CMAKE_SOURCE_DIR}/host/display_window.cpp")
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS
        "${orig_window}" "${src}/controls.inl" "${src}/camera.inl" "${src}/keybindings.hpp" "${src}/gamepad_bindings.hpp" "${src}/button_prompts.hpp" "${src}/monitors.hpp")
    file(READ "${orig_window}" window_src)
    string(REPLACE "#include \"vcs_vehicle_input.hpp\""
        "#include \"vcs_vehicle_input.hpp\"\n#include \"${src}/keybindings.hpp\"\n#include \"${src}/gamepad_bindings.hpp\"\n#include \"${src}/button_prompts.hpp\"\n#include \"${src}/monitors.hpp\""
        window_src "${window_src}")
    set(cam_ns_anchor "namespace vcs {\nnamespace {")
    string(FIND "${window_src}" "${cam_ns_anchor}" cam_ns_pos)
    if(cam_ns_pos EQUAL -1)
        message(FATAL_ERROR "Cannot find namespace vcs anchor in display_window.cpp")
    endif()
    file(READ "${src}/camera.inl" d76_camera_inl)
    string(REPLACE "${cam_ns_anchor}"
        "namespace vcs {\nvoid d76_audio_set_focus_muted(bool muted) noexcept;\nint d76_selected_monitor_index() noexcept;\n${d76_camera_inl}\nnamespace {\nstd::mutex g_d76_focus_mutex;\nstd::condition_variable g_d76_focus_cv;\ninline void d76_notify_focus_change() noexcept {\n    { std::lock_guard<std::mutex> lock(g_d76_focus_mutex); }\n    g_d76_focus_cv.notify_all();\n}"
        window_src "${window_src}")
    set(focus_anchor "    case WM_SETFOCUS:\n        state.focused.store(true, std::memory_order_relaxed);\n        return 0;\n    case WM_KILLFOCUS:\n        state.focused.store(false, std::memory_order_relaxed);\n        return 0;")
    set(raw_mouse_anchor "                    state.mouse_dx.fetch_add(raw->data.mouse.lLastX, std::memory_order_relaxed);\n                    state.mouse_dy.fetch_add(raw->data.mouse.lLastY, std::memory_order_relaxed);")
    set(keydown_anchor "    case WM_KEYDOWN:\n        // Escape is the pause button now that it is bound to Start, the way it\n        // is in San Andreas. Alt+F4 and the window's close box still close.\n        return 0;")
    string(FIND "${window_src}" "${keydown_anchor}" kd_pos)
    if(kd_pos EQUAL -1)
        message(FATAL_ERROR "Cannot find WM_KEYDOWN anchor in display_window.cpp")
    endif()
    string(REPLACE "${keydown_anchor}"
        "    case WM_KEYDOWN:\n        if ((wparam == VK_F1 || wparam == VK_F2) && (lparam & (1LL << 30)) == 0) {\n            d76_controls_overlay_toggle();\n        } else if (wparam == VK_F3 && (lparam & (1LL << 30)) == 0) {\n            d76_fps_overlay_toggle();\n        } else {\n            d76_notify_prompt_device(0u);\n        }\n        return 0;"
        window_src "${window_src}")
    string(REPLACE "    case WM_MOUSEWHEEL:\n        state.wheel.fetch_add(GET_WHEEL_DELTA_WPARAM(wparam) / WHEEL_DELTA,\n                              std::memory_order_relaxed);\n        return 0;"
        "    case WM_MOUSEWHEEL:\n        state.wheel.fetch_add(GET_WHEEL_DELTA_WPARAM(wparam) / WHEEL_DELTA,\n                              std::memory_order_relaxed);\n        if (state.focused.load(std::memory_order_relaxed)) {\n            d76_on_mouse_wheel(GET_WHEEL_DELTA_WPARAM(wparam));\n        }\n        return 0;"
        window_src "${window_src}")
    set(close_anchor "    case WM_CLOSE:\n        state.close_requested.store(true, std::memory_order_relaxed);\n        return 0;\n    case WM_DESTROY:\n        PostQuitMessage(0);\n        return 0;")
    set(timer_anchor "    case WM_TIMER: {\n        if (wparam != kStatusTimer) break;")
    set(setcursor_anchor "        if (LOWORD(lparam) == HTCLIENT) {\n            SetCursor(nullptr);\n            return TRUE;\n        }")
    set(startup_focus_anchor "    state.focused.store(true, std::memory_order_relaxed);\n    SetTimer(window, kStatusTimer, 250u, nullptr);")
    foreach(needle IN ITEMS "${focus_anchor}" "${raw_mouse_anchor}" "${close_anchor}" "${timer_anchor}" "${setcursor_anchor}" "${startup_focus_anchor}")
        string(FIND "${window_src}" "${needle}" cpos)
        if(cpos EQUAL -1)
            message(FATAL_ERROR "Cannot find mouse camera window anchor in display_window.cpp: ${needle}")
        endif()
    endforeach()
    string(REPLACE "${focus_anchor}"
        "    case WM_SETFOCUS:\n        state.focused.store(true, std::memory_order_release);\n        d76_audio_set_focus_muted(false);\n        if (state.configuration.fullscreen) {\n            state.mouse_captured = true;\n            d76_update_cursor_clip(window, true);\n        }\n        d76_notify_focus_change();\n        return 0;\n    case WM_KILLFOCUS:\n        state.focused.store(false, std::memory_order_release);\n        d76_audio_set_focus_muted(true);\n        state.mouse_captured = false;\n        d76_update_cursor_clip(window, false);\n        d76_camera_on_focus_lost();\n        return 0;\n    case WM_ACTIVATEAPP:\n        if (wparam == FALSE) {\n            state.focused.store(false, std::memory_order_release);\n            d76_audio_set_focus_muted(true);\n            state.mouse_captured = false;\n            d76_update_cursor_clip(window, false);\n            d76_camera_on_focus_lost();\n        } else {\n            state.focused.store(true, std::memory_order_release);\n            d76_audio_set_focus_muted(false);\n            d76_notify_focus_change();\n        }\n        return 0;\n    case WM_LBUTTONDOWN:\n    case WM_RBUTTONDOWN:\n    case WM_MBUTTONDOWN:\n        if (!state.focused.load(std::memory_order_acquire)) {\n            state.focused.store(true, std::memory_order_release);\n            d76_audio_set_focus_muted(false);\n            d76_notify_focus_change();\n        }\n        if (state.focused.load(std::memory_order_relaxed)) {\n            d76_notify_prompt_device(0u);\n            if (!state.mouse_captured) {\n                state.mouse_captured = true;\n                d76_update_cursor_clip(window, true);\n            }\n        }\n        return 0;\n    case WM_ENTERSIZEMOVE:\n        state.mouse_captured = false;\n        d76_update_cursor_clip(window, false);\n        return 0;\n    case WM_MOVE:\n    case WM_SIZE:\n        if (state.mouse_captured && state.focused.load(std::memory_order_relaxed)) {\n            d76_update_cursor_clip(window, true);\n        }\n        break;"
        window_src "${window_src}")
    string(REPLACE "${raw_mouse_anchor}"
        "${raw_mouse_anchor}\n                    d76_camera_on_raw_mouse(raw->data.mouse.lLastX, raw->data.mouse.lLastY, state.focused.load(std::memory_order_relaxed));"
        window_src "${window_src}")
    string(REPLACE "${close_anchor}"
        "    case WM_CLOSE:\n        state.mouse_captured = false;\n        d76_update_cursor_clip(window, false);\n        state.close_requested.store(true, std::memory_order_release);\n        d76_notify_focus_change();\n        return 0;\n    case WM_DESTROY:\n        state.mouse_captured = false;\n        d76_update_cursor_clip(window, false);\n        state.close_requested.store(true, std::memory_order_release);\n        d76_notify_focus_change();\n        PostQuitMessage(0);\n        return 0;"
        window_src "${window_src}")
    string(REPLACE "${timer_anchor}"
        "    case WM_TIMER: {\n        if (wparam != kStatusTimer) break;\n        if (!state.focused.load(std::memory_order_relaxed)) return 0;"
        window_src "${window_src}")
    string(REPLACE "${setcursor_anchor}"
        "        if (LOWORD(lparam) == HTCLIENT && state.focused.load(std::memory_order_relaxed)) {\n            SetCursor(nullptr);\n            return TRUE;\n        }"
        window_src "${window_src}")
    string(REPLACE "${startup_focus_anchor}"
        "    state.focused.store(true, std::memory_order_release);\n    d76_audio_set_focus_muted(false);\n    if (state.configuration.fullscreen) {\n        state.mouse_captured = true;\n        d76_update_cursor_clip(window, true);\n    }\n    d76_notify_focus_change();\n    SetTimer(window, kStatusTimer, 250u, nullptr);"
        window_src "${window_src}")
    # Fall through to XInput if SDL3 port_input initializes with no connected pad,
    # and forward Left Stick click (PORT_BTN_LS -> XInput 0x0040) for Horn.
    set(sdl_fallback_from "        port_input_pad(0, &p);\n        if (!p.connected) return false;")
    set(sdl_fallback_end "        shaped = true;\n        return true;\n    }")
    string(FIND "${window_src}" "${sdl_fallback_from}" sfirst)
    string(FIND "${window_src}" "${sdl_fallback_end}" slast)
    if(sfirst EQUAL -1 OR slast LESS_EQUAL sfirst)
        message(FATAL_ERROR "Cannot find SDL3 port_input pad reader in display_window.cpp")
    endif()
    string(REPLACE "{PORT_BTN_LEFT, kPadDpadLeft}, {PORT_BTN_RIGHT, kPadDpadRight}};"
        "{PORT_BTN_LEFT, kPadDpadLeft}, {PORT_BTN_RIGHT, kPadDpadRight}, {PORT_BTN_LS, 0x0040u}, {PORT_BTN_RS, 0x0080u}};"
        window_src "${window_src}")
    string(REPLACE "${sdl_fallback_from}" "        port_input_pad(0, &p);\n        if (p.connected) {\n            g_d76_pad_is_sony.store(d76::is_sony_controller(p.name, p.guid), std::memory_order_relaxed);" window_src "${window_src}")
    string(REPLACE "${sdl_fallback_end}" "        shaped = true;\n        return true;\n        }\n    }\n    g_d76_pad_is_sony.store(false, std::memory_order_relaxed);" window_src "${window_src}")
    set(kb_start "constexpr KeyBinding kKeyBindings[] = {")
    set(kb_end "// WASD drives the analog stick rather than the D-pad")
    string(FIND "${window_src}" "${kb_start}" kfirst)
    string(FIND "${window_src}" "${kb_end}" klast)
    if(kfirst EQUAL -1 OR klast LESS_EQUAL kfirst)
        message(FATAL_ERROR "Cannot find keyboard bindings in PSPRecomp display_window.cpp")
    endif()
    string(SUBSTRING "${window_src}" 0 ${kfirst} kbefore)
    string(SUBSTRING "${window_src}" ${klast} -1 kafter)
    file(READ "${src}/controls.inl" controls_inl)
    set(window_src "${kbefore}${controls_inl}\n${kafter}")
    set(kb_poll_anchor "    if (!state.focused.load(std::memory_order_relaxed)) return publish();\n\n    for (const KeyBinding &binding : kKeyBindings)\n        if (key_down(binding.virtual_key)) input.buttons |= binding.psp_button;\n    for (const KeyBinding &binding : kMouseBindings)\n        if (key_down(binding.virtual_key)) input.buttons |= binding.psp_button;")
    string(FIND "${window_src}" "${kb_poll_anchor}" kp_pos)
    if(kp_pos EQUAL -1)
        message(FATAL_ERROR "Cannot find keyboard poll block in display_window.cpp")
    endif()
    string(REPLACE "${kb_poll_anchor}"
        "    if (!state.focused.load(std::memory_order_relaxed)) { g_d76_horn_down.store(false, std::memory_order_relaxed); g_d76_veh_reload_down.store(false, std::memory_order_relaxed); d76_note_live_input(false, 0u); d76_camera_set_pad_state(0.0f, 0.0f, false); return publish(); }\n\n    bool d76_horn = false;\n    bool d76_veh_reload = false;\n    float d76_pad_rx = 0.0f;\n    float d76_pad_ry = 0.0f;\n    d76_apply_keyboard_bindings(input, d76_horn, d76_veh_reload);"
        window_src "${window_src}")
    string(REPLACE "if (!display_window_enabled()) return publish();"
        "if (!display_window_enabled()) { g_d76_horn_down.store(false, std::memory_order_relaxed); g_d76_veh_reload_down.store(false, std::memory_order_relaxed); d76_note_live_input(false, 0u); d76_camera_set_pad_state(0.0f, 0.0f, false); return publish(); }"
        window_src "${window_src}")
    string(REPLACE "if (!state.ready.load(std::memory_order_acquire)) return publish();"
        "if (!state.ready.load(std::memory_order_acquire)) { g_d76_horn_down.store(false, std::memory_order_relaxed); g_d76_veh_reload_down.store(false, std::memory_order_relaxed); d76_note_live_input(false, 0u); d76_camera_set_pad_state(0.0f, 0.0f, false); return publish(); }"
        window_src "${window_src}")
    set(move_start "    int move_x = 0;\n    int move_y = 0;\n    if (key_down(kMoveLeft)) move_x -= 1;\n    if (key_down(kMoveRight)) move_x += 1;\n    if (!driving) {\n        if (key_down(kMoveForward)) move_y -= 1;\n        if (key_down(kMoveBack)) move_y += 1;\n    } else {")
    set(drive_anchor "    input.accelerate = key_down(kMoveForward);\n    input.brake = key_down(kMoveBack);\n    // Left Alt is San Andreas' walk modifier: half deflection instead of full.\n    const int reach = key_down(VK_LMENU) ? 60 : 127;")
    string(FIND "${window_src}" "${move_start}" m_pos)
    string(FIND "${window_src}" "${drive_anchor}" d_pos)
    if(m_pos EQUAL -1 OR d_pos EQUAL -1)
        message(FATAL_ERROR "Cannot find movement/drive input hook in display_window.cpp")
    endif()
    string(REPLACE "${move_start}"
        "    const auto &d76_kb = d76_key_bindings();\n    const int kFwd = d76_kb[d76::KeyAction::MoveForward];\n    const int kBack = d76_kb[d76::KeyAction::MoveBack];\n    const int kLeft = d76_kb[d76::KeyAction::MoveLeft];\n    const int kRight = d76_kb[d76::KeyAction::MoveRight];\n    int move_x = 0;\n    int move_y = 0;\n    if (kLeft > 0 && key_down(kLeft)) move_x -= 1;\n    if (kRight > 0 && key_down(kRight)) move_x += 1;\n    if (!driving) {\n        if (kFwd > 0 && key_down(kFwd)) move_y -= 1;\n        if (kBack > 0 && key_down(kBack)) move_y += 1;\n    } else {"
        window_src "${window_src}")
    string(REPLACE "${drive_anchor}"
        "    input.accelerate = (kFwd > 0 && key_down(kFwd));\n    input.brake = (kBack > 0 && key_down(kBack));\n    if (input.accelerate) input.buttons |= kPspCross;\n    if (input.brake && (!key_down(VK_LSHIFT) || d76::key_bindings_contains(d76_kb, VK_LSHIFT)) && (!key_down(VK_LMENU) || d76::key_bindings_contains(d76_kb, VK_LMENU))) input.buttons |= kPspSquare;\n    const int reach = (!d76::key_bindings_contains(d76_kb, VK_LMENU) && key_down(VK_LMENU)) ? 60 : 127;"
        window_src "${window_src}")
    set(pad_btns_start "            if (b & kPadA) input.buttons |= kPspCross;")
    set(pad_btns_end "            if (b & kPadDpadRight) input.buttons |= kPspRight;")
    string(FIND "${window_src}" "${pad_btns_start}" pb_first)
    string(FIND "${window_src}" "${pad_btns_end}" pb_last)
    if(pb_first EQUAL -1 OR pb_last LESS_EQUAL pb_first)
        message(FATAL_ERROR "Cannot find gamepad button block in display_window.cpp")
    endif()
    string(LENGTH "${pad_btns_end}" pb_len)
    math(EXPR pb_end "${pb_last} + ${pb_len}")
    string(SUBSTRING "${window_src}" 0 ${pb_first} pb_before)
    string(SUBSTRING "${window_src}" ${pb_end} -1 pb_after)
    set(window_src "${pb_before}            d76_apply_gamepad_bindings(input, b, pad.gamepad.left_trigger, pad.gamepad.right_trigger, driving, d76_horn, d76_veh_reload);${pb_after}")
    string(REPLACE "const int dead_zone = shaped ? 0 : 7849;"
        "const int dead_zone = shaped ? 0 : (d76_gamepad_config().deadzone_pct * 32767 / 100);"
        window_src "${window_src}")
    set(pad_cam_anchor "            const int camera_x = stick_to_psp(pad.gamepad.rx, false, dead_zone) - 128;\n            int camera_y = stick_to_psp(pad.gamepad.ry, false, dead_zone) - 128;")
    string(FIND "${window_src}" "${pad_cam_anchor}" pc_pos)
    if(pc_pos EQUAL -1)
        message(FATAL_ERROR "Cannot find gamepad right-stick camera block in display_window.cpp")
    endif()
    string(REPLACE "${pad_cam_anchor}"
        "${pad_cam_anchor}\n            d76_pad_rx = static_cast<float>(std::clamp(camera_x, -127, 127)) / 127.0f;\n            d76_pad_ry = static_cast<float>(std::clamp(camera_y, -127, 127)) / 127.0f;\n            if (camera_x != 0 || camera_y != 0 || std::abs(pad.gamepad.lx) > 8000 || std::abs(pad.gamepad.ly) > 8000) {\n                d76_notify_prompt_device(g_d76_pad_is_sony.load(std::memory_order_relaxed) ? 2u : 1u);\n            }"
        window_src "${window_src}")
    set(end_input_anchor "    return publish();\n}\n\nbool display_window_close_requested() {")
    string(FIND "${window_src}" "${end_input_anchor}" ei_pos)
    if(ei_pos EQUAL -1)
        message(FATAL_ERROR "Cannot find display_window_input tail in display_window.cpp")
    endif()
    string(REPLACE "${end_input_anchor}"
        "    g_d76_horn_down.store(d76_horn, std::memory_order_relaxed);\n    g_d76_veh_reload_down.store(d76_veh_reload, std::memory_order_relaxed);\n    d76_camera_set_pad_state(d76_pad_rx, d76_pad_ry, input.accelerate || input.brake || input.analog_x != 128u);\n    return publish();\n}\n\nbool d76_horn_down() noexcept {\n    return g_d76_horn_down.load(std::memory_order_relaxed);\n}\n\nbool d76_veh_reload_down() noexcept {\n    return g_d76_veh_reload_down.load(std::memory_order_relaxed);\n}\n\nbool d76_wait_while_unfocused() noexcept {\n    if (!display_window_enabled()) return false;\n    WindowState &state = window_state();\n    if (!state.ready.load(std::memory_order_acquire)) return false;\n    if (state.focused.load(std::memory_order_acquire) ||\n        state.close_requested.load(std::memory_order_acquire)) {\n        return false;\n    }\n    std::unique_lock<std::mutex> lock(g_d76_focus_mutex);\n    while (!state.focused.load(std::memory_order_acquire) &&\n           !state.close_requested.load(std::memory_order_acquire)) {\n        g_d76_focus_cv.wait_for(lock, std::chrono::milliseconds(50), [&state] {\n            return state.focused.load(std::memory_order_acquire) ||\n                   state.close_requested.load(std::memory_order_acquire);\n        });\n        if (!state.focused.load(std::memory_order_acquire) &&\n            !state.close_requested.load(std::memory_order_acquire)) {\n            const HWND hwnd = state.window.load(std::memory_order_acquire);\n            if (hwnd != nullptr && GetForegroundWindow() == hwnd) {\n                state.focused.store(true, std::memory_order_release);\n                d76_audio_set_focus_muted(false);\n                break;\n            }\n        }\n    }\n    return true;\n}\n\nbool display_window_close_requested() {"
        window_src "${window_src}")
    string(REPLACE "bool display_window_close_requested() { return false; }"
        "bool d76_wait_while_unfocused() noexcept { return false; }\nbool display_window_close_requested() { return false; }"
        window_src "${window_src}")
    set(trig_start "if (!driving) {\n                if (pad.gamepad.left_trigger > 64u) input.buttons |= kPspLTrigger;\n                if (pad.gamepad.right_trigger > 64u) input.buttons |= kPspRTrigger;\n            }")
    set(trig_end "if (pad.gamepad.right_trigger > 64u) input.accelerate = true;\n            if (pad.gamepad.left_trigger > 64u) input.brake = true;")
    string(FIND "${window_src}" "${trig_start}" tfirst)
    string(FIND "${window_src}" "${trig_end}" tlast)
    if(tfirst EQUAL -1 OR tlast LESS_EQUAL tfirst)
        message(FATAL_ERROR "Cannot find gamepad trigger block in display_window.cpp")
    endif()
    string(LENGTH "${trig_end}" tlen)
    math(EXPR tend "${tlast} + ${tlen}")
    string(SUBSTRING "${window_src}" 0 ${tfirst} tbefore)
    string(SUBSTRING "${window_src}" ${tend} -1 tafter)
    set(window_src "${tbefore}// Trigger actions are handled by d76_apply_gamepad_bindings().${tafter}")
    set(mon_size_anchor "    const int desktop_width = std::max(1, GetSystemMetrics(SM_CXSCREEN));\n    const int desktop_height = std::max(1, GetSystemMetrics(SM_CYSCREEN));")
    set(mon_pos_anchor "    int window_x = 0;\n    int window_y = 0;\n    if (!state.configuration.fullscreen) {")
    set(mon_work_anchor "        RECT work{0, 0, GetSystemMetrics(SM_CXSCREEN), GetSystemMetrics(SM_CYSCREEN)};\n        SystemParametersInfoW(SPI_GETWORKAREA, 0, &work, 0);")
    set(mon_winxy_anchor "        window_x = static_cast<int>(work.left);\n        window_y = static_cast<int>(work.top);")
    foreach(needle IN ITEMS "${mon_size_anchor}" "${mon_pos_anchor}" "${mon_work_anchor}" "${mon_winxy_anchor}")
        string(FIND "${window_src}" "${needle}" mpos)
        if(mpos EQUAL -1)
            message(FATAL_ERROR "Cannot find multi-monitor anchor in display_window.cpp: ${needle}")
        endif()
    endforeach()
    string(REPLACE "${mon_size_anchor}"
        "    const d76::MonitorInfo d76_mon = d76::resolve_monitor(d76_selected_monitor_index());\n    const int desktop_width = d76_mon.width();\n    const int desktop_height = d76_mon.height();"
        window_src "${window_src}")
    string(REPLACE "${mon_pos_anchor}"
        "    const d76::MonitorInfo d76_mon = d76::resolve_monitor(d76_selected_monitor_index());\n    int window_x = static_cast<int>(d76_mon.rect.left);\n    int window_y = static_cast<int>(d76_mon.rect.top);\n    if (!state.configuration.fullscreen) {"
        window_src "${window_src}")
    string(REPLACE "${mon_work_anchor}"
        "        RECT work = d76_mon.work;"
        window_src "${window_src}")
    string(REPLACE "${mon_winxy_anchor}"
        "        const int d76_win_w = bounds.right - bounds.left;\n        const int d76_win_h = bounds.bottom - bounds.top;\n        window_x = static_cast<int>(work.left) + std::max(0, static_cast<int>(work.right - work.left) - d76_win_w) / 2;\n        window_y = static_cast<int>(work.top) + std::max(0, static_cast<int>(work.bottom - work.top) - d76_win_h) / 2;"
        window_src "${window_src}")
    set(icon_anchor "    window_class.lpszClassName = L\"PSPNativeDisplay\";")
    string(FIND "${window_src}" "${icon_anchor}" icon_pos)
    if(NOT icon_pos EQUAL -1)
        string(REPLACE "${icon_anchor}"
            "    window_class.hIcon = static_cast<HICON>(LoadImageW(instance, MAKEINTRESOURCEW(1), IMAGE_ICON, GetSystemMetrics(SM_CXICON), GetSystemMetrics(SM_CYICON), LR_DEFAULTCOLOR));\n    window_class.hIconSm = static_cast<HICON>(LoadImageW(instance, MAKEINTRESOURCEW(1), IMAGE_ICON, GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON), LR_DEFAULTCOLOR));\n${icon_anchor}"
            window_src "${window_src}")
    endif()
    # Avoid UTF-8 em-dash mojibake in the Win32 title bar when compiled without /utf-8.
    string(REPLACE "L\" — \"" "L\" - \"" window_src "${window_src}")
    string(REPLACE "L\" — stopped" "L\" - stopped" window_src "${window_src}")
    set(adapted_window "${CMAKE_BINARY_DIR}/driver76_display_window.cpp")
    file(CONFIGURE OUTPUT "${adapted_window}" CONTENT "${window_src}" @ONLY)
    set_source_files_properties("${adapted_window}" PROPERTIES OBJECT_DEPENDS
        "${src}/camera.inl;${src}/keybindings.hpp;${src}/gamepad_bindings.hpp;${src}/button_prompts.hpp")
    if(NOT orig_window IN_LIST sources)
        message(FATAL_ERROR "Cannot find display_window.cpp in PSPNative")
    endif()
    list(REMOVE_ITEM sources "${orig_window}")
    list(APPEND sources "${adapted_window}")
    if(WIN32)
        set(runtime_rc "${CMAKE_CURRENT_FUNCTION_LIST_DIR}/../src/driver76.rc")
        set(runtime_ico "${CMAKE_CURRENT_FUNCTION_LIST_DIR}/../assets/driver76.ico")
        if(EXISTS "${runtime_rc}" AND EXISTS "${runtime_ico}")
            set_source_files_properties("${runtime_rc}" PROPERTIES OBJECT_DEPENDS "${runtime_ico}")
            list(APPEND sources "${runtime_rc}")
        endif()
    endif()
    # Always flush runtime_log_error() immediately even when FlushEveryLine=false,
    # so fatal stops, exceptions, and GE warnings are never lost in an unflushed buffer.
    set(orig_log "${CMAKE_SOURCE_DIR}/host/vcs_runtime_log.cpp")
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${orig_log}")
    file(READ "${orig_log}" log_src)
    set(log_err_anchor "void runtime_log_error(std::string_view category, std::string_view message) {\n    std::ostringstream out;\n    out << category << \": \" << message;\n    runtime_log_line(out.str());\n}")
    string(FIND "${log_src}" "${log_err_anchor}" lpos)
    if(lpos EQUAL -1)
        message(FATAL_ERROR "Cannot find runtime_log_error in vcs_runtime_log.cpp")
    endif()
    string(REPLACE "${log_err_anchor}" [=[void runtime_log_error(std::string_view category, std::string_view message) {
    RuntimeLogState &s = state();
    std::lock_guard<std::mutex> guard(s.mutex);
    if (!s.enabled || !s.file.is_open()) return;
    s.file << '[' << timestamp_now() << "] " << category << ": " << message << '\n';
    s.file.flush();
}]=] log_src "${log_src}")
    set(adapted_log "${CMAKE_BINARY_DIR}/driver76_vcs_runtime_log.cpp")
    file(CONFIGURE OUTPUT "${adapted_log}" CONTENT "${log_src}" @ONLY)
    if(orig_log IN_LIST sources)
        list(REMOVE_ITEM sources "${orig_log}")
        list(APPEND sources "${adapted_log}")
    endif()

    # Log runtime stop reasons, C++ exceptions, and std::terminate into PSPNative.log
    # (always flushed + closed cleanly), and remove the finite 4-billion dispatch cap
    # so long play sessions cannot terminate after a few minutes of gameplay.
    set(orig_main "${CMAKE_SOURCE_DIR}/host/main.cpp")
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${orig_main}")
    file(READ "${orig_main}" main_src)
    set(disp_anchor "    constexpr std::uint64_t default_limit = 4'000'000'000ull;")
    set(seh_anchor "    SetUnhandledExceptionFilter(&vcs_unhandled_exception_filter);")
    set(stop_anchor "        std::cout << \"Runtime stopped: \" << runtime.stop_reason() << \"\\n\";")
    set(ret_anchor "        return runtime.stop_reason().empty() ? 0 : 4;")
    set(exc_anchor "        std::cerr << \"PSPNative error: \" << e.what() << \"\\n\";")
    foreach(needle IN ITEMS "${disp_anchor}" "${seh_anchor}" "${stop_anchor}" "${ret_anchor}" "${exc_anchor}")
        string(FIND "${main_src}" "${needle}" mpos)
        if(mpos EQUAL -1)
            message(FATAL_ERROR "Cannot find anchor in host/main.cpp: ${needle}")
        endif()
    endforeach()
    string(REPLACE "#include <sstream>" "#include <exception>\n#include <sstream>" main_src "${main_src}")
    string(REPLACE "${disp_anchor}"
        "    constexpr std::uint64_t default_limit = std::numeric_limits<std::uint64_t>::max();"
        main_src "${main_src}")
    string(REPLACE "${seh_anchor}" [=[    SetUnhandledExceptionFilter(&vcs_unhandled_exception_filter);
    std::set_terminate([]() noexcept {
        std::string msg = "std::terminate called";
        if (const auto ep = std::current_exception()) {
            try { std::rethrow_exception(ep); }
            catch (const std::exception &e) { msg += std::string(": ") + e.what(); }
            catch (...) { msg += ": unknown exception"; }
        }
        char regs[160]{};
        std::snprintf(regs, sizeof(regs), " uid=%d dispatch=0x%08x",
                      psprecomp::runtime_thread_uid(), psprecomp::runtime_dispatch_pc());
        msg += regs;
        vcs::runtime_log_error("terminate", msg);
        vcs::runtime_log_shutdown();
        wchar_t module_path[32768]{};
        const DWORD module_len = GetModuleFileNameW(nullptr, module_path, 32768u);
        const std::filesystem::path output = module_len != 0u
            ? std::filesystem::path(module_path).parent_path() / L"PSPNative_crash.txt"
            : std::filesystem::path(L"PSPNative_crash.txt");
        FILE *file = nullptr;
        _wfopen_s(&file, output.c_str(), L"wb");
        if (file != nullptr) {
            std::fprintf(file, "PSPNative terminate\r\n%s\r\n", msg.c_str());
            std::fflush(file);
            std::fclose(file);
        }
        std::abort();
    });]=] main_src "${main_src}")
    string(REPLACE "${stop_anchor}"
        "${stop_anchor}\n        if (!runtime.stop_reason().empty()) {\n            const auto &c = runtime.cpu();\n            char regs[160]{};\n            std::snprintf(regs, sizeof(regs), \" uid=%d dispatch=0x%08x pc=0x%08x ra=0x%08x sp=0x%08x\",\n                          psprecomp::runtime_thread_uid(), psprecomp::runtime_dispatch_pc(), c.pc, c.gpr[31], c.gpr[29]);\n            vcs::runtime_log_error(\"runtime stop\", runtime.stop_reason() + regs);\n        }"
        main_src "${main_src}")
    string(REPLACE "${ret_anchor}"
        "        vcs::runtime_log_shutdown();\n${ret_anchor}"
        main_src "${main_src}")
    string(REPLACE "${exc_anchor}"
        "${exc_anchor}\n        vcs::runtime_log_error(\"exception\", e.what());\n        vcs::runtime_log_shutdown();"
        main_src "${main_src}")
    set(adapted_main "${CMAKE_BINARY_DIR}/driver76_main.cpp")
    file(CONFIGURE OUTPUT "${adapted_main}" CONTENT "${main_src}" @ONLY)
    if(NOT orig_main IN_LIST sources)
        message(FATAL_ERROR "Cannot find main.cpp in PSPNative")
    endif()
    list(REMOVE_ITEM sources "${orig_main}")
    list(APPEND sources "${adapted_main}")

    # Allow the game's input bindings and Display.Monitor
    # in PSPNative.ini without warnings, and resolve Desktop resolutions against
    # the user's selected monitor.
    set(orig_cfg "${CMAKE_SOURCE_DIR}/host/vcs_config.cpp")
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${orig_cfg}" "${src}/monitors.hpp")
    file(READ "${orig_cfg}" cfg_src)
    set(cfg_anchor "section == \"simulate hdr\") {")
    set(cfg_ctrl_anchor "    if (key == \"invertcameray\") {")
    set(cfg_disp_anchor "    if (key == \"showfps\" || key == \"fpscounter\") {")
    set(cfg_fps_anchor "    if (key == \"framerate\" || key == \"fps\" || key == \"targetfps\") {\n        std::uint32_t frame_rate = 0u;\n        if (!parse_u32(value, 30u, 240u, frame_rate) ||\n            (frame_rate != 30u && frame_rate != 60u && frame_rate != 120u &&\n             frame_rate != 200u && frame_rate != 240u)) {\n            warning(config, line, \"Timing.FrameRate expects 30, 60, 120, 200 or 240\");\n            return;\n        }\n        config.timing.frame_rate = frame_rate;\n        return;\n    }")
    set(cfg_surf_anchor "        return {static_cast<std::uint32_t>(std::max(320, GetSystemMetrics(SM_CXSCREEN))),\n                static_cast<std::uint32_t>(std::max(180, GetSystemMetrics(SM_CYSCREEN)))};")
    set(cfg_int_anchor "        return {static_cast<std::uint32_t>(std::max(480, GetSystemMetrics(SM_CXSCREEN))),\n                static_cast<std::uint32_t>(std::max(272, GetSystemMetrics(SM_CYSCREEN)))};")
    foreach(needle IN ITEMS "${cfg_anchor}" "${cfg_ctrl_anchor}" "${cfg_disp_anchor}" "${cfg_fps_anchor}" "${cfg_surf_anchor}" "${cfg_int_anchor}")
        string(FIND "${cfg_src}" "${needle}" cfg_pos)
        if(cfg_pos EQUAL -1)
            message(FATAL_ERROR "Cannot find anchor in vcs_config.cpp: ${needle}")
        endif()
    endforeach()
    string(REPLACE "#include \"vcs_config.hpp\""
        "#include \"vcs_config.hpp\"\n#include \"${src}/monitors.hpp\"\nnamespace vcs {\nnamespace { int g_d76_monitor_index = -1; }\nint d76_selected_monitor_index() noexcept {\n    if (const char *env = std::getenv(\"DRIVER76_MONITOR\"); env && *env) {\n        char *end = nullptr;\n        const long v = std::strtol(env, &end, 10);\n        if (end != env && *end == '\\0' && v >= -1 && v <= 64) return static_cast<int>(v);\n    }\n    return g_d76_monitor_index;\n}\n}"
        cfg_src "${cfg_src}")
    string(REPLACE "${cfg_anchor}" "section == \"simulate hdr\" || section == \"keyboard\" || section == \"gamepad\") {" cfg_src "${cfg_src}")
    string(REPLACE "${cfg_ctrl_anchor}"
        "    if (key == \"controlsoverlay\" || key == \"gamepaddeadzone\" || key == \"buttonprompts\" || key == \"promptstyle\" || key == \"iconosbotones\") return;\n${cfg_ctrl_anchor}"
        cfg_src "${cfg_src}")
    string(REPLACE "${cfg_disp_anchor}"
        "    if (key == \"monitor\" || key == \"display\") {\n        char *end = nullptr;\n        const long idx = std::strtol(trim_copy(value).c_str(), &end, 10);\n        if (end != nullptr && *end == 0 && idx >= -1 && idx <= 64) g_d76_monitor_index = static_cast<int>(idx);\n        return;\n    }\n${cfg_disp_anchor}"
        cfg_src "${cfg_src}")
    string(REPLACE "${cfg_fps_anchor}"
        "    if (key == \"framerate\" || key == \"fps\" || key == \"targetfps\") {\n        const std::string low = lowercase_copy(trim_copy(value));\n        if (low == \"0\" || low == \"unlimited\" || low == \"uncapped\" || low == \"off\") {\n            config.timing.frame_rate = 0u;\n            return;\n        }\n        std::uint32_t frame_rate = 0u;\n        if (!parse_u32(value, 30u, 240u, frame_rate) ||\n            (frame_rate != 30u && frame_rate != 60u && frame_rate != 120u &&\n             frame_rate != 200u && frame_rate != 240u)) {\n            warning(config, line, \"Timing.FrameRate expects 0 (Unlimited), 30, 60, 120, 200 or 240\");\n            return;\n        }\n        config.timing.frame_rate = frame_rate;\n        return;\n    }"
        cfg_src "${cfg_src}")
    string(REPLACE "${cfg_surf_anchor}"
        "        const d76::MonitorInfo m = d76::resolve_monitor(d76_selected_monitor_index());\n        return {static_cast<std::uint32_t>(std::max(320, m.width())),\n                static_cast<std::uint32_t>(std::max(180, m.height()))};"
        cfg_src "${cfg_src}")
    string(REPLACE "${cfg_int_anchor}"
        "        const d76::MonitorInfo m = d76::resolve_monitor(d76_selected_monitor_index());\n        return {static_cast<std::uint32_t>(std::max(480, m.width())),\n                static_cast<std::uint32_t>(std::max(272, m.height()))};"
        cfg_src "${cfg_src}")
    set(adapted_cfg "${CMAKE_BINARY_DIR}/driver76_vcs_config.cpp")
    file(CONFIGURE OUTPUT "${adapted_cfg}" CONTENT "${cfg_src}" @ONLY)
    if(orig_cfg IN_LIST sources)
        list(REMOVE_ITEM sources "${orig_cfg}")
        list(APPEND sources "${adapted_cfg}")
    endif()

    # Resolve generated unit span dynamically from generated_unit_0000.cpp so
    # controller & camera hooks work cleanly at any unit size (0x1000..0x8000).
    set(d76_unit_base 142622720) # 0x08804000
    set(d76_unit_span 4096)
    set(d76_gen_dir "")
    foreach(s IN LISTS sources)
        if(s MATCHES "generated_unit_0000\\.cpp$")
            get_filename_component(d76_gen_dir "${s}" DIRECTORY)
            file(STRINGS "${s}" d76_reg_line REGEX "register_generated_unit\\(0u,")
            if(d76_reg_line MATCHES "register_generated_unit\\(0u, 0x([0-9A-Fa-f]+)u, ([0-9]+)u,")
                set(d76_unit_span "${CMAKE_MATCH_2}")
            endif()
            break()
        endif()
    endforeach()
    if(d76_gen_dir)
        file(MAKE_DIRECTORY "${CMAKE_BINARY_DIR}/d76_gen")
        target_include_directories(PSPNative PRIVATE "${d76_gen_dir}")
        macro(d76_unit_for_addr addr out_idx)
            math(EXPR _d76_u "(${addr} - ${d76_unit_base}) / ${d76_unit_span}")
            if(_d76_u LESS 10)
                set(${out_idx} "000${_d76_u}")
            elseif(_d76_u LESS 100)
                set(${out_idx} "00${_d76_u}")
            elseif(_d76_u LESS 1000)
                set(${out_idx} "0${_d76_u}")
            else()
                set(${out_idx} "${_d76_u}")
            endif()
        endmacro()
        macro(d76_load_unit uid)
            if(NOT DEFINED d76_patched_unit_${uid})
                set(_d76_orig "${d76_gen_dir}/generated_unit_${uid}.cpp")
                set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${_d76_orig}")
                file(READ "${_d76_orig}" d76_patched_unit_${uid})
                list(APPEND d76_patched_unit_ids "${uid}")
            endif()
        endmacro()
        set(d76_patched_unit_ids "")

        if(DRIVER76_DISC_ID STREQUAL "ULUS10235")
            set(d76_addr_ctrl          "08A2B4E4")
            set(d76_addr_beacon1       "08948878")
            set(d76_addr_beacon1_inner "08948884")
            set(d76_addr_beacon2       "0893C920")
            set(d76_addr_cam_char      "08A12E5C")
            set(d76_addr_cam_yaw_init  "08A13F50")
            set(d76_addr_cam_yaw       "08A13F38")
            set(d76_addr_cam_pitch     "08A10640")
            set(d76_addr_cam_axis      "08A106C8")
            set(d76_addr_cam_axis_ret  "08A106D8")
            set(d76_addr_mainloop      "08A39030")
            set(d76_addr_mainloop_ret  "08A39038")
            set(d76_addr_mainloop_tgt  "08A91D64")
            set(d76_addr_proplod       "0896EAF0")
            set(d76_addr_peddist       "08881374")
            set(d76_addr_pedinit       "0896DCB4")
        else()
            set(d76_addr_ctrl          "08A2B534")
            set(d76_addr_beacon1       "0894889C")
            set(d76_addr_beacon1_inner "089488A8")
            set(d76_addr_beacon2       "0893C944")
            set(d76_addr_cam_char      "08A12EAC")
            set(d76_addr_cam_yaw_init  "08A13FA0")
            set(d76_addr_cam_yaw       "08A13F88")
            set(d76_addr_cam_pitch     "08A10690")
            set(d76_addr_cam_axis      "08A10718")
            set(d76_addr_cam_axis_ret  "08A10728")
            set(d76_addr_mainloop      "08A39080")
            set(d76_addr_mainloop_ret  "08A39088")
            set(d76_addr_mainloop_tgt  "08A91DE4")
            set(d76_addr_proplod       "0896EB14")
            set(d76_addr_peddist       "08881374")
            set(d76_addr_pedinit       "0896DCD8")
        endif()

        # Feed Driver '76's PS2 controller struct with raw mouse /
        # gamepad right-stick camera floats and dedicated BUTTON_LEFT_THUMB horn.
        d76_unit_for_addr(0x${d76_addr_ctrl} d76_ctrl_uid)
        d76_load_unit("${d76_ctrl_uid}")
        set(u68_hdr "#include <limits>")
        set(u68_anchor "L_${d76_addr_ctrl}:\n    d76_gpr[2] = (d76_gpr[18] | 0u);")
        string(FIND "${d76_patched_unit_${d76_ctrl_uid}}" "${u68_anchor}" u68_pos)
        if(u68_pos EQUAL -1)
            message(FATAL_ERROR "Cannot find controller update hook L_${d76_addr_ctrl} in generated_unit_${d76_ctrl_uid}.cpp")
        endif()
        string(REPLACE "${u68_hdr}"
            "${u68_hdr}\n#include <algorithm>\nnamespace vcs { int vcs_camera_axis_x() noexcept; int vcs_camera_axis_y() noexcept; bool d76_horn_down() noexcept; bool d76_veh_reload_down() noexcept; }"
            d76_patched_unit_${d76_ctrl_uid} "${d76_patched_unit_${d76_ctrl_uid}}")
        string(REPLACE "${u68_anchor}" "L_${d76_addr_ctrl}:
    {
        const std::uint8_t d76_horn_val = vcs::d76_horn_down() ? 255u : 0u;
        aot_mem.aot_store8(d76_gpr[17] + 128u, d76_horn_val);
        aot_mem.aot_store8(d76_gpr[17] + 166u, d76_horn_val);
        const std::uint8_t d76_veh_reload_val = vcs::d76_veh_reload_down() ? 255u : 0u;
        aot_mem.aot_store8(d76_gpr[17] + 129u, d76_veh_reload_val);
        aot_mem.aot_store8(d76_gpr[17] + 167u, d76_veh_reload_val);
        const float d76_rx = std::clamp(static_cast<float>(vcs::vcs_camera_axis_x()) / 127.0f, -1.0f, 1.0f);
        const float d76_ry = std::clamp(static_cast<float>(vcs::vcs_camera_axis_y()) / 127.0f, -1.0f, 1.0f);
        const std::uint32_t d76_rxb = __builtin_bit_cast(std::uint32_t, d76_rx);
        const std::uint32_t d76_ryb = __builtin_bit_cast(std::uint32_t, d76_ry);
        aot_mem.aot_store32(d76_gpr[17] + 60u, d76_rxb);
        aot_mem.aot_store32(d76_gpr[17] + 64u, d76_ryb);
        aot_mem.aot_store32(d76_gpr[17] + 76u, d76_rxb);
        aot_mem.aot_store32(d76_gpr[17] + 80u, d76_ryb);
    }
    d76_gpr[2] = (d76_gpr[18] | 0u);"
            d76_patched_unit_${d76_ctrl_uid} "${d76_patched_unit_${d76_ctrl_uid}}")

        # Make the yellow objective indicator circle / marker pulse timers
        # frame-rate independent: both add a fixed 0.1f per rendered frame
        # assuming 30 FPS PSP, causing rapid flickering at 150-400 FPS.
        d76_unit_for_addr(0x${d76_addr_beacon1} d76_beacon1_uid)
        d76_load_unit("${d76_beacon1_uid}")
        set(beacon1_anchor "L_${d76_addr_beacon1_inner}:\n    d76_fpr[13] = __builtin_bit_cast(float, aot_mem.aot_load32(d76_gpr[4] + static_cast<std::uint32_t>(56)));\n    d76_gpr[6] = (d76_gpr[6] | 52429u);\n    d76_fpr[12] = __builtin_bit_cast(float, d76_gpr[6]);")
        string(FIND "${d76_patched_unit_${d76_beacon1_uid}}" "${beacon1_anchor}" b1_pos)
        if(b1_pos EQUAL -1)
            message(FATAL_ERROR "Cannot find objective marker pulse anchor L_${d76_addr_beacon1_inner} in generated_unit_${d76_beacon1_uid}.cpp")
        endif()
        string(REPLACE "#include <limits>" "#include <limits>\nnamespace vcs { float d76_realtime_step_30hz(float) noexcept; }"
            d76_patched_unit_${d76_beacon1_uid} "${d76_patched_unit_${d76_beacon1_uid}}")
        string(REPLACE "${beacon1_anchor}"
            "L_${d76_addr_beacon1_inner}:\n    d76_fpr[13] = __builtin_bit_cast(float, aot_mem.aot_load32(d76_gpr[4] + static_cast<std::uint32_t>(56)));\n    d76_gpr[6] = (d76_gpr[6] | 52429u);\n    d76_fpr[12] = vcs::d76_realtime_step_30hz(__builtin_bit_cast(float, d76_gpr[6]));"
            d76_patched_unit_${d76_beacon1_uid} "${d76_patched_unit_${d76_beacon1_uid}}")

        d76_unit_for_addr(0x${d76_addr_beacon2} d76_beacon2_uid)
        d76_load_unit("${d76_beacon2_uid}")
        set(beacon2_anchor "L_${d76_addr_beacon2}:\n    d76_gpr[4] = (15820u << 16u);\n    d76_fpr[12] = __builtin_bit_cast(float, aot_mem.aot_load32(d76_gpr[16] + static_cast<std::uint32_t>(12)));\n    d76_gpr[4] = (d76_gpr[4] | 52429u);\n    d76_fpr[13] = __builtin_bit_cast(float, d76_gpr[4]);")
        string(FIND "${d76_patched_unit_${d76_beacon2_uid}}" "${beacon2_anchor}" b2_pos)
        if(b2_pos EQUAL -1)
            message(FATAL_ERROR "Cannot find marker pulse anchor L_${d76_addr_beacon2} in generated_unit_${d76_beacon2_uid}.cpp")
        endif()
        string(REPLACE "#include <limits>" "#include <limits>\nnamespace vcs { float d76_realtime_step_30hz(float) noexcept; }"
            d76_patched_unit_${d76_beacon2_uid} "${d76_patched_unit_${d76_beacon2_uid}}")
        string(REPLACE "${beacon2_anchor}"
            "L_${d76_addr_beacon2}:\n    d76_gpr[4] = (15820u << 16u);\n    d76_fpr[12] = __builtin_bit_cast(float, aot_mem.aot_load32(d76_gpr[16] + static_cast<std::uint32_t>(12)));\n    d76_gpr[4] = (d76_gpr[4] | 52429u);\n    d76_fpr[13] = vcs::d76_realtime_step_30hz(__builtin_bit_cast(float, d76_gpr[4]));"
            d76_patched_unit_${d76_beacon2_uid} "${d76_patched_unit_${d76_beacon2_uid}}")

        # Direct mouse & right-stick camera look for both on-foot (CCharacterCamera::Update)
        # and in-vehicle chase/bonnet cameras (CChaseCamera_LookAround and CChaseCamera pitch).
        set(d76_cam_decls "namespace vcs { void d76_apply_character_camera(float &, float &, float &, float &) noexcept; void d76_reset_vehicle_camera() noexcept; std::uint32_t d76_update_vehicle_camera_yaw(std::uint32_t) noexcept; float d76_vehicle_camera_pitch() noexcept; }")
        macro(d76_ensure_cam_decls uid)
            string(FIND "${d76_patched_unit_${uid}}" "d76_apply_character_camera" _d76_has_decl)
            if(_d76_has_decl EQUAL -1)
                string(REPLACE "#include <limits>" "#include <limits>\n${d76_cam_decls}"
                    d76_patched_unit_${uid} "${d76_patched_unit_${uid}}")
            endif()
        endmacro()

        d76_unit_for_addr(0x${d76_addr_cam_char} d76_cam_char_uid)
        d76_load_unit("${d76_cam_char_uid}")
        d76_ensure_cam_decls("${d76_cam_char_uid}")
        set(u65_char_anchor "L_${d76_addr_cam_char}:\n    { const float fs = d76_fpr[26];")
        string(FIND "${d76_patched_unit_${d76_cam_char_uid}}" "${u65_char_anchor}" u65_pos)
        if(u65_pos EQUAL -1)
            message(FATAL_ERROR "Cannot find camera hook L_${d76_addr_cam_char} in generated_unit_${d76_cam_char_uid}.cpp")
        endif()
        string(REPLACE "${u65_char_anchor}" "L_${d76_addr_cam_char}:
    {
        float d76_curr_pitch = __builtin_bit_cast(float, aot_mem.aot_load32(d76_gpr[16] + 192u));
        vcs::d76_apply_character_camera(d76_fpr[13], d76_fpr[14], d76_fpr[15], d76_curr_pitch);
        aot_mem.aot_store32(d76_gpr[16] + 196u, __builtin_bit_cast(std::uint32_t, d76_fpr[15]));
        aot_mem.aot_store32(d76_gpr[16] + 192u, __builtin_bit_cast(std::uint32_t, d76_curr_pitch));
    }
    { const float fs = d76_fpr[26];"
            d76_patched_unit_${d76_cam_char_uid} "${d76_patched_unit_${d76_cam_char_uid}}")

        d76_unit_for_addr(0x${d76_addr_cam_yaw_init} d76_cam_yaw_uid)
        d76_load_unit("${d76_cam_yaw_uid}")
        d76_ensure_cam_decls("${d76_cam_yaw_uid}")
        set(u65_veh_init_anchor "L_${d76_addr_cam_yaw_init}:\n    d76_gpr[29] = (d76_gpr[29] + static_cast<std::uint32_t>(-16));")
        set(u65_veh_yaw_anchor "L_${d76_addr_cam_yaw}:\n    d76_fpr[20] = __builtin_bit_cast(float, aot_mem.aot_load32(d76_gpr[29] + static_cast<std::uint32_t>(28)));")
        foreach(needle IN ITEMS "${u65_veh_init_anchor}" "${u65_veh_yaw_anchor}")
            string(FIND "${d76_patched_unit_${d76_cam_yaw_uid}}" "${needle}" u65_pos)
            if(u65_pos EQUAL -1)
                message(FATAL_ERROR "Cannot find camera hook in generated_unit_${d76_cam_yaw_uid}.cpp: ${needle}")
            endif()
        endforeach()
        string(REPLACE "${u65_veh_init_anchor}" "L_${d76_addr_cam_yaw_init}:
    vcs::d76_reset_vehicle_camera();
    d76_gpr[29] = (d76_gpr[29] + static_cast<std::uint32_t>(-16));"
            d76_patched_unit_${d76_cam_yaw_uid} "${d76_patched_unit_${d76_cam_yaw_uid}}")
        string(REPLACE "${u65_veh_yaw_anchor}" "L_${d76_addr_cam_yaw}:
    d76_gpr[2] = vcs::d76_update_vehicle_camera_yaw(d76_gpr[2]);
    d76_fpr[20] = __builtin_bit_cast(float, aot_mem.aot_load32(d76_gpr[29] + static_cast<std::uint32_t>(28)));"
            d76_patched_unit_${d76_cam_yaw_uid} "${d76_patched_unit_${d76_cam_yaw_uid}}")

        d76_unit_for_addr(0x${d76_addr_cam_pitch} d76_cam_pitch_uid)
        d76_load_unit("${d76_cam_pitch_uid}")
        d76_ensure_cam_decls("${d76_cam_pitch_uid}")
        set(u65_veh_pitch_anchor "L_${d76_addr_cam_pitch}:\n    { const std::uint32_t vfpu_address = d76_gpr[2] + static_cast<std::uint32_t>(0);")
        set(u65_veh_axis_anchor "L_${d76_addr_cam_axis}:\n    d76_gpr[23] = (d76_gpr[29] + static_cast<std::uint32_t>(688));\n    d76_gpr[4] = (d76_gpr[23] | 0u);\n    d76_gpr[31] = (0x${d76_addr_cam_axis_ret}u);\n    d76_gpr[5] = (d76_gpr[19] | 0u);")
        foreach(needle IN ITEMS "${u65_veh_pitch_anchor}" "${u65_veh_axis_anchor}")
            string(FIND "${d76_patched_unit_${d76_cam_pitch_uid}}" "${needle}" u65_pos)
            if(u65_pos EQUAL -1)
                message(FATAL_ERROR "Cannot find camera hook in generated_unit_${d76_cam_pitch_uid}.cpp: ${needle}")
            endif()
        endforeach()
        string(REPLACE "${u65_veh_pitch_anchor}" "L_${d76_addr_cam_pitch}:
    {
        const float d76_vp = vcs::d76_vehicle_camera_pitch();
        if (d76_vp != 0.0f) {
            const float d76_orig_p = __builtin_bit_cast(float, aot_mem.aot_load32(d76_gpr[29] + 164u));
            aot_mem.aot_store32(d76_gpr[29] + 164u, __builtin_bit_cast(std::uint32_t, d76_orig_p + d76_vp));
        }
    }
    { const std::uint32_t vfpu_address = d76_gpr[2] + static_cast<std::uint32_t>(0);"
            d76_patched_unit_${d76_cam_pitch_uid} "${d76_patched_unit_${d76_cam_pitch_uid}}")
        string(REPLACE "${u65_veh_axis_anchor}" "L_${d76_addr_cam_axis}:
    d76_gpr[23] = (d76_gpr[29] + static_cast<std::uint32_t>(688));
    d76_gpr[4] = (d76_gpr[23] | 0u);
    d76_gpr[31] = (0x${d76_addr_cam_axis_ret}u);
    d76_gpr[5] = (vcs::d76_vehicle_camera_pitch() != 0.0f) ? (d76_gpr[29] + 288u) : (d76_gpr[19] | 0u);"
            d76_patched_unit_${d76_cam_pitch_uid} "${d76_patched_unit_${d76_cam_pitch_uid}}")

        # Driver '76 main loop timer poll: inline virtual_time_us
        # read (avoiding ~2.3M full AOT stack unwinds to sceKernelGetSystemTimeWide)
        # and cleanly fast-forward idle VBlank busy-wait spins (~1,300/frame in
        # driving & cutscenes) while respecting every thread wakeup & VBlank subintr.
        d76_unit_for_addr(0x${d76_addr_mainloop} d76_mainloop_uid)
        d76_load_unit("${d76_mainloop_uid}")
        set(ml_regex "L_${d76_addr_mainloop}:\n    d76_gpr\\[31\\] = \\(0x${d76_addr_mainloop_ret}u\\);\n    // nop\n    if \\(rt\\.invoke_chained_direct<[^>]+, 0x${d76_addr_mainloop_tgt}u>\\(ctx, &aot_mem\\) && ctx\\.pc == 0x${d76_addr_mainloop_ret}u\\) goto L_${d76_addr_mainloop_ret};\n    return;")
        string(REGEX MATCH "${ml_regex}" ml_matched "${d76_patched_unit_${d76_mainloop_uid}}")
        if(ml_matched STREQUAL "")
            message(FATAL_ERROR "Cannot find main loop hook L_${d76_addr_mainloop} (target 0x${d76_addr_mainloop_tgt}) in generated_unit_${d76_mainloop_uid}.cpp")
        endif()
        string(REPLACE "#include <limits>"
            "#include <limits>\nnamespace vcs { bool d76_main_loop_tick(psprecomp::Runtime &rt, psprecomp::AllegrexContext &ctx) noexcept; }"
            d76_patched_unit_${d76_mainloop_uid} "${d76_patched_unit_${d76_mainloop_uid}}")
        string(REPLACE "${ml_matched}" "L_${d76_addr_mainloop}:
    d76_gpr[31] = (0x${d76_addr_mainloop_ret}u);
    if (vcs::d76_main_loop_tick(rt, ctx)) goto L_${d76_addr_mainloop_ret};
    return;"
            d76_patched_unit_${d76_mainloop_uid} "${d76_patched_unit_${d76_mainloop_uid}}")

        # Extend small prop/curb draw distance so railings/curbs stay loaded
        # down avenues instead of culling at ~35-45m and popping twice close to the camera.
        d76_unit_for_addr(0x${d76_addr_proplod} d76_proplod_uid)
        d76_load_unit("${d76_proplod_uid}")
        set(uproplod_from "L_${d76_addr_proplod}:\n    d76_fpr[12] = __builtin_bit_cast(float, aot_mem.aot_load32(d76_gpr[16] + static_cast<std::uint32_t>(140)));\n    d76_fpr[22] = d76_fpr[22] / d76_fpr[12];")
        string(FIND "${d76_patched_unit_${d76_proplod_uid}}" "${uproplod_from}" uproplod_pos)
        if(uproplod_pos EQUAL -1)
            message(FATAL_ERROR "Cannot find L_${d76_addr_proplod} prop draw_limit in unit ${d76_proplod_uid}")
        endif()
        string(REPLACE "${uproplod_from}"
            "L_${d76_addr_proplod}:\n    d76_fpr[12] = __builtin_bit_cast(float, aot_mem.aot_load32(d76_gpr[16] + static_cast<std::uint32_t>(140)));\n    d76_fpr[22] = d76_fpr[22] / d76_fpr[12];\n    if (d76_fpr[22] > 0.0f && d76_fpr[22] < 120.0f) d76_fpr[22] = 120.0f;"
            d76_patched_unit_${d76_proplod_uid} "${d76_patched_unit_${d76_proplod_uid}}")

        # Raise pedestrian spawn/ping radii while driving (66m/78m -> 130m/142m) so
        # pedestrians populate sidewalks far ahead along avenues.
        d76_unit_for_addr(0x${d76_addr_peddist} d76_peddist_uid)
        d76_load_unit("${d76_peddist_uid}")
        set(upeddist_from "L_${d76_addr_peddist}:\n    d76_gpr[29] = (d76_gpr[29] + static_cast<std::uint32_t>(-288));\n    aot_mem.aot_store32(d76_gpr[29] + static_cast<std::uint32_t>(268), d76_gpr[17]);\n    d76_gpr[17] = (d76_gpr[5] | 0u);\n    d76_gpr[5] = (17028u << 16u);")
        string(FIND "${d76_patched_unit_${d76_peddist_uid}}" "${upeddist_from}" upeddist_pos)
        if(upeddist_pos EQUAL -1)
            message(FATAL_ERROR "Cannot find L_${d76_addr_peddist} ped ping base radius in unit ${d76_peddist_uid}")
        endif()
        string(REPLACE "${upeddist_from}"
            "L_${d76_addr_peddist}:\n    d76_gpr[29] = (d76_gpr[29] + static_cast<std::uint32_t>(-288));\n    aot_mem.aot_store32(d76_gpr[29] + static_cast<std::uint32_t>(268), d76_gpr[17]);\n    d76_gpr[17] = (d76_gpr[5] | 0u);\n    d76_gpr[5] = (17154u << 16u);"
            d76_patched_unit_${d76_peddist_uid} "${d76_patched_unit_${d76_peddist_uid}}")

        d76_unit_for_addr(0x${d76_addr_pedinit} d76_pedinit_uid)
        d76_load_unit("${d76_pedinit_uid}")
        set(upedinit_from "L_${d76_addr_pedinit}:\n    d76_gpr[4] = (d76_gpr[2] | 0u);\n    d76_gpr[2] = (17224u << 16u);\n    d76_fpr[12] = __builtin_bit_cast(float, d76_gpr[2]);\n    d76_gpr[5] = (aot_mem.aot_load32(d76_gpr[19] + static_cast<std::uint32_t>(8)));\n    d76_gpr[2] = (17234u << 16u);\n    d76_fpr[13] = __builtin_bit_cast(float, d76_gpr[2]);\n    d76_gpr[3] = (0u | 4u);\n    d76_gpr[2] = (17000u << 16u);\n    d76_gpr[12] = (0u | 2u);\n    d76_fpr[14] = __builtin_bit_cast(float, d76_gpr[2]);\n    aot_mem.aot_store32(d76_gpr[29] + static_cast<std::uint32_t>(0), d76_gpr[3]);\n    d76_gpr[13] = (0u | 5u);\n    aot_mem.aot_store32(d76_gpr[29] + static_cast<std::uint32_t>(4), d76_gpr[12]);\n    d76_gpr[2] = (17036u << 16u);")
        string(FIND "${d76_patched_unit_${d76_pedinit_uid}}" "${upedinit_from}" upedinit_pos)
        if(upedinit_pos EQUAL -1)
            message(FATAL_ERROR "Cannot find L_${d76_addr_pedinit} ped init radii in unit ${d76_pedinit_uid}")
        endif()
        string(REPLACE "${upedinit_from}"
            "L_${d76_addr_pedinit}:\n    d76_gpr[4] = (d76_gpr[2] | 0u);\n    d76_gpr[2] = (17224u << 16u);\n    d76_fpr[12] = __builtin_bit_cast(float, d76_gpr[2]);\n    d76_gpr[5] = (aot_mem.aot_load32(d76_gpr[19] + static_cast<std::uint32_t>(8)));\n    d76_gpr[2] = (17234u << 16u);\n    d76_fpr[13] = __builtin_bit_cast(float, d76_gpr[2]);\n    d76_gpr[3] = (0u | 4u);\n    d76_gpr[2] = (17154u << 16u);\n    d76_gpr[12] = (0u | 2u);\n    d76_fpr[14] = __builtin_bit_cast(float, d76_gpr[2]);\n    aot_mem.aot_store32(d76_gpr[29] + static_cast<std::uint32_t>(0), d76_gpr[3]);\n    d76_gpr[13] = (0u | 5u);\n    aot_mem.aot_store32(d76_gpr[29] + static_cast<std::uint32_t>(4), d76_gpr[12]);\n    d76_gpr[2] = (17168u << 16u);"
            d76_patched_unit_${d76_pedinit_uid} "${d76_patched_unit_${d76_pedinit_uid}}")

        foreach(uid IN LISTS d76_patched_unit_ids)
            set(_d76_orig "${d76_gen_dir}/generated_unit_${uid}.cpp")
            set(_d76_adapted "${CMAKE_BINARY_DIR}/d76_gen/generated_unit_${uid}.cpp")
            file(CONFIGURE OUTPUT "${_d76_adapted}" CONTENT "${d76_patched_unit_${uid}}" @ONLY)
            list(REMOVE_ITEM sources "${_d76_orig}")
            list(APPEND sources "${_d76_adapted}")
        endforeach()
    endif()

    include("${CMAKE_CURRENT_FUNCTION_LIST_DIR}/Driver76GeFixes.cmake")
    driver76_apply_ge_fixes(sources)
    set_property(TARGET PSPNative PROPERTY SOURCES "${sources}")

    # Keep generated units compact (/O1 /Oi /Ob0) so MSVC's register allocator
    # and L1 I-cache stay healthy, while flattening AotFastView's load/store
    # helpers (zero nested calls to ram_offset_of_fast/read_le*/write_le* and
    # intrinsic /Oi memcpy) and enabling production fast-path flags.
    set(orig_gm_hdr "${CMAKE_SOURCE_DIR}/include/psprecomp/guest_memory.hpp")
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${orig_gm_hdr}")
    file(READ "${orig_gm_hdr}" gm_hdr)
    set(gm_anchor "        [[nodiscard]] PSPRECOMP_MEMORY_FAST_PATH std::uint8_t aot_load8(std::uint32_t address) const {\n            const std::uint32_t offset = ram_offset_of_fast(address);\n            if (offset <= ram_limit8_) return ram_data_[offset];\n            return owner_->aot_load8_slow(address);\n        }\n        [[nodiscard]] PSPRECOMP_MEMORY_FAST_PATH std::uint16_t aot_load16(std::uint32_t address) const {\n            const std::uint32_t offset = ram_offset_of_fast(address);\n            if (offset <= ram_limit16_) return GuestMemory::read_le16(ram_data_ + offset);\n            return owner_->aot_load16_slow(address);\n        }\n        [[nodiscard]] PSPRECOMP_MEMORY_FAST_PATH std::uint32_t aot_load32(std::uint32_t address) const {\n            const std::uint32_t offset = ram_offset_of_fast(address);\n            if (offset <= ram_limit32_) return GuestMemory::read_le32(ram_data_ + offset);\n            return owner_->aot_load32_slow(address);\n        }\n        PSPRECOMP_MEMORY_FAST_PATH void aot_store8(std::uint32_t address, std::uint8_t value) const {\n            const std::uint32_t offset = ram_offset_of_fast(address);\n#if defined(PSPRECOMP_AOT_ASSUME_NO_WRITE_WATCH)\n            if (offset <= ram_limit8_) {\n#else\n            if (!write_watch_enabled_ && offset <= ram_limit8_) {\n#endif\n                ram_data_[offset] = value;\n                return;\n            }\n            owner_->aot_store8_slow(address, value);\n        }\n        PSPRECOMP_MEMORY_FAST_PATH void aot_store16(std::uint32_t address, std::uint16_t value) const {\n            const std::uint32_t offset = ram_offset_of_fast(address);\n#if defined(PSPRECOMP_AOT_ASSUME_NO_WRITE_WATCH)\n            if (offset <= ram_limit16_) {\n#else\n            if (!write_watch_enabled_ && offset <= ram_limit16_) {\n#endif\n                GuestMemory::write_le16(ram_data_ + offset, value);\n                return;\n            }\n            owner_->aot_store16_slow(address, value);\n        }\n        PSPRECOMP_MEMORY_FAST_PATH void aot_store32(std::uint32_t address, std::uint32_t value) const {\n            const std::uint32_t offset = ram_offset_of_fast(address);\n#if defined(PSPRECOMP_AOT_ASSUME_NO_WRITE_WATCH)\n            if (offset <= ram_limit32_) {\n#else\n            if (!write_watch_enabled_ && offset <= ram_limit32_) {\n#endif\n                GuestMemory::write_le32(ram_data_ + offset, value);\n                return;\n            }\n            owner_->aot_store32_slow(address, value);\n        }")
    string(FIND "${gm_hdr}" "${gm_anchor}" gm_pos)
    if(gm_pos EQUAL -1)
        message(FATAL_ERROR "Cannot find AotFastView anchor in guest_memory.hpp")
    endif()
    string(REPLACE "${gm_anchor}" [=[        [[nodiscard]] PSPRECOMP_MEMORY_FAST_PATH std::uint8_t aot_load8(std::uint32_t address) const {
            const std::uint32_t offset = (address & 0x1FFFFFFFu) - GuestMemory::kPhysicalBase;
            if (offset <= ram_limit8_) return ram_data_[offset];
            return owner_->aot_load8_slow(address);
        }
        [[nodiscard]] PSPRECOMP_MEMORY_FAST_PATH std::uint16_t aot_load16(std::uint32_t address) const {
            const std::uint32_t offset = (address & 0x1FFFFFFFu) - GuestMemory::kPhysicalBase;
            if (offset <= ram_limit16_) {
                std::uint16_t v;
                std::memcpy(&v, ram_data_ + offset, 2u);
                return v;
            }
            return owner_->aot_load16_slow(address);
        }
        [[nodiscard]] PSPRECOMP_MEMORY_FAST_PATH std::uint32_t aot_load32(std::uint32_t address) const {
            const std::uint32_t offset = (address & 0x1FFFFFFFu) - GuestMemory::kPhysicalBase;
            if (offset <= ram_limit32_) {
                std::uint32_t v;
                std::memcpy(&v, ram_data_ + offset, 4u);
                return v;
            }
            return owner_->aot_load32_slow(address);
        }
        PSPRECOMP_MEMORY_FAST_PATH void aot_store8(std::uint32_t address, std::uint8_t value) const {
            const std::uint32_t offset = (address & 0x1FFFFFFFu) - GuestMemory::kPhysicalBase;
#if defined(PSPRECOMP_AOT_ASSUME_NO_WRITE_WATCH)
            if (offset <= ram_limit8_) {
#else
            if (!write_watch_enabled_ && offset <= ram_limit8_) {
#endif
                ram_data_[offset] = value;
                return;
            }
            owner_->aot_store8_slow(address, value);
        }
        PSPRECOMP_MEMORY_FAST_PATH void aot_store16(std::uint32_t address, std::uint16_t value) const {
            const std::uint32_t offset = (address & 0x1FFFFFFFu) - GuestMemory::kPhysicalBase;
#if defined(PSPRECOMP_AOT_ASSUME_NO_WRITE_WATCH)
            if (offset <= ram_limit16_) {
#else
            if (!write_watch_enabled_ && offset <= ram_limit16_) {
#endif
                std::memcpy(ram_data_ + offset, &value, 2u);
                return;
            }
            owner_->aot_store16_slow(address, value);
        }
        PSPRECOMP_MEMORY_FAST_PATH void aot_store32(std::uint32_t address, std::uint32_t value) const {
            const std::uint32_t offset = (address & 0x1FFFFFFFu) - GuestMemory::kPhysicalBase;
#if defined(PSPRECOMP_AOT_ASSUME_NO_WRITE_WATCH)
            if (offset <= ram_limit32_) {
#else
            if (!write_watch_enabled_ && offset <= ram_limit32_) {
#endif
                std::memcpy(ram_data_ + offset, &value, 4u);
                return;
            }
            owner_->aot_store32_slow(address, value);
        }
        PSPRECOMP_MEMORY_FAST_PATH void aot_load128(std::uint32_t address, float *dst) const {
            const std::uint32_t offset = (address & 0x1FFFFFFFu) - GuestMemory::kPhysicalBase;
            if (ram_limit32_ >= 12u && offset <= ram_limit32_ - 12u) {
                std::memcpy(dst, ram_data_ + offset, 16u);
                return;
            }
            const std::uint32_t w[4]{
                aot_load32(address + 0u), aot_load32(address + 4u),
                aot_load32(address + 8u), aot_load32(address + 12u),
            };
            std::memcpy(dst, w, 16u);
        }
        PSPRECOMP_MEMORY_FAST_PATH void aot_store128(std::uint32_t address, const float *src) const {
            const std::uint32_t offset = (address & 0x1FFFFFFFu) - GuestMemory::kPhysicalBase;
#if defined(PSPRECOMP_AOT_ASSUME_NO_WRITE_WATCH)
            if (ram_limit32_ >= 12u && offset <= ram_limit32_ - 12u) {
#else
            if (!write_watch_enabled_ && ram_limit32_ >= 12u && offset <= ram_limit32_ - 12u) {
#endif
                std::memcpy(ram_data_ + offset, src, 16u);
                return;
            }
            std::uint32_t w[4];
            std::memcpy(w, src, 16u);
            aot_store32(address + 0u, w[0]);
            aot_store32(address + 4u, w[1]);
            aot_store32(address + 8u, w[2]);
            aot_store32(address + 12u, w[3]);
        }]=] gm_hdr "${gm_hdr}")
    file(MAKE_DIRECTORY "${CMAKE_BINARY_DIR}/d76_inc/psprecomp")
    file(CONFIGURE OUTPUT "${CMAKE_BINARY_DIR}/d76_inc/psprecomp/guest_memory.hpp" CONTENT "${gm_hdr}" @ONLY)

    # Keep VFPU prefix fast paths tiny inline and move cold prefix decoding
    # out-of-line so /Ob1 does not bloat AOT units or trigger MSVC optimizer bailouts.
    set(orig_ctx_hdr "${CMAKE_SOURCE_DIR}/include/psprecomp/allegrex_context.hpp")
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${orig_ctx_hdr}")
    file(READ "${orig_ctx_hdr}" ctx_hdr)
    set(ctx_src_pfx_anchor [=[    template <std::uint32_t Length, std::uint32_t ControlIndex>
    PSPRECOMP_CONTEXT_FORCEINLINE void apply_vfpu_source_prefix_ct(float *value) const noexcept {
        static_assert(Length >= 1u && Length <= 4u);
        static_assert(ControlIndex < 2u);
        const std::uint32_t prefix = vfpu_ctrl[ControlIndex];
        if (prefix == 0xE4u) return;
        const float o0 = value[0];
        const float o1 = Length >= 2u ? value[1] : 0.0f;
        const float o2 = Length >= 3u ? value[2] : 0.0f;
        const float o3 = Length >= 4u ? value[3] : 0.0f;
        const float original[4]{o0, o1, o2, o3};
        static constexpr float constants[8] = {
            0.0f, 1.0f, 2.0f, 0.5f, 3.0f, 1.0f / 3.0f, 0.25f, 1.0f / 6.0f,
        };
        auto lane_value = [&](std::uint32_t i) {
            const std::uint32_t lane = (prefix >> (i * 2u)) & 3u;
            const bool absolute = ((prefix >> (8u + i)) & 1u) != 0u;
            const bool use_constant = ((prefix >> (12u + i)) & 1u) != 0u;
            const bool negate = ((prefix >> (16u + i)) & 1u) != 0u;
            float out = use_constant ? constants[lane + (absolute ? 4u : 0u)]
                                     : (lane < Length ? original[lane] : 0.0f);
            if (!use_constant && absolute) out = std::fabs(out);
            if (negate) out = std::bit_cast<float>(std::bit_cast<std::uint32_t>(out) ^ 0x80000000u);
            return out;
        };
        value[0] = lane_value(0u);
        if constexpr (Length >= 2u) value[1] = lane_value(1u);
        if constexpr (Length >= 3u) value[2] = lane_value(2u);
        if constexpr (Length >= 4u) value[3] = lane_value(3u);
    }]=])
    set(ctx_dst_pfx_anchor [=[    template <std::uint32_t VectorRegister, std::uint32_t Length>
    PSPRECOMP_CONTEXT_FORCEINLINE void write_vfpu_vector_with_destination_prefix_ct(const float *source) noexcept {
        static_assert(Length >= 1u && Length <= 4u);
        const std::uint32_t destination_prefix = vfpu_ctrl[2];
        float value[4]{source[0], Length >= 2u ? source[1] : 0.0f,
                       Length >= 3u ? source[2] : 0.0f, Length >= 4u ? source[3] : 0.0f};
        auto saturate_lane = [&](std::uint32_t i) {
            const std::uint32_t saturation = (destination_prefix >> (i * 2u)) & 3u;
            if (saturation == 1u) value[i] = std::fmin(1.0f, std::fmax(0.0f, value[i]));
            else if (saturation == 3u) value[i] = std::fmin(1.0f, std::fmax(-1.0f, value[i]));
        };
        saturate_lane(0u);
        if constexpr (Length >= 2u) saturate_lane(1u);
        if constexpr (Length >= 3u) saturate_lane(2u);
        if constexpr (Length >= 4u) saturate_lane(3u);

        if ((destination_prefix & (1u << 8u)) == 0u) {
            constexpr std::size_t i0 = vfpu_vector_lane_index(VectorRegister, Length, 0u);
            vfpu[i0] = value[0];
        }
        if constexpr (Length >= 2u) if ((destination_prefix & (1u << 9u)) == 0u) {
            constexpr std::size_t i1 = vfpu_vector_lane_index(VectorRegister, Length, 1u);
            vfpu[i1] = value[1];
        }
        if constexpr (Length >= 3u) if ((destination_prefix & (1u << 10u)) == 0u) {
            constexpr std::size_t i2 = vfpu_vector_lane_index(VectorRegister, Length, 2u);
            vfpu[i2] = value[2];
        }
        if constexpr (Length >= 4u) if ((destination_prefix & (1u << 11u)) == 0u) {
            constexpr std::size_t i3 = vfpu_vector_lane_index(VectorRegister, Length, 3u);
            vfpu[i3] = value[3];
        }
        eat_vfpu_prefixes();
    }]=])
    set(ctx_eat_anchor [=[    PSPRECOMP_CONTEXT_FORCEINLINE void eat_vfpu_prefixes() noexcept {
        vfpu_ctrl[0] = 0xE4u;
        vfpu_ctrl[1] = 0xE4u;
        vfpu_ctrl[2] = 0u;
    }]=])
    set(ctx_slow_src_anchor "    void apply_vfpu_source_prefix(float *value, std::uint32_t length, std::uint32_t control_index) const noexcept {")
    set(ctx_slow_dst_anchor "    void write_vfpu_vector_with_destination_prefix(const float *source, std::uint32_t vector_register,")
    foreach(needle IN ITEMS "${ctx_src_pfx_anchor}" "${ctx_dst_pfx_anchor}" "${ctx_eat_anchor}" "${ctx_slow_src_anchor}" "${ctx_slow_dst_anchor}")
        string(FIND "${ctx_hdr}" "${needle}" cpos)
        if(cpos EQUAL -1)
            message(FATAL_ERROR "Cannot find VFPU anchor in allegrex_context.hpp: ${needle}")
        endif()
    endforeach()
    string(REPLACE "${ctx_src_pfx_anchor}" [=[    template <std::uint32_t Length, std::uint32_t ControlIndex>
    PSPRECOMP_CONTEXT_FORCEINLINE void apply_vfpu_source_prefix_ct(float *value) const noexcept {
        static_assert(Length >= 1u && Length <= 4u);
        static_assert(ControlIndex < 2u);
        if (vfpu_ctrl[ControlIndex] != 0xE4u) [[unlikely]] {
            apply_vfpu_source_prefix(value, Length, ControlIndex);
        }
    }]=] ctx_hdr "${ctx_hdr}")
    string(REPLACE "${ctx_dst_pfx_anchor}" [=[    template <std::uint32_t VectorRegister, std::uint32_t Length>
    PSPRECOMP_CONTEXT_FORCEINLINE void write_vfpu_vector_with_destination_prefix_ct(const float *source) noexcept {
        static_assert(Length >= 1u && Length <= 4u);
        if (vfpu_ctrl[2] != 0u) [[unlikely]] {
            write_vfpu_vector_with_destination_prefix(source, VectorRegister, Length);
            return;
        }
        write_vfpu_vector_ct<VectorRegister, Length>(source);
        if (((vfpu_ctrl[0] ^ 0xE4u) | (vfpu_ctrl[1] ^ 0xE4u)) != 0u) [[unlikely]] {
            vfpu_ctrl[0] = 0xE4u;
            vfpu_ctrl[1] = 0xE4u;
        }
    }]=] ctx_hdr "${ctx_hdr}")
    string(REPLACE "${ctx_eat_anchor}" [=[    PSPRECOMP_CONTEXT_FORCEINLINE void eat_vfpu_prefixes() noexcept {
        if (((vfpu_ctrl[0] ^ 0xE4u) | (vfpu_ctrl[1] ^ 0xE4u) | vfpu_ctrl[2]) != 0u) [[unlikely]] {
            vfpu_ctrl[0] = 0xE4u;
            vfpu_ctrl[1] = 0xE4u;
            vfpu_ctrl[2] = 0u;
        }
    }

    [[nodiscard]] static constexpr std::size_t vfpu_matrix_elem_index(
        std::uint32_t matrix_register, std::uint32_t side, std::uint32_t j, std::uint32_t i) noexcept {
        const std::uint32_t matrix = (matrix_register >> 2u) & 7u;
        const std::uint32_t column = matrix_register & 3u;
        const bool transpose = side == 1u ? false : (((matrix_register >> 5u) & 1u) != 0u);
        const std::uint32_t row = side == 1u ? ((matrix_register >> 5u) & 3u)
                                             : (side == 3u ? ((matrix_register >> 6u) & 1u)
                                                           : ((matrix_register >> 5u) & 2u));
        const std::size_t base = static_cast<std::size_t>(matrix * 16u);
        return transpose
            ? base + static_cast<std::size_t>(((row + i) & 3u) * 4u + ((column + j) & 3u))
            : base + static_cast<std::size_t>(((column + j) & 3u) * 4u + ((row + i) & 3u));
    }

#if defined(_MSC_VER)
    __declspec(noinline)
#elif defined(__GNUC__) || defined(__clang__)
    __attribute__((noinline))
#endif
    void execute_vfpu_vtfm_slow(std::uint32_t dst_reg, std::uint32_t mat_reg,
                                std::uint32_t vec_reg, std::uint32_t side,
                                std::uint32_t in_len) noexcept {
        float vfpu_matrix[16]{}, vfpu_target_raw[4]{}, vfpu_target[4]{}, vfpu_result[4]{};
        read_vfpu_matrix(vfpu_matrix, mat_reg, side);
        read_vfpu_vector(vfpu_target_raw, vec_reg, in_len);
        for (std::uint32_t i = 0u; i < 4u; ++i)
            vfpu_target[i] = i < in_len ? vfpu_target_raw[i] : 0.0f;
        if (side - 1u >= in_len) vfpu_target[side - 1u] = 1.0f;
        for (std::uint32_t row = 0u; row + 1u < side; ++row) {
            float sum = 0.0f;
            for (std::uint32_t column = 0u; column < side; ++column)
                sum += vfpu_matrix[row * 4u + column] * vfpu_target[column];
            vfpu_result[row] = sum;
        }
        float vfpu_final_row[4]{
            vfpu_matrix[(side - 1u) * 4u + 0u], vfpu_matrix[(side - 1u) * 4u + 1u],
            vfpu_matrix[(side - 1u) * 4u + 2u], vfpu_matrix[(side - 1u) * 4u + 3u]};
        apply_vfpu_source_prefix(vfpu_final_row, 4u, 0u);
        apply_vfpu_source_prefix(vfpu_target, 4u, 1u);
        for (std::uint32_t column = 0u; column < 4u; ++column)
            vfpu_result[side - 1u] += vfpu_final_row[column] * vfpu_target[column];
        const std::uint32_t dp = vfpu_ctrl[2];
        const std::uint32_t last_lane = side - 1u;
        vfpu_ctrl[2] = ((dp & (1u << 8u)) << last_lane) | ((dp & 3u) << (last_lane * 2u));
        write_vfpu_vector_with_destination_prefix(vfpu_result, dst_reg, side);
    }

    template <std::uint32_t DstReg, std::uint32_t MatReg, std::uint32_t VecReg,
              std::uint32_t Side, std::uint32_t InLen>
    PSPRECOMP_CONTEXT_FORCEINLINE void execute_vfpu_vtfm_ct() noexcept {
        static_assert(Side >= 1u && Side <= 4u && InLen >= 1u && InLen <= 4u);
        if (((vfpu_ctrl[0] ^ 0xE4u) | (vfpu_ctrl[1] ^ 0xE4u) | vfpu_ctrl[2]) != 0u) [[unlikely]] {
            execute_vfpu_vtfm_slow(DstReg, MatReg, VecReg, Side, InLen);
            return;
        }
        float v[4]{0.0f, 0.0f, 0.0f, 0.0f};
        read_vfpu_vector_ct<VecReg, InLen>(v);
        if constexpr (Side - 1u >= InLen) v[Side - 1u] = 1.0f;
        float res[4]{};
        {
            float s = vfpu[vfpu_matrix_elem_index(MatReg, Side, 0u, 0u)] * v[0];
            if constexpr (Side >= 2u) s += vfpu[vfpu_matrix_elem_index(MatReg, Side, 0u, 1u)] * v[1];
            if constexpr (Side >= 3u) s += vfpu[vfpu_matrix_elem_index(MatReg, Side, 0u, 2u)] * v[2];
            if constexpr (Side >= 4u) s += vfpu[vfpu_matrix_elem_index(MatReg, Side, 0u, 3u)] * v[3];
            res[0] = s;
        }
        if constexpr (Side >= 2u) {
            float s = vfpu[vfpu_matrix_elem_index(MatReg, Side, 1u, 0u)] * v[0];
            s += vfpu[vfpu_matrix_elem_index(MatReg, Side, 1u, 1u)] * v[1];
            if constexpr (Side >= 3u) s += vfpu[vfpu_matrix_elem_index(MatReg, Side, 1u, 2u)] * v[2];
            if constexpr (Side >= 4u) s += vfpu[vfpu_matrix_elem_index(MatReg, Side, 1u, 3u)] * v[3];
            res[1] = s;
        }
        if constexpr (Side >= 3u) {
            float s = vfpu[vfpu_matrix_elem_index(MatReg, Side, 2u, 0u)] * v[0];
            s += vfpu[vfpu_matrix_elem_index(MatReg, Side, 2u, 1u)] * v[1];
            s += vfpu[vfpu_matrix_elem_index(MatReg, Side, 2u, 2u)] * v[2];
            if constexpr (Side >= 4u) s += vfpu[vfpu_matrix_elem_index(MatReg, Side, 2u, 3u)] * v[3];
            res[2] = s;
        }
        if constexpr (Side >= 4u) {
            res[3] = vfpu[vfpu_matrix_elem_index(MatReg, Side, 3u, 0u)] * v[0]
                   + vfpu[vfpu_matrix_elem_index(MatReg, Side, 3u, 1u)] * v[1]
                   + vfpu[vfpu_matrix_elem_index(MatReg, Side, 3u, 2u)] * v[2]
                   + vfpu[vfpu_matrix_elem_index(MatReg, Side, 3u, 3u)] * v[3];
        }
        write_vfpu_vector_ct<DstReg, Side>(res);
    }]=] ctx_hdr "${ctx_hdr}")
    string(REPLACE "${ctx_slow_src_anchor}"
        "#if defined(_MSC_VER)\n    __declspec(noinline)\n#elif defined(__GNUC__) || defined(__clang__)\n    __attribute__((noinline))\n#endif\n${ctx_slow_src_anchor}"
        ctx_hdr "${ctx_hdr}")
    string(REPLACE "${ctx_slow_dst_anchor}"
        "#if defined(_MSC_VER)\n    __declspec(noinline)\n#elif defined(__GNUC__) || defined(__clang__)\n    __attribute__((noinline))\n#endif\n${ctx_slow_dst_anchor}"
        ctx_hdr "${ctx_hdr}")
    # Work around MSVC 14.50 /arch:AVX2 auto-vectorizer ICE (C1001) on 4-element
    # conditional-mask loops in execute_vfpu_matrix_init / vmscl / vmmov.
    string(REPLACE "        for (std::uint32_t column = 0u; column < side; ++column) {\n            if (((destination_prefix >> (8u + column)) & 1u) != 0u) {"
        "#if defined(_MSC_VER)\n        #pragma loop(no_vector)\n#endif\n        for (std::uint32_t column = 0u; column < side; ++column) {\n            if (((destination_prefix >> (8u + column)) & 1u) != 0u) {"
        ctx_hdr "${ctx_hdr}")
    string(REPLACE "        for (std::uint32_t column = 0u; column < side; ++column) {\n            float &value = source[last_row * 4u + column];"
        "#if defined(_MSC_VER)\n        #pragma loop(no_vector)\n#endif\n        for (std::uint32_t column = 0u; column < side; ++column) {\n            float &value = source[last_row * 4u + column];"
        ctx_hdr "${ctx_hdr}")
    file(CONFIGURE OUTPUT "${CMAKE_BINARY_DIR}/d76_inc/psprecomp/allegrex_context.hpp" CONTENT "${ctx_hdr}" @ONLY)

    # Expand direct unit capacity for 4 KiB (0x1000) units so every AOT unit stays
    # below MSVC's global optimizer threshold, force-inline loop_backedge(), and
    # keep invoke_chained_direct() compact with out-of-line fallback.
    set(orig_rt_hdr "${CMAKE_SOURCE_DIR}/include/psprecomp/runtime.hpp")
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${orig_rt_hdr}")
    file(READ "${orig_rt_hdr}" rt_hdr)
    set(rt_cap_anchor "    static constexpr std::size_t kGeneratedUnitFastCapacity = 512u;")
    set(rt_loop_anchor "    [[nodiscard]] bool loop_backedge(AllegrexContext &ctx, std::uint32_t target) {")
    set(rt_dg_orig "        struct DepthGuard {\n            std::uint32_t &depth;\n            explicit DepthGuard(std::uint32_t &value) : depth(value) { ++depth; }\n            ~DepthGuard() { --depth; }\n        } guard(chain_depth_);")
    set(rt_dg_end "        if (chain_context_invalidated_) {")
    foreach(needle IN ITEMS "${rt_cap_anchor}" "${rt_loop_anchor}" "${rt_dg_orig}" "${rt_dg_end}")
        string(FIND "${rt_hdr}" "${needle}" rt_pos)
        if(rt_pos EQUAL -1)
            message(FATAL_ERROR "Cannot find anchor in runtime.hpp: ${needle}")
        endif()
    endforeach()
    string(REPLACE "${rt_cap_anchor}"
        "    static constexpr std::size_t kGeneratedUnitFastCapacity = 2048u;"
        rt_hdr "${rt_hdr}")
    string(REPLACE "${rt_loop_anchor}"
        "    [[nodiscard]] PSPRECOMP_RUNTIME_FORCEINLINE bool loop_backedge(AllegrexContext &ctx, std::uint32_t target) {"
        rt_hdr "${rt_hdr}")
    string(REPLACE "${rt_dg_orig}"
        "        ++chain_depth_;"
        rt_hdr "${rt_hdr}")
    string(REPLACE "${rt_dg_end}"
        "        --chain_depth_;\n        if (chain_context_invalidated_) {"
        rt_hdr "${rt_hdr}")
    file(CONFIGURE OUTPUT "${CMAKE_BINARY_DIR}/d76_inc/psprecomp/runtime.hpp" CONTENT "${rt_hdr}" @ONLY)
    target_include_directories(psprecomp_core BEFORE PRIVATE "${CMAKE_BINARY_DIR}/d76_inc")
    target_include_directories(PSPNative BEFORE PRIVATE "${CMAKE_BINARY_DIR}/d76_inc")

    # Optimize Runtime::invoke_chained_call() & lookup_generated_unit() for Driver '76's
    # 4 KiB (0x1000) generated units: use 1-cycle shift (>> 12) instead of 32-bit hardware
    # division on every indirect/C++ virtual method call, and enable production fast paths
    # on psprecomp_core so hot vcalls skip diagnostic hooks and PC counters.
    if(TARGET psprecomp_core)
        get_target_property(d76_core_sources psprecomp_core SOURCES)
        set(d76_orig_rt_cpp "${CMAKE_SOURCE_DIR}/src/runtime.cpp")
        set(d76_rt_cpp_match "")
        foreach(cs IN LISTS d76_core_sources)
            if(cs MATCHES "(^|/)runtime\\.cpp$")
                set(d76_rt_cpp_match "${cs}")
                break()
            endif()
        endforeach()
        if(d76_rt_cpp_match AND EXISTS "${d76_orig_rt_cpp}")
            set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${d76_orig_rt_cpp}")
            file(READ "${d76_orig_rt_cpp}" rt_cpp)
            set(rt_div1 "            const std::uint32_t unit_index = generated_unit_span_ == 16384u\n                ? (unit_delta >> 14u) : (unit_delta / generated_unit_span_);")
            set(rt_div2 "    const std::size_t unit_index = generated_unit_span_ == 16384u\n        ? static_cast<std::size_t>(delta >> 14u)\n        : static_cast<std::size_t>(delta / generated_unit_span_);")
            foreach(needle IN ITEMS "${rt_div1}" "${rt_div2}")
                string(FIND "${rt_cpp}" "${needle}" rcp_pos)
                if(rcp_pos EQUAL -1)
                    message(FATAL_ERROR "Cannot find unit_span division anchor in runtime.cpp: ${needle}")
                endif()
            endforeach()
            string(REPLACE "${rt_div1}"
                "            const std::uint32_t unit_index = generated_unit_span_ == 4096u\n                ? (unit_delta >> 12u)\n                : (generated_unit_span_ == 16384u ? (unit_delta >> 14u) : (unit_delta / generated_unit_span_));"
                rt_cpp "${rt_cpp}")
            string(REPLACE "${rt_div2}"
                "    const std::size_t unit_index = generated_unit_span_ == 4096u\n        ? static_cast<std::size_t>(delta >> 12u)\n        : (generated_unit_span_ == 16384u\n            ? static_cast<std::size_t>(delta >> 14u)\n            : static_cast<std::size_t>(delta / generated_unit_span_));"
                rt_cpp "${rt_cpp}")
            # Remove RAII DepthGuard unwind overhead in invoke_chained_call / invoke_chained_unit
            # and skip SlowHleTimer + trace_hle_call in invoke_import_cached under production fast paths.
            set(rt_cpp_dg1 "    struct DepthGuard {\n        std::uint32_t &depth;\n        explicit DepthGuard(std::uint32_t &value) : depth(value) { ++depth; }\n        ~DepthGuard() { --depth; }\n    } guard(chain_depth_);\n    if (entry_function != nullptr && shared_aot_mem != nullptr) {\n        entry_function(*this, ctx, 0u, *shared_aot_mem);\n    } else {\n        function(*this, ctx);\n    }")
            set(rt_cpp_dg2 "    struct DepthGuard {\n        std::uint32_t &depth;\n        explicit DepthGuard(std::uint32_t &value) : depth(value) { ++depth; }\n        ~DepthGuard() { --depth; }\n    } guard(chain_depth_);\n    if (shared_aot_mem != nullptr && generated_unit_entries_[unit_index] != nullptr) {\n        generated_unit_entries_[unit_index](*this, ctx, 0u, *shared_aot_mem);\n    } else {\n        function(*this, ctx);\n    }")
            set(rt_cpp_hle "    if (hle_histogram_enabled_) ++hle_histogram_[hle_key(library, nid)];\n    trace_hle_call(nids_, library, nid, ctx);")
            set(rt_cpp_slow "    { const SlowHleTimer slow_timer(nids_, library, nid, ctx.gpr[31]);\n      (*bound)(*this, ctx); }\n    if (!stopped_ && g_post_import_hook != nullptr) g_post_import_hook(*this, ctx);")
            set(rt_cpp_slow2 "    { const SlowHleTimer slow_timer(nids_, library, nid, ctx.gpr[31]);\n      function_it->second(*this, ctx); }\n    if (!stopped_ && g_post_import_hook != nullptr) g_post_import_hook(*this, ctx);")
            foreach(needle IN ITEMS "${rt_cpp_dg1}" "${rt_cpp_dg2}" "${rt_cpp_hle}" "${rt_cpp_slow}" "${rt_cpp_slow2}")
                string(FIND "${rt_cpp}" "${needle}" rcp_pos2)
                if(rcp_pos2 EQUAL -1)
                    message(FATAL_ERROR "Cannot find runtime fast-path anchor in runtime.cpp: ${needle}")
                endif()
            endforeach()
            string(REPLACE "${rt_cpp_dg1}"
                "    ++chain_depth_;\n    if (entry_function != nullptr && shared_aot_mem != nullptr) {\n        entry_function(*this, ctx, 0u, *shared_aot_mem);\n    } else {\n        function(*this, ctx);\n    }\n    --chain_depth_;"
                rt_cpp "${rt_cpp}")
            string(REPLACE "${rt_cpp_dg2}"
                "    ++chain_depth_;\n    if (shared_aot_mem != nullptr && generated_unit_entries_[unit_index] != nullptr) {\n        generated_unit_entries_[unit_index](*this, ctx, 0u, *shared_aot_mem);\n    } else {\n        function(*this, ctx);\n    }\n    --chain_depth_;"
                rt_cpp "${rt_cpp}")
            string(REPLACE "${rt_cpp_hle}"
                "    if (hle_histogram_enabled_) [[unlikely]] ++hle_histogram_[hle_key(library, nid)];\n#if !defined(PSPRECOMP_AOT_PRODUCTION_FASTPATHS)\n    trace_hle_call(nids_, library, nid, ctx);\n#endif"
                rt_cpp "${rt_cpp}")
            string(REPLACE "${rt_cpp_slow}"
                "    const std::uint32_t d76_pre_pc = ctx.pc;\n    const std::uint64_t d76_pre_gen = g_runtime_thread_switch_generation_fast;\n#if defined(PSPRECOMP_AOT_PRODUCTION_FASTPATHS)\n    (*bound)(*this, ctx);\n#else\n    { const SlowHleTimer slow_timer(nids_, library, nid, ctx.gpr[31]);\n      (*bound)(*this, ctx); }\n#endif\n    if (!stopped_ && g_post_import_hook != nullptr) {\n        if (ctx.pc == d76_pre_pc && g_runtime_thread_switch_generation_fast == d76_pre_gen)\n            ctx.pc = ctx.gpr[31];\n        g_post_import_hook(*this, ctx);\n    }"
                rt_cpp "${rt_cpp}")
            string(REPLACE "${rt_cpp_slow2}"
                "    const std::uint32_t d76_pre_pc = ctx.pc;\n    const std::uint64_t d76_pre_gen = g_runtime_thread_switch_generation_fast;\n#if defined(PSPRECOMP_AOT_PRODUCTION_FASTPATHS)\n    function_it->second(*this, ctx);\n#else\n    { const SlowHleTimer slow_timer(nids_, library, nid, ctx.gpr[31]);\n      function_it->second(*this, ctx); }\n#endif\n    if (!stopped_ && g_post_import_hook != nullptr) {\n        if (ctx.pc == d76_pre_pc && g_runtime_thread_switch_generation_fast == d76_pre_gen)\n            ctx.pc = ctx.gpr[31];\n        g_post_import_hook(*this, ctx);\n    }"
                rt_cpp "${rt_cpp}")
            set(d76_adapted_rt_cpp "${CMAKE_BINARY_DIR}/driver76_runtime.cpp")
            file(CONFIGURE OUTPUT "${d76_adapted_rt_cpp}" CONTENT "${rt_cpp}" @ONLY)
            list(REMOVE_ITEM d76_core_sources "${d76_rt_cpp_match}")
            list(APPEND d76_core_sources "${d76_adapted_rt_cpp}")
            set_property(TARGET psprecomp_core PROPERTY SOURCES "${d76_core_sources}")
            set_source_files_properties("${d76_adapted_rt_cpp}" TARGET_DIRECTORY psprecomp_core PROPERTIES
                COMPILE_DEFINITIONS "PSPRECOMP_AOT_PRODUCTION_FASTPATHS=1")
        endif()
    endif()
    if(MSVC)
        set(d76_gen_units "${sources}")
        list(FILTER d76_gen_units INCLUDE REGEX "generated_unit_[0-9]+\\.cpp$")
        if(d76_gen_units)
            set(d76_code_units "")
            set(d76_data_units "")
            foreach(d76_u IN LISTS d76_gen_units)
                file(STRINGS "${d76_u}" d76_unsup REGEX "unsupported\\(" LIMIT_COUNT 60)
                list(LENGTH d76_unsup d76_unsup_n)
                if(d76_unsup_n GREATER_EQUAL 60)
                    list(APPEND d76_data_units "${d76_u}")
                else()
                    list(APPEND d76_code_units "${d76_u}")
                endif()
            endforeach()
            if(d76_code_units)
                set_source_files_properties(${d76_code_units} TARGET_DIRECTORY PSPNative PROPERTIES
                    COMPILE_OPTIONS "/O${PSPRECOMP_GENERATED_OPT_LEVEL};/Oi;/Ob1;/GS-;/bigobj;/GL-"
                    COMPILE_DEFINITIONS "PSPRECOMP_AOT_PRODUCTION_FASTPATHS=1;PSPRECOMP_AOT_ASSUME_NO_WRITE_WATCH=1")
            endif()
            if(d76_data_units)
                # Disassembled read-only data regions contain hundreds of unsupported()
                # stubs and irreducible gotos that cause MSVC /O2 /Ob1 to stall for minutes.
                set_source_files_properties(${d76_data_units} TARGET_DIRECTORY PSPNative PROPERTIES
                    COMPILE_OPTIONS "/O1;/Oi;/Ob0;/GS-;/bigobj;/GL-"
                    COMPILE_DEFINITIONS "PSPRECOMP_AOT_PRODUCTION_FASTPATHS=1;PSPRECOMP_AOT_ASSUME_NO_WRITE_WATCH=1")
            endif()
        endif()
    endif()
endfunction()

cmake_language(DEFER CALL driver76_profile)
