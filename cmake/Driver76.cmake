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
        "${src}/sim_controls_patch.inl")
    file(READ "${original}" host)
    file(READ "${src}/driver76.inl" driver)
    file(READ "${src}/psmf.inl" psmf)
    file(READ "${src}/sim_controls_patch.inl" sim_controls_patch)
    string(REPLACE "#include \"vcs_camera_input.hpp\""
        "#include \"vcs_camera_input.hpp\"\n#include \"vcs_fps_overlay.hpp\"\n#include \"vcs_runtime_log.hpp\"\nnamespace vcs { void d76_note_savedata_activity() noexcept; bool d76_wait_while_unfocused() noexcept; }"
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
    string(REPLACE "case 8u: value = 1u; break;                     // language: English"
                   "case 8u: {\n                    const char *lang = std::getenv(\"DRIVER76_LANGUAGE\");\n                    value = 1u;\n                    if (lang) {\n                        if (std::strcmp(lang, \"fr\") == 0) value = 2u;\n                        else if (std::strcmp(lang, \"es\") == 0) value = 3u;\n                        else if (std::strcmp(lang, \"de\") == 0) value = 4u;\n                        else if (std::strcmp(lang, \"it\") == 0) value = 5u;\n                    }\n                    break;\n                }" host "${host}")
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
    string(REPLACE "${ge_async_exec_anchor}" [=[        std::vector<GuestCallbackInvocation> callbacks;
        bool ok = false;
        for (;;) {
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
                    local.state = GeListState::Completed;
                    restore_ge_list_context(local);
                    ge_state.offset_address = 0u;
                    (void)append_ge_callback(local, false, local.callback_token, local.pc, callbacks);
                    ok = true;
                }
            } catch (...) {
                vcs::runtime_log_error("ge-async-exception", "unknown non-std exception on GE worker thread");
                local.state = GeListState::Completed;
                restore_ge_list_context(local);
                ge_state.offset_address = 0u;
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
    const std::uint32_t d76_saved_fbp = ge_state.commands[0x9Cu];
    const std::uint32_t d76_saved_fbw = ge_state.commands[0x9Du];
    const std::uint32_t d76_saved_base = ge_state.commands[kGeCommandBase];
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
            ge_state.commands[0x9Cu] = d76_saved_fbp;
            ge_state.commands[0x9Du] = d76_saved_fbw;
            ge_state.commands[kGeCommandBase] = d76_saved_base;
            ge_state.offset_address = 0u;
            ++ge_draw_state_revision;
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
    string(REPLACE "${ge_finish_ok}" "                d76_ge_consecutive_aborts = 0u;\n                list.pc = next_pc;\n                log_ge_histogram(list);\n                return true;" host "${host}")
    string(REPLACE "${ge_cmd_limit}" "    return d76_abort_corrupted_list(\"GE display list exceeded command safety limit\");" host "${host}")
    string(REPLACE "${ge_step_end}" [=[        d76_prev_pc = op_pc;
        d76_prev_op = op;
        d76_prev_base = ge_state.commands[kGeCommandBase];
        d76_prev_offset = ge_state.offset_address;
        list.pc = next_pc;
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
    file(READ "${src}/savedata.inl" savedata_inl)
    string(REPLACE "${sd_anchor}" "    vcs::d76_note_savedata_activity();\n${savedata_inl}\n${sd_anchor}" host "${host}")
    string(REPLACE "    case 9u: // AUTODELETE\n    case 10u: // DELETE"
                   "    case 6u: // LISTDELETE\n    case 7u: // DELETE\n    case 9u: // AUTODELETE\n    case 10u: // DELETE" host "${host}")

    # Include texture matrix commands 0x40..0x41 in transform updates (upstream stops at 0x3F).
    string(REPLACE "if (command >= 0x2Au && command <= 0x3Fu)\n            update_ge_transform_state(ge_state.transform, command, data);"
                   "if (command >= 0x2Au && command <= 0x41u)\n            update_ge_transform_state(ge_state.transform, command, data);" host "${host}")
    # Include stencil commands (0x24, 0xDC, 0xDD) in GPU draw state revision tracking.
    string(REPLACE "case 0x21u: case 0x22u: case 0x23u: // blend/alpha/depth enable"
                   "case 0x21u: case 0x22u: case 0x23u: case 0x24u: // blend/alpha/depth/stencil enable" host "${host}")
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
        "        static constexpr std::array<std::uint8_t, 256> kD76GeCmdFlags = []() constexpr {\n            std::array<std::uint8_t, 256> t{};\n            for (std::uint32_t c = 0u; c < 256u; ++c) {\n                std::uint8_t f = 0u;\n                if (ge_command_affects_gpu_draw_descriptor(c)) f |= 1u;\n                if (c == 0x17u || (c >= 0x18u && c <= 0x1Bu) || c == 0x53u || (c >= 0x54u && c <= 0x58u) || (c >= 0x5Bu && c <= 0x5Du) || (c >= 0x5Fu && c <= 0x9Au)) f |= 2u;\n                if (c >= 0x3Cu && c <= 0x3Fu) f |= 4u;\n                else if ((c >= 0x42u && c <= 0x47u) || c == 0x4Cu || c == 0x4Du) f |= 8u;\n                if (c >= 0x2Au && c <= 0x41u) f |= 16u;\n                t[c] = f;\n            }\n            return t;\n        }();\n        const std::uint32_t previous_command = ge_state.commands[command];\n        ge_state.commands[command] = op;\n        const std::uint8_t cmd_flags = kD76GeCmdFlags[command];\n        if (cmd_flags != 0u) {\n            if (op != previous_command) {\n                if (cmd_flags & 1u) ++ge_draw_state_revision;\n                if (cmd_flags & 2u) ++ge_lighting_state_revision;\n                if (cmd_flags & 8u) ++ge_camera_state_revision;\n            }\n            if (cmd_flags & 4u) ++ge_camera_state_revision;\n            if (cmd_flags & 16u) update_ge_transform_state(ge_state.transform, command, data);\n        }"
        host "${host}")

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
        "${orig_window}" "${src}/controls.inl" "${src}/camera.inl" "${src}/keybindings.hpp" "${src}/monitors.hpp")
    file(READ "${orig_window}" window_src)
    string(REPLACE "#include \"vcs_vehicle_input.hpp\""
        "#include \"vcs_vehicle_input.hpp\"\n#include \"${src}/keybindings.hpp\"\n#include \"${src}/monitors.hpp\""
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
        "    case WM_KEYDOWN:\n        if (wparam == VK_F1 && (lparam & (1LL << 30)) == 0) {\n            d76_controls_overlay_toggle();\n        }\n        return 0;"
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
        "    case WM_SETFOCUS:\n        state.focused.store(true, std::memory_order_release);\n        d76_audio_set_focus_muted(false);\n        if (state.configuration.fullscreen) {\n            state.mouse_captured = true;\n            d76_update_cursor_clip(window, true);\n        }\n        d76_notify_focus_change();\n        return 0;\n    case WM_KILLFOCUS:\n        state.focused.store(false, std::memory_order_release);\n        d76_audio_set_focus_muted(true);\n        state.mouse_captured = false;\n        d76_update_cursor_clip(window, false);\n        d76_camera_on_focus_lost();\n        return 0;\n    case WM_ACTIVATEAPP:\n        if (wparam == FALSE) {\n            state.focused.store(false, std::memory_order_release);\n            d76_audio_set_focus_muted(true);\n            state.mouse_captured = false;\n            d76_update_cursor_clip(window, false);\n            d76_camera_on_focus_lost();\n        } else {\n            state.focused.store(true, std::memory_order_release);\n            d76_audio_set_focus_muted(false);\n            d76_notify_focus_change();\n        }\n        return 0;\n    case WM_LBUTTONDOWN:\n    case WM_RBUTTONDOWN:\n    case WM_MBUTTONDOWN:\n        if (!state.focused.load(std::memory_order_acquire)) {\n            state.focused.store(true, std::memory_order_release);\n            d76_audio_set_focus_muted(false);\n            d76_notify_focus_change();\n        }\n        if (state.focused.load(std::memory_order_relaxed) && !state.mouse_captured) {\n            state.mouse_captured = true;\n            d76_update_cursor_clip(window, true);\n        }\n        return 0;\n    case WM_ENTERSIZEMOVE:\n        state.mouse_captured = false;\n        d76_update_cursor_clip(window, false);\n        return 0;\n    case WM_MOVE:\n    case WM_SIZE:\n        if (state.mouse_captured && state.focused.load(std::memory_order_relaxed)) {\n            d76_update_cursor_clip(window, true);\n        }\n        break;"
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
        "{PORT_BTN_LEFT, kPadDpadLeft}, {PORT_BTN_RIGHT, kPadDpadRight}, {PORT_BTN_LS, 0x0040u}};"
        window_src "${window_src}")
    string(REPLACE "${sdl_fallback_from}" "        port_input_pad(0, &p);\n        if (p.connected) {" window_src "${window_src}")
    string(REPLACE "${sdl_fallback_end}" "        shaped = true;\n        return true;\n        }\n    }" window_src "${window_src}")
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
        "    if (!state.focused.load(std::memory_order_relaxed)) { g_d76_horn_down.store(false, std::memory_order_relaxed); d76_camera_set_pad_state(0.0f, 0.0f, false); return publish(); }\n\n    bool d76_horn = false;\n    float d76_pad_rx = 0.0f;\n    float d76_pad_ry = 0.0f;\n    d76_apply_keyboard_bindings(input, d76_horn);"
        window_src "${window_src}")
    string(REPLACE "if (!display_window_enabled()) return publish();"
        "if (!display_window_enabled()) { g_d76_horn_down.store(false, std::memory_order_relaxed); d76_camera_set_pad_state(0.0f, 0.0f, false); return publish(); }"
        window_src "${window_src}")
    string(REPLACE "if (!state.ready.load(std::memory_order_acquire)) return publish();"
        "if (!state.ready.load(std::memory_order_acquire)) { g_d76_horn_down.store(false, std::memory_order_relaxed); d76_camera_set_pad_state(0.0f, 0.0f, false); return publish(); }"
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
    set(pad_horn_anchor "            if (b & kPadDpadRight) input.buttons |= kPspRight;")
    string(FIND "${window_src}" "${pad_horn_anchor}" ph_pos)
    if(ph_pos EQUAL -1)
        message(FATAL_ERROR "Cannot find gamepad D-Pad block in display_window.cpp")
    endif()
    string(REPLACE "${pad_horn_anchor}"
        "${pad_horn_anchor}\n            if ((b & 0x0040u) || ((b & kPadA) && (b & kPadB))) d76_horn = true;"
        window_src "${window_src}")
    set(pad_cam_anchor "            const int camera_x = stick_to_psp(pad.gamepad.rx, false, dead_zone) - 128;\n            int camera_y = stick_to_psp(pad.gamepad.ry, false, dead_zone) - 128;")
    string(FIND "${window_src}" "${pad_cam_anchor}" pc_pos)
    if(pc_pos EQUAL -1)
        message(FATAL_ERROR "Cannot find gamepad right-stick camera block in display_window.cpp")
    endif()
    string(REPLACE "${pad_cam_anchor}"
        "${pad_cam_anchor}\n            d76_pad_rx = static_cast<float>(std::clamp(camera_x, -127, 127)) / 127.0f;\n            d76_pad_ry = static_cast<float>(std::clamp(camera_y, -127, 127)) / 127.0f;"
        window_src "${window_src}")
    set(end_input_anchor "    return publish();\n}\n\nbool display_window_close_requested() {")
    string(FIND "${window_src}" "${end_input_anchor}" ei_pos)
    if(ei_pos EQUAL -1)
        message(FATAL_ERROR "Cannot find display_window_input tail in display_window.cpp")
    endif()
    string(REPLACE "${end_input_anchor}"
        "    g_d76_horn_down.store(d76_horn, std::memory_order_relaxed);\n    d76_camera_set_pad_state(d76_pad_rx, d76_pad_ry, input.accelerate || input.brake || input.analog_x != 128u);\n    return publish();\n}\n\nbool d76_horn_down() noexcept {\n    return g_d76_horn_down.load(std::memory_order_relaxed);\n}\n\nbool d76_wait_while_unfocused() noexcept {\n    if (!display_window_enabled()) return false;\n    WindowState &state = window_state();\n    if (!state.ready.load(std::memory_order_acquire)) return false;\n    if (state.focused.load(std::memory_order_acquire) ||\n        state.close_requested.load(std::memory_order_acquire)) {\n        return false;\n    }\n    std::unique_lock<std::mutex> lock(g_d76_focus_mutex);\n    while (!state.focused.load(std::memory_order_acquire) &&\n           !state.close_requested.load(std::memory_order_acquire)) {\n        g_d76_focus_cv.wait_for(lock, std::chrono::milliseconds(50), [&state] {\n            return state.focused.load(std::memory_order_acquire) ||\n                   state.close_requested.load(std::memory_order_acquire);\n        });\n        if (!state.focused.load(std::memory_order_acquire) &&\n            !state.close_requested.load(std::memory_order_acquire)) {\n            const HWND hwnd = state.window.load(std::memory_order_acquire);\n            if (hwnd != nullptr && GetForegroundWindow() == hwnd) {\n                state.focused.store(true, std::memory_order_release);\n                d76_audio_set_focus_muted(false);\n                break;\n            }\n        }\n    }\n    return true;\n}\n\nbool display_window_close_requested() {"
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
    set(window_src "${tbefore}if (controls.modern_control_scheme) {\n                if (pad.gamepad.right_trigger > 64u) { input.accelerate = true; input.buttons |= kPspCross; }\n                if (pad.gamepad.left_trigger > 64u) { input.brake = true; input.buttons |= kPspSquare; }\n            } else {\n                // Native PSP gamepad layout: L1/L2 -> PSP L, R1/R2 -> PSP R, face buttons 1:1.\n                if (pad.gamepad.left_trigger > 64u) input.buttons |= kPspLTrigger;\n                if (pad.gamepad.right_trigger > 64u) input.buttons |= kPspRTrigger;\n            }${tafter}")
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
        "${src}/camera.inl;${src}/keybindings.hpp")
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

    # Allow [Keyboard] section, Controls.ControlsOverlay, and Display.Monitor
    # in PSPNative.ini without warnings, and resolve Desktop resolutions against
    # the user's selected monitor.
    set(orig_cfg "${CMAKE_SOURCE_DIR}/host/vcs_config.cpp")
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${orig_cfg}" "${src}/monitors.hpp")
    file(READ "${orig_cfg}" cfg_src)
    set(cfg_anchor "section == \"simulate hdr\") {")
    set(cfg_ctrl_anchor "    if (key == \"invertcameray\") {")
    set(cfg_disp_anchor "    if (key == \"showfps\" || key == \"fpscounter\") {")
    set(cfg_surf_anchor "        return {static_cast<std::uint32_t>(std::max(320, GetSystemMetrics(SM_CXSCREEN))),\n                static_cast<std::uint32_t>(std::max(180, GetSystemMetrics(SM_CYSCREEN)))};")
    set(cfg_int_anchor "        return {static_cast<std::uint32_t>(std::max(480, GetSystemMetrics(SM_CXSCREEN))),\n                static_cast<std::uint32_t>(std::max(272, GetSystemMetrics(SM_CYSCREEN)))};")
    foreach(needle IN ITEMS "${cfg_anchor}" "${cfg_ctrl_anchor}" "${cfg_disp_anchor}" "${cfg_surf_anchor}" "${cfg_int_anchor}")
        string(FIND "${cfg_src}" "${needle}" cfg_pos)
        if(cfg_pos EQUAL -1)
            message(FATAL_ERROR "Cannot find anchor in vcs_config.cpp: ${needle}")
        endif()
    endforeach()
    string(REPLACE "#include \"vcs_config.hpp\""
        "#include \"vcs_config.hpp\"\n#include \"${src}/monitors.hpp\"\nnamespace vcs {\nnamespace { int g_d76_monitor_index = -1; }\nint d76_selected_monitor_index() noexcept {\n    if (const char *env = std::getenv(\"DRIVER76_MONITOR\"); env && *env) {\n        char *end = nullptr;\n        const long v = std::strtol(env, &end, 10);\n        if (end != env && *end == '\\0' && v >= -1 && v <= 64) return static_cast<int>(v);\n    }\n    return g_d76_monitor_index;\n}\n}"
        cfg_src "${cfg_src}")
    string(REPLACE "${cfg_anchor}" "section == \"simulate hdr\" || section == \"keyboard\") {" cfg_src "${cfg_src}")
    string(REPLACE "${cfg_ctrl_anchor}"
        "    if (key == \"controlsoverlay\") { bool ignored{}; (void)parse_bool(value, ignored); return; }\n${cfg_ctrl_anchor}"
        cfg_src "${cfg_src}")
    string(REPLACE "${cfg_disp_anchor}"
        "    if (key == \"monitor\" || key == \"display\") {\n        char *end = nullptr;\n        const long idx = std::strtol(trim_copy(value).c_str(), &end, 10);\n        if (end != nullptr && *end == 0 && idx >= -1 && idx <= 64) g_d76_monitor_index = static_cast<int>(idx);\n        return;\n    }\n${cfg_disp_anchor}"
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

    # Feed Driver '76's PS2 controller struct (L_08A2B300 in generated_unit_0068.cpp)
    # with raw mouse / gamepad right-stick camera floats (bypassing the 45-count PS2
    # analog deadzone) and dedicated BUTTON_LEFT_THUMB horn input.
    set(orig_u68 "")
    foreach(s IN LISTS sources)
        if(s MATCHES "generated_unit_0068\\.cpp$")
            set(orig_u68 "${s}")
            break()
        endif()
    endforeach()
    if(orig_u68)
        set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${orig_u68}")
        file(READ "${orig_u68}" u68_src)
        set(u68_hdr "#include <limits>")
        set(u68_anchor "L_08A2B534:\n    d76_gpr[2] = (d76_gpr[18] | 0u);")
        string(FIND "${u68_src}" "${u68_anchor}" u68_pos)
        if(u68_pos EQUAL -1)
            message(FATAL_ERROR "Cannot find controller update hook L_08A2B534 in generated_unit_0068.cpp")
        endif()
        string(REPLACE "${u68_hdr}"
            "${u68_hdr}\n#include <algorithm>\nnamespace vcs { int vcs_camera_axis_x() noexcept; int vcs_camera_axis_y() noexcept; bool d76_horn_down() noexcept; }"
            u68_src "${u68_src}")
        string(REPLACE "${u68_anchor}" [=[L_08A2B534:
    {
        const std::uint8_t d76_horn_val = vcs::d76_horn_down() ? 255u : 0u;
        aot_mem.aot_store8(d76_gpr[17] + 128u, d76_horn_val);
        aot_mem.aot_store8(d76_gpr[17] + 166u, d76_horn_val);
        const float d76_rx = std::clamp(static_cast<float>(vcs::vcs_camera_axis_x()) / 127.0f, -1.0f, 1.0f);
        const float d76_ry = std::clamp(static_cast<float>(vcs::vcs_camera_axis_y()) / 127.0f, -1.0f, 1.0f);
        const std::uint32_t d76_rxb = __builtin_bit_cast(std::uint32_t, d76_rx);
        const std::uint32_t d76_ryb = __builtin_bit_cast(std::uint32_t, d76_ry);
        aot_mem.aot_store32(d76_gpr[17] + 60u, d76_rxb);
        aot_mem.aot_store32(d76_gpr[17] + 64u, d76_ryb);
        aot_mem.aot_store32(d76_gpr[17] + 76u, d76_rxb);
        aot_mem.aot_store32(d76_gpr[17] + 80u, d76_ryb);
    }
    d76_gpr[2] = (d76_gpr[18] | 0u);]=]
            u68_src "${u68_src}")
        file(MAKE_DIRECTORY "${CMAKE_BINARY_DIR}/d76_gen")
        set(adapted_u68 "${CMAKE_BINARY_DIR}/d76_gen/generated_unit_0068.cpp")
        file(CONFIGURE OUTPUT "${adapted_u68}" CONTENT "${u68_src}" @ONLY)
        get_filename_component(d76_u68_dir "${orig_u68}" DIRECTORY)
        target_include_directories(PSPNative PRIVATE "${d76_u68_dir}")
        list(REMOVE_ITEM sources "${orig_u68}")
        list(APPEND sources "${adapted_u68}")
    endif()

    # Direct mouse & right-stick camera look for both on-foot (CCharacterCamera::Update
    # at L_08A12EAC) and in-vehicle chase/bonnet cameras (CChaseCamera_LookAround at
    # L_08A13FA0/L_08A13F88 and CChaseCamera pitch at L_08A10690/L_08A10718).
    set(orig_u65 "")
    foreach(s IN LISTS sources)
        if(s MATCHES "generated_unit_0065\\.cpp$")
            set(orig_u65 "${s}")
            break()
        endif()
    endforeach()
    if(orig_u65)
        set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${orig_u65}")
        file(READ "${orig_u65}" u65_src)
        set(u65_hdr "#include <limits>")
        set(u65_char_anchor "L_08A12EAC:\n    { const float fs = d76_fpr[26];")
        set(u65_veh_init_anchor "L_08A13FA0:\n    d76_gpr[29] = (d76_gpr[29] + static_cast<std::uint32_t>(-16));")
        set(u65_veh_yaw_anchor "L_08A13F88:\n    d76_fpr[20] = __builtin_bit_cast(float, aot_mem.aot_load32(d76_gpr[29] + static_cast<std::uint32_t>(28)));")
        set(u65_veh_pitch_anchor "L_08A10690:\n    { const std::uint32_t vfpu_address = d76_gpr[2] + static_cast<std::uint32_t>(0);")
        set(u65_veh_axis_anchor "L_08A10718:\n    d76_gpr[23] = (d76_gpr[29] + static_cast<std::uint32_t>(688));\n    d76_gpr[4] = (d76_gpr[23] | 0u);\n    d76_gpr[31] = (0x08A10728u);\n    d76_gpr[5] = (d76_gpr[19] | 0u);")
        foreach(needle IN ITEMS "${u65_char_anchor}" "${u65_veh_init_anchor}" "${u65_veh_yaw_anchor}" "${u65_veh_pitch_anchor}" "${u65_veh_axis_anchor}")
            string(FIND "${u65_src}" "${needle}" u65_pos)
            if(u65_pos EQUAL -1)
                message(FATAL_ERROR "Cannot find camera hook in generated_unit_0065.cpp: ${needle}")
            endif()
        endforeach()
        string(REPLACE "${u65_hdr}"
            "${u65_hdr}\nnamespace vcs { void d76_apply_character_camera(float &, float &, float &, float &) noexcept; void d76_reset_vehicle_camera() noexcept; std::uint32_t d76_update_vehicle_camera_yaw(std::uint32_t) noexcept; float d76_vehicle_camera_pitch() noexcept; }"
            u65_src "${u65_src}")
        string(REPLACE "${u65_char_anchor}" [=[L_08A12EAC:
    {
        float d76_curr_pitch = __builtin_bit_cast(float, aot_mem.aot_load32(d76_gpr[16] + 192u));
        vcs::d76_apply_character_camera(d76_fpr[13], d76_fpr[14], d76_fpr[15], d76_curr_pitch);
        aot_mem.aot_store32(d76_gpr[16] + 196u, __builtin_bit_cast(std::uint32_t, d76_fpr[15]));
        aot_mem.aot_store32(d76_gpr[16] + 192u, __builtin_bit_cast(std::uint32_t, d76_curr_pitch));
    }
    { const float fs = d76_fpr[26];]=]
            u65_src "${u65_src}")
        string(REPLACE "${u65_veh_init_anchor}" [=[L_08A13FA0:
    vcs::d76_reset_vehicle_camera();
    d76_gpr[29] = (d76_gpr[29] + static_cast<std::uint32_t>(-16));]=]
            u65_src "${u65_src}")
        string(REPLACE "${u65_veh_yaw_anchor}" [=[L_08A13F88:
    d76_gpr[2] = vcs::d76_update_vehicle_camera_yaw(d76_gpr[2]);
    d76_fpr[20] = __builtin_bit_cast(float, aot_mem.aot_load32(d76_gpr[29] + static_cast<std::uint32_t>(28)));]=]
            u65_src "${u65_src}")
        string(REPLACE "${u65_veh_pitch_anchor}" [=[L_08A10690:
    {
        const float d76_vp = vcs::d76_vehicle_camera_pitch();
        if (d76_vp != 0.0f) {
            const float d76_orig_p = __builtin_bit_cast(float, aot_mem.aot_load32(d76_gpr[29] + 164u));
            aot_mem.aot_store32(d76_gpr[29] + 164u, __builtin_bit_cast(std::uint32_t, d76_orig_p + d76_vp));
        }
    }
    { const std::uint32_t vfpu_address = d76_gpr[2] + static_cast<std::uint32_t>(0);]=]
            u65_src "${u65_src}")
        string(REPLACE "${u65_veh_axis_anchor}" [=[L_08A10718:
    d76_gpr[23] = (d76_gpr[29] + static_cast<std::uint32_t>(688));
    d76_gpr[4] = (d76_gpr[23] | 0u);
    d76_gpr[31] = (0x08A10728u);
    d76_gpr[5] = (vcs::d76_vehicle_camera_pitch() != 0.0f) ? (d76_gpr[29] + 288u) : (d76_gpr[19] | 0u);]=]
            u65_src "${u65_src}")
        file(MAKE_DIRECTORY "${CMAKE_BINARY_DIR}/d76_gen")
        set(adapted_u65 "${CMAKE_BINARY_DIR}/d76_gen/generated_unit_0065.cpp")
        file(CONFIGURE OUTPUT "${adapted_u65}" CONTENT "${u65_src}" @ONLY)
        get_filename_component(d76_u65_dir "${orig_u65}" DIRECTORY)
        target_include_directories(PSPNative PRIVATE "${d76_u65_dir}")
        list(REMOVE_ITEM sources "${orig_u65}")
        list(APPEND sources "${adapted_u65}")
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
        }]=] gm_hdr "${gm_hdr}")
    file(MAKE_DIRECTORY "${CMAKE_BINARY_DIR}/d76_inc/psprecomp")
    file(CONFIGURE OUTPUT "${CMAKE_BINARY_DIR}/d76_inc/psprecomp/guest_memory.hpp" CONTENT "${gm_hdr}" @ONLY)
    target_include_directories(PSPNative BEFORE PRIVATE "${CMAKE_BINARY_DIR}/d76_inc")
    if(MSVC)
        set(d76_gen_units "${sources}")
        list(FILTER d76_gen_units INCLUDE REGEX "generated_unit_[0-9]+\\.cpp$")
        if(d76_gen_units)
            set_source_files_properties(${d76_gen_units} TARGET_DIRECTORY PSPNative PROPERTIES
                COMPILE_OPTIONS "/O${PSPRECOMP_GENERATED_OPT_LEVEL};/Oi;/Ob0;/bigobj;/GL-"
                COMPILE_DEFINITIONS "PSPRECOMP_AOT_PRODUCTION_FASTPATHS=1;PSPRECOMP_AOT_ASSUME_NO_WRITE_WATCH=1")
        endif()
    endif()
endfunction()

cmake_language(DEFER CALL driver76_profile)
