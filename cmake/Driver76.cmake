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
        "${src}/profile_name.inl" "${src}/vblank.inl")
    file(READ "${original}" host)
    file(READ "${src}/driver76.inl" driver)
    file(READ "${src}/psmf.inl" psmf)
    set(anchor "static const auto tick_now = current_tick;")
    string(FIND "${host}" "${anchor}" pos)
    if(pos EQUAL -1)
        message(FATAL_ERROR "Unexpected PSPRecomp host version")
    endif()
    string(REPLACE "${anchor}" "${anchor}\n${driver}\n${psmf}" host "${host}")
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
    string(REPLACE "${synth_inc}" "${synth_inc}\n    if (!present_vblank_frame(rt, ctx)) return true;" host "${host}")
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
    set(present_start "const FramebufferDescription displayed{")
    set(present_end "const std::uint64_t period = virtual_vblank_period_us();\n        const std::uint32_t delay")
    string(FIND "${host}" "${present_start}" pfirst)
    string(FIND "${host}" "${present_end}" plast)
    if(pfirst EQUAL -1 OR plast LESS_EQUAL pfirst)
        message(FATAL_ERROR "Cannot find VBlank presentation block in PSPRecomp host")
    endif()
    string(SUBSTRING "${host}" 0 ${pfirst} pbefore)
    string(SUBSTRING "${host}" ${plast} -1 pafter)
    set(host "${pbefore}if (!present_vblank_frame(rt, ctx)) return;\n        ${pafter}")
    set(present_anchor "bool execute_ge_list(psprecomp::Runtime &runtime, GeListRecord &list,")
    string(FIND "${host}" "${present_anchor}" pos)
    if(pos EQUAL -1)
        message(FATAL_ERROR "Cannot find execute_ge_list in PSPRecomp host")
    endif()
    file(READ "${src}/vblank.inl" vblank_present)
    string(REPLACE "${present_anchor}" "${vblank_present}\n${present_anchor}" host "${host}")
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
    set(adapted "${CMAKE_BINARY_DIR}/driver76_profile.cpp")
    file(CONFIGURE OUTPUT "${adapted}" CONTENT "${host}" @ONLY)
    get_target_property(sources PSPNative SOURCES)
    if(NOT original IN_LIST sources)
        message(FATAL_ERROR "Cannot find the generic profile in PSPNative")
    endif()
    list(REMOVE_ITEM sources "${original}")
    list(APPEND sources "${adapted}")

    # Replace the generic GTA VCS keyboard/gamepad bindings with Driver '76's
    # native PC keyboard/mouse controls and native PSP 1:1 gamepad controls
    # (with optional ModernControlScheme=true for RT/LT gas/brake).
    set(orig_window "${CMAKE_SOURCE_DIR}/host/display_window.cpp")
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${orig_window}" "${src}/controls.inl")
    file(READ "${orig_window}" window_src)
    # Fall through to XInput if SDL3 port_input initializes with no connected pad.
    set(sdl_fallback_from "        port_input_pad(0, &p);\n        if (!p.connected) return false;")
    set(sdl_fallback_end "        shaped = true;\n        return true;\n    }")
    string(FIND "${window_src}" "${sdl_fallback_from}" sfirst)
    string(FIND "${window_src}" "${sdl_fallback_end}" slast)
    if(sfirst EQUAL -1 OR slast LESS_EQUAL sfirst)
        message(FATAL_ERROR "Cannot find SDL3 port_input pad reader in display_window.cpp")
    endif()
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
    set(drive_anchor "input.accelerate = key_down(kMoveForward);\n    input.brake = key_down(kMoveBack);")
    string(FIND "${window_src}" "${drive_anchor}" pos)
    if(pos EQUAL -1)
        message(FATAL_ERROR "Cannot find WASD drive input hook in display_window.cpp")
    endif()
    string(REPLACE "${drive_anchor}"
        "${drive_anchor}\n    if (input.accelerate) input.buttons |= kPspCross;\n    if (input.brake && !key_down(VK_LSHIFT) && !key_down(VK_LMENU)) input.buttons |= kPspSquare;"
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
    include("${CMAKE_CURRENT_FUNCTION_LIST_DIR}/Driver76GeFixes.cmake")
    driver76_apply_ge_fixes(sources)
    set_property(TARGET PSPNative PROPERTY SOURCES "${sources}")
endfunction()

cmake_language(DEFER CALL driver76_profile)
