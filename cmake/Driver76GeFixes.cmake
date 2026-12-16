# Driver '76 ReLifted GE & DX12 rendering fixes applied at configure time without
# modifying the pinned .local/PSPRecomp checkout.
function(driver76_apply_ge_fixes sources_var)
    set(sources "${${sources_var}}")
    set(host_dir "${CMAKE_SOURCE_DIR}/host")

    # 1. Extend GeGpuDrawDescriptor with PSP hardware stencil state.
    set(orig_hdr "${host_dir}/ge_gpu_backend.hpp")
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${orig_hdr}")
    file(READ "${orig_hdr}" hdr_src)
    set(hdr_anchor "    bool clear_depth{};")
    string(FIND "${hdr_src}" "${hdr_anchor}" pos)
    if(pos EQUAL -1)
        message(FATAL_ERROR "Cannot find clear_depth in ge_gpu_backend.hpp")
    endif()
    string(REPLACE "${hdr_anchor}"
        "${hdr_anchor}\n    bool stencil_test_enabled{};\n    std::uint32_t stencil_function{};\n    std::uint32_t stencil_reference{};\n    std::uint32_t stencil_mask{};\n    std::uint32_t stencil_sfail{};\n    std::uint32_t stencil_zfail{};\n    std::uint32_t stencil_zpass{};\n    std::uint32_t min_z{0u};\n    std::uint32_t max_z{65535u};"
        hdr_src "${hdr_src}")
    file(CONFIGURE OUTPUT "${CMAKE_BINARY_DIR}/ge_gpu_backend.hpp" CONTENT "${hdr_src}" @ONLY)

    # 2. Patch ge_renderer.cpp to decode GE stencil commands (0x24, 0xDC, 0xDD)
    #    and propagate clear-alpha stencil clears.
    set(orig_ge "${host_dir}/ge_renderer.cpp")
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${orig_ge}")
    file(READ "${orig_ge}" ge_src)
    driver76_batch_renderer(ge_src)

    set(eff_anchor "    draw.color_write_mask =\n        (draw.clear_color ? 0x00000000u : 0x00FFFFFFu) |\n        (draw.clear_alpha ? 0x00000000u : 0xFF000000u);")
    string(FIND "${ge_src}" "${eff_anchor}" pos)
    if(pos EQUAL -1)
        message(FATAL_ERROR "Cannot find gpu_effective_draw_descriptor in ge_renderer.cpp")
    endif()
    string(REPLACE "${eff_anchor}"
        "${eff_anchor}\n    draw.min_z = 0u;\n    draw.max_z = 65535u;\n    draw.stencil_test_enabled = draw.clear_alpha;\n    if (draw.clear_alpha) {\n        draw.stencil_function = 1u;\n        draw.stencil_mask = 0xFFu;\n        draw.stencil_sfail = 2u;\n        draw.stencil_zfail = 2u;\n        draw.stencil_zpass = 2u;\n    }"
        ge_src "${ge_src}")

    set(rect_anchor "    const GeGpuDrawDescriptor effective_draw = gpu_effective_draw_descriptor(draw);\n    const bool sampled_texture_ready = effective_draw.texture_enabled &&\n        ge_gpu_backend_texture_available(effective_draw);\n\n    Color color = b.color;")
    string(FIND "${ge_src}" "${rect_anchor}" pos)
    if(pos EQUAL -1)
        message(FATAL_ERROR "Cannot find accumulate_gpu_rectangle anchor in ge_renderer.cpp")
    endif()
    string(REPLACE "${rect_anchor}"
        "    GeGpuDrawDescriptor effective_draw = gpu_effective_draw_descriptor(draw);\n    if (effective_draw.clear_mode && effective_draw.clear_alpha)\n        effective_draw.stencil_reference = b.color.a;\n    const bool sampled_texture_ready = effective_draw.texture_enabled &&\n        ge_gpu_backend_texture_available(effective_draw);\n\n    Color color = b.color;"
        ge_src "${ge_src}")

    set(alpha_anchor "            gpu_draw.alpha_mask = (alpha_test >> 16u) & 0xFFu;")
    string(FIND "${ge_src}" "${alpha_anchor}" pos)
    if(pos EQUAL -1)
        message(FATAL_ERROR "Cannot find alpha_mask decode in ge_renderer.cpp")
    endif()
    string(REPLACE "${alpha_anchor}"
        "${alpha_anchor}\n            const std::uint32_t stencil_test = data24(commands[0xDCu]);\n            const std::uint32_t stencil_op = data24(commands[0xDDu]);\n            gpu_draw.stencil_test_enabled = (data24(commands[0x24u]) & 1u) != 0u;\n            gpu_draw.stencil_function = stencil_test & 7u;\n            gpu_draw.stencil_reference = (stencil_test >> 8u) & 0xFFu;\n            gpu_draw.stencil_mask = (stencil_test >> 16u) & 0xFFu;\n            gpu_draw.stencil_sfail = stencil_op & 7u;\n            gpu_draw.stencil_zfail = (stencil_op >> 8u) & 7u;\n            gpu_draw.stencil_zpass = (stencil_op >> 16u) & 7u;\n            const std::uint32_t d76_min_z = data24(commands[0xD6u]) & 0xFFFFu;\n            const std::uint32_t d76_max_z = data24(commands[0xD7u]) & 0xFFFFu;\n            gpu_draw.min_z = d76_min_z;\n            gpu_draw.max_z = (d76_min_z == 0u && d76_max_z == 0u) ? 65535u : d76_max_z;"
        ge_src "${ge_src}")

    # PSP GE hardware guard-band range culling on CPU triangle path: reject
    # triangles with any in-front vertex outside the 12.4 fixed-point [0, 4096)
    # drawing space before XY clipping can stretch sentinel strip-break vertices.
    set(cpu_clip_anchor "    const bool depth_clip_enabled = (data24(commands[0x1Cu]) & 1u) != 0u;\n    // Same reason as the scratch inside clip_triangle: a plain local would")
    string(FIND "${ge_src}" "${cpu_clip_anchor}" pos)
    if(pos EQUAL -1)
        message(FATAL_ERROR "Cannot find cpu_clip_anchor in ge_renderer.cpp")
    endif()
    string(REPLACE "${cpu_clip_anchor}"
        "    const bool depth_clip_enabled = (data24(commands[0x1Cu]) & 1u) != 0u;\n    {\n        const float scale_x = decode_float24(data24(commands[0x42u]));\n        const float scale_y = decode_float24(data24(commands[0x43u]));\n        const float center_x = decode_float24(data24(commands[0x45u]));\n        const float center_y = decode_float24(data24(commands[0x46u]));\n        const auto outside_guardband = [&](const Vertex &v) noexcept -> bool {\n            if (!std::isfinite(v.w) || v.w <= 1.0e-12f) return false;\n            if (depth_clip_enabled && (v.z < -v.w || v.z > v.w)) return false;\n            const float inv_w = 1.0f / v.w;\n            const float raw_x = v.x * inv_w * scale_x + center_x;\n            const float raw_y = v.y * inv_w * scale_y + center_y;\n            return !std::isfinite(raw_x) || !std::isfinite(raw_y) ||\n                   raw_x < 0.0f || raw_x >= 4096.0f ||\n                   raw_y < 0.0f || raw_y >= 4096.0f;\n        };\n        if (outside_guardband(a) || outside_guardband(b) || outside_guardband(c)) return;\n    }\n    // Same reason as the scratch inside clip_triangle: a plain local would"
        ge_src "${ge_src}")

    set(adapted_ge "${CMAKE_BINARY_DIR}/driver76_ge_renderer.cpp")
    file(CONFIGURE OUTPUT "${adapted_ge}" CONTENT "${ge_src}" @ONLY)
    list(REMOVE_ITEM sources "${orig_ge}")
    list(APPEND sources "${adapted_ge}")

    # 3. Patch ge_gpu_backend_dx12.cpp:
    #    - Always allocate a depth-stencil format with an 8-bit stencil plane (D24S8 / D32FS8)
    #    - Full hardware stencil test & ops + OMSetStencilRef + DSV stencil clear
    #    - PSP double-alpha blend factors (GU_DOUBLE_SRC_ALPHA / 1-2*SrcAlpha)
    #    - Preserve smooth fragment alpha before D3D12 hardware blending on GU_PSM_5551 targets
    set(orig_dx12 "${host_dir}/ge_gpu_backend_dx12.cpp")
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${orig_dx12}")
    file(READ "${orig_dx12}" dx12_src)

    set(pix_anchor "    out.framebuffer_format = draw.framebuffer_format & 3u;")
    string(FIND "${dx12_src}" "${pix_anchor}" pos)
    if(pos EQUAL -1)
        message(FATAL_ERROR "Cannot find framebuffer_format in ge_gpu_backend_dx12.cpp")
    endif()
    string(REPLACE "${pix_anchor}"
        "    const std::uint32_t bsrc = draw.blend_source_factor & 0xFu;\n    const std::uint32_t bdst = draw.blend_dest_factor & 0xFu;\n    const bool double_blend_alpha = draw.blend_enabled && !draw.clear_mode &&\n        (bsrc == 6u || bsrc == 7u || bdst == 6u || bdst == 7u);\n    out.framebuffer_format = (draw.framebuffer_format & 3u) | (double_blend_alpha ? 0x10u : 0u);"
        dx12_src "${dx12_src}")

    set(dfmt_anchor "DXGI_FORMAT requested_depth_format(std::uint32_t bits) noexcept {\n    if (bits <= 16u) return DXGI_FORMAT_D16_UNORM;\n    if (bits <= 24u) return DXGI_FORMAT_D24_UNORM_S8_UINT;\n    return DXGI_FORMAT_D32_FLOAT;\n}")
    string(FIND "${dx12_src}" "${dfmt_anchor}" pos)
    if(pos EQUAL -1)
        message(FATAL_ERROR "Cannot find requested_depth_format in ge_gpu_backend_dx12.cpp")
    endif()
    string(REPLACE "${dfmt_anchor}"
        "bool depth_format_has_stencil(DXGI_FORMAT format) noexcept {\n    return format == DXGI_FORMAT_D24_UNORM_S8_UINT || format == DXGI_FORMAT_D32_FLOAT_S8X24_UINT;\n}\n\nDXGI_FORMAT requested_depth_format(std::uint32_t bits) noexcept {\n    if (bits <= 24u) return DXGI_FORMAT_D24_UNORM_S8_UINT;\n    return DXGI_FORMAT_D32_FLOAT_S8X24_UINT;\n}"
        dx12_src "${dx12_src}")

    set(dfallback_anchor "    if (!format_supports_depth(s.device.Get(), s.depth_format)) {\n        s.depth_format = DXGI_FORMAT_D32_FLOAT;\n        s.depth_bits = 32u;\n    }")
    string(FIND "${dx12_src}" "${dfallback_anchor}" pos)
    if(pos EQUAL -1)
        message(FATAL_ERROR "Cannot find depth format fallback in ge_gpu_backend_dx12.cpp")
    endif()
    string(REPLACE "${dfallback_anchor}"
        "    if (!format_supports_depth(s.device.Get(), s.depth_format)) {\n        if (format_supports_depth(s.device.Get(), DXGI_FORMAT_D24_UNORM_S8_UINT)) {\n            s.depth_format = DXGI_FORMAT_D24_UNORM_S8_UINT;\n            s.depth_bits = 24u;\n        } else {\n            s.depth_format = DXGI_FORMAT_D32_FLOAT;\n            s.depth_bits = 32u;\n        }\n    }"
        dx12_src "${dx12_src}")

    set(pkey_anchor "    key |= static_cast<std::uint64_t>(color_write_mask(draw) & 0xFu) << 8u;\n    return key;")
    string(FIND "${dx12_src}" "${pkey_anchor}" pos)
    if(pos EQUAL -1)
        message(FATAL_ERROR "Cannot find pipeline_key end in ge_gpu_backend_dx12.cpp")
    endif()
    string(REPLACE "${pkey_anchor}"
        "    key |= static_cast<std::uint64_t>(color_write_mask(draw) & 0xFu) << 8u;\n    if (draw.stencil_test_enabled) {\n        const std::uint32_t swm = (~(draw.color_write_mask >> 24u)) & 0xFFu;\n        key |= (std::uint64_t{1} << 27u) |\n               (static_cast<std::uint64_t>(draw.stencil_function & 7u) << 28u) |\n               (static_cast<std::uint64_t>(draw.stencil_sfail & 7u) << 31u) |\n               (static_cast<std::uint64_t>(draw.stencil_zfail & 7u) << 34u) |\n               (static_cast<std::uint64_t>(draw.stencil_zpass & 7u) << 37u) |\n               (static_cast<std::uint64_t>(draw.stencil_mask & 0xFFu) << 40u) |\n               (static_cast<std::uint64_t>(swm) << 48u);\n    }\n    return key;"
        dx12_src "${dx12_src}")

    set(merge_anchor "    if (pipeline_key(a.draw) != pipeline_key(b.draw)) return false;")
    string(FIND "${dx12_src}" "${merge_anchor}" pos)
    if(pos EQUAL -1)
        message(FATAL_ERROR "Cannot find adjacent_batch_merge_compatible pipeline_key check")
    endif()
    string(REPLACE "${merge_anchor}"
        "${merge_anchor}\n    if (a.draw.stencil_test_enabled != b.draw.stencil_test_enabled) return false;\n    if (a.draw.stencil_test_enabled && (a.draw.stencil_reference & 0xFFu) != (b.draw.stencil_reference & 0xFFu)) return false;\n    if (a.draw.min_z != b.draw.min_z || a.draw.max_z != b.draw.max_z) return false;\n    if (a.bound_srv_index != b.bound_srv_index || a.bound_sampler_index != b.bound_sampler_index) return false;"
        dx12_src "${dx12_src}")

    # Only hash CLUT state in texture_key() for indexed formats (T4/T8/T16/T32),
    # preventing non-indexed textures (like Driver '76's RGBA8888 sky dome texture)
    # from minting stale duplicate cache entries whenever a prior draw changed CLUTs.
    set(tkey_clut_anchor "    key = hash_mix(key, draw.texture_format);\n    key = hash_mix(key, draw.clut_address);\n    key = hash_mix(key, draw.clut_format);\n    key = hash_mix(key, draw.clut_shift);\n    key = hash_mix(key, draw.clut_mask);\n    key = hash_mix(key, draw.clut_start);\n    key = hash_mix(key, draw.clut_checksum);")
    string(FIND "${dx12_src}" "${tkey_clut_anchor}" pos)
    if(pos EQUAL -1)
        message(FATAL_ERROR "Cannot find texture_key CLUT block in ge_gpu_backend_dx12.cpp")
    endif()
    string(REPLACE "${tkey_clut_anchor}"
        "    key = hash_mix(key, draw.texture_format);\n    if (draw.texture_format >= 4u && draw.texture_format <= 7u) {\n        key = hash_mix(key, draw.clut_address);\n        key = hash_mix(key, draw.clut_format);\n        key = hash_mix(key, draw.clut_shift);\n        key = hash_mix(key, draw.clut_mask);\n        key = hash_mix(key, draw.clut_start);\n        key = hash_mix(key, draw.clut_checksum);\n    }"
        dx12_src "${dx12_src}")

    # Capture texture SRV/sampler on each Dx12Batch at draw accumulation time and
    # keep retired SRVs alive until after the current frame's fence completes so
    # mid-frame texture replacements/evictions can never corrupt earlier batches.
    set(batch_struct_anchor "    GeGpuHardwareTransform transform{};\n};")
    set(retire_srv_anchor "    if (!s.fence || retire_after == 0u || s.fence->GetCompletedValue() >= retire_after)")
    set(acc_col_batch_anchor "        batch.feedback_address = feedback_address;\n        (void)append_or_merge_batch(s, std::move(batch));")
    set(acc_hw_batch_anchor "        batch.transform = transform;\n        (void)append_or_merge_batch(s, std::move(batch));")
    set(bind_tex_anchor "                if (Dx12Texture *texture = find_cached_texture(s, texture_key(batch.draw));\n                    texture != nullptr && texture->image) {\n                    srv_index = texture->srv_index;\n                    sampler_index = texture->sampler_index;\n                }")
    foreach(needle IN ITEMS "${batch_struct_anchor}" "${retire_srv_anchor}" "${acc_col_batch_anchor}" "${acc_hw_batch_anchor}" "${bind_tex_anchor}")
        string(FIND "${dx12_src}" "${needle}" pos)
        if(pos EQUAL -1)
            message(FATAL_ERROR "Cannot find SRV-capture anchor in ge_gpu_backend_dx12.cpp: ${needle}")
        endif()
    endforeach()
    string(REPLACE "${batch_struct_anchor}"
        "    GeGpuHardwareTransform transform{};\n    std::uint32_t bound_srv_index{};\n    std::uint32_t bound_sampler_index{};\n};"
        dx12_src "${dx12_src}")
    string(REPLACE "${retire_srv_anchor}"
        "    retire_after = std::max(retire_after, s.next_fence);\n    if (!s.fence || retire_after == 0u || s.fence->GetCompletedValue() >= retire_after)"
        dx12_src "${dx12_src}")
    string(REPLACE "${acc_col_batch_anchor}"
        "        batch.feedback_address = feedback_address;\n        if (draw.texture_enabled && !framebuffer_feedback) {\n            if (Dx12Texture *tex = find_cached_texture(s, texture_key(draw)); tex != nullptr && tex->image) {\n                batch.bound_srv_index = tex->srv_index;\n                batch.bound_sampler_index = tex->sampler_index;\n            }\n        }\n        (void)append_or_merge_batch(s, std::move(batch));"
        dx12_src "${dx12_src}")
    string(REPLACE "${acc_hw_batch_anchor}"
        "        batch.transform = transform;\n        if (draw.texture_enabled && !framebuffer_feedback) {\n            if (Dx12Texture *tex = find_cached_texture(s, texture_key(draw)); tex != nullptr && tex->image) {\n                batch.bound_srv_index = tex->srv_index;\n                batch.bound_sampler_index = tex->sampler_index;\n            }\n        }\n        (void)append_or_merge_batch(s, std::move(batch));"
        dx12_src "${dx12_src}")
    string(REPLACE "${bind_tex_anchor}"
        "                if (batch.bound_srv_index != 0u) {\n                    srv_index = batch.bound_srv_index;\n                    sampler_index = batch.bound_sampler_index;\n                } else if (Dx12Texture *texture = find_cached_texture(s, texture_key(batch.draw));\n                    texture != nullptr && texture->image) {\n                    srv_index = texture->srv_index;\n                    sampler_index = texture->sampler_index;\n                }"
        dx12_src "${dx12_src}")

    # Do not quantize alpha to 1-bit before D3D12 hardware blending on GU_PSM_5551 targets;
    # apply PSP double-alpha (2*SrcAlpha) after AlphaTest when blend factors 6/7 are active.
    set(quant_anchor "    } else if ((format & 3u) == 1u) { // GU_PSM_5551\n        color.rgb = float3(Quantize(color.r,31.0), Quantize(color.g,31.0), Quantize(color.b,31.0));\n        color.a = color.a >= 0.5 ? 1.0 : 0.0;\n    }")
    string(FIND "${dx12_src}" "${quant_anchor}" pos)
    if(pos EQUAL -1)
        message(FATAL_ERROR "Cannot find GU_PSM_5551 QuantizeFramebuffer in ge_gpu_backend_dx12.cpp")
    endif()
    string(REPLACE "${quant_anchor}"
        "    } else if ((format & 3u) == 1u) { // GU_PSM_5551\n        color.rgb = float3(Quantize(color.r,31.0), Quantize(color.g,31.0), Quantize(color.b,31.0));\n    }"
        dx12_src "${dx12_src}")

    set(ps_ret_anchor "    return QuantizeFramebuffer(color, FramebufferFormat);")
    string(FIND "${dx12_src}" "${ps_ret_anchor}" pos)
    if(pos EQUAL -1)
        message(FATAL_ERROR "Cannot find PSMain return in ge_gpu_backend_dx12.cpp")
    endif()
    string(REPLACE "${ps_ret_anchor}"
        "    if ((FramebufferFormat & 0x10u) != 0u) color.a = saturate(color.a * 2.0);\n    return QuantizeFramebuffer(color, FramebufferFormat);"
        dx12_src "${dx12_src}")

    set(pso_stencil_anchor "    pso.DepthStencilState.DepthFunc = draw.depth_test_enabled\n        ? depth_compare(draw.depth_function) : D3D12_COMPARISON_FUNC_ALWAYS;\n    pso.DepthStencilState.StencilEnable = FALSE;")
    string(FIND "${dx12_src}" "${pso_stencil_anchor}" pos)
    if(pos EQUAL -1)
        message(FATAL_ERROR "Cannot find StencilEnable in ge_gpu_backend_dx12.cpp")
    endif()
    string(REPLACE "${pso_stencil_anchor}"
        "    pso.DepthStencilState.DepthFunc = draw.depth_test_enabled\n        ? depth_compare(draw.depth_function) : D3D12_COMPARISON_FUNC_ALWAYS;\n    const auto psp_stencil_op = [](std::uint32_t op) noexcept -> D3D12_STENCIL_OP {\n        switch (op & 7u) {\n        case 0u: return D3D12_STENCIL_OP_KEEP;\n        case 1u: return D3D12_STENCIL_OP_ZERO;\n        case 2u: return D3D12_STENCIL_OP_REPLACE;\n        case 3u: return D3D12_STENCIL_OP_INVERT;\n        case 4u: return D3D12_STENCIL_OP_INCR_SAT;\n        case 5u: return D3D12_STENCIL_OP_DECR_SAT;\n        default: return D3D12_STENCIL_OP_KEEP;\n        }\n    };\n    if (draw.stencil_test_enabled && depth_format_has_stencil(s.depth_format)) {\n        pso.DepthStencilState.StencilEnable = TRUE;\n        pso.DepthStencilState.StencilReadMask = static_cast<UINT8>(draw.stencil_mask & 0xFFu);\n        pso.DepthStencilState.StencilWriteMask = static_cast<UINT8>((~(draw.color_write_mask >> 24u)) & 0xFFu);\n        D3D12_DEPTH_STENCILOP_DESC st_op{};\n        st_op.StencilFailOp = psp_stencil_op(draw.stencil_sfail);\n        st_op.StencilDepthFailOp = psp_stencil_op(draw.stencil_zfail);\n        st_op.StencilPassOp = psp_stencil_op(draw.stencil_zpass);\n        st_op.StencilFunc = depth_compare(draw.stencil_function);\n        pso.DepthStencilState.FrontFace = st_op;\n        pso.DepthStencilState.BackFace = st_op;\n    } else {\n        pso.DepthStencilState.StencilEnable = FALSE;\n    }"
        dx12_src "${dx12_src}")

    set(dsv_clear_anchor "                s.list->ClearDepthStencilView(dsv, D3D12_CLEAR_FLAG_DEPTH, 0.0f, 0u, 0u, nullptr);")
    string(FIND "${dx12_src}" "${dsv_clear_anchor}" pos)
    if(pos EQUAL -1)
        message(FATAL_ERROR "Cannot find ClearDepthStencilView in ge_gpu_backend_dx12.cpp")
    endif()
    string(REPLACE "${dsv_clear_anchor}"
        "                const D3D12_CLEAR_FLAGS dsv_flags = depth_format_has_stencil(s.depth_format)\n                    ? (D3D12_CLEAR_FLAG_DEPTH | D3D12_CLEAR_FLAG_STENCIL) : D3D12_CLEAR_FLAG_DEPTH;\n                s.list->ClearDepthStencilView(dsv, dsv_flags, 0.0f, 0u, 0u, nullptr);"
        dx12_src "${dx12_src}")

    set(blend_var_anchor "        const std::size_t batch_variant = blend_variant(batch.draw);")
    string(FIND "${dx12_src}" "${blend_var_anchor}" pos)
    if(pos EQUAL -1)
        message(FATAL_ERROR "Cannot find batch_variant draw submit anchor in ge_gpu_backend_dx12.cpp")
    endif()
    string(REPLACE "${blend_var_anchor}"
        "        if (batch.draw.stencil_test_enabled && depth_format_has_stencil(s.depth_format)) {\n            s.list->OMSetStencilRef(batch.draw.stencil_reference & 0xFFu);\n        }\n${blend_var_anchor}"
        dx12_src "${dx12_src}")

    # PSP GE hardware MINZ/MAXZ depth-range clipping (0xD6/0xD7 via SV_ClipDistance0)
    # and 4096x4096 guard-band range culling in DX12 VSMain, VSMainPacked0115,
    # make_transform_constants, and model_to_d3d. Driver '76 uses MAXZ=300 on its
    # distant low-LOD city pass (with Z-write off) to clip close low-LOD blocks;
    # ignoring MAXZ lets close low-LOD building textures paint straight over the sky.
    set(vs_out_anchor "struct VSOut {\n    float4 position : SV_POSITION;\n    float4 color : COLOR0;\n    float2 uv : TEXCOORD0;\n    float q : TEXCOORD1;\n    float fogFactor : FOG0;\n};")
    set(vs_else_anchor "        o.fogFactor = input.fogFactor;\n    }\n    o.color = input.color;\n    if (TransformControl.z != 0u) {")
    set(vs_0115_aff_anchor "    if (TransformControl.z != 0u) {\n        // Match the CPU path's per-channel RGBA8 clamp/truncation boundary.")
    set(vs_main_anchor "        float clipW = dot(TransformRow3, p);\n        if (abs(clipW) < 1.0e-12) clipW = 1.0;\n        float clipZ = dot(TransformRow2, p);\n        if (TransformControl.y == 0u) clipZ = clamp(clipZ, 0.0, clipW);\n        o.position = float4(dot(TransformRow0, p), dot(TransformRow1, p), clipZ, clipW);")
    foreach(needle IN ITEMS "${vs_out_anchor}" "${vs_else_anchor}" "${vs_0115_aff_anchor}" "${vs_main_anchor}")
        string(FIND "${dx12_src}" "${needle}" pos)
        if(pos EQUAL -1)
            message(FATAL_ERROR "Cannot find VSMain MINZ/MAXZ anchor in ge_gpu_backend_dx12.cpp: ${needle}")
        endif()
    endforeach()
    string(REPLACE "${vs_out_anchor}"
        "struct VSOut {\n    float4 position : SV_POSITION;\n    float4 color : COLOR0;\n    float2 uv : TEXCOORD0;\n    float q : TEXCOORD1;\n    float fogFactor : FOG0;\n    float2 clipDist : SV_ClipDistance0;\n};"
        dx12_src "${dx12_src}")
    string(REPLACE "    VSOut o;"
        "    VSOut o = (VSOut)0;\n    o.clipDist = float2(1.0, 1.0);"
        dx12_src "${dx12_src}")
    string(REPLACE "${vs_else_anchor}"
        "        o.fogFactor = input.fogFactor;\n    }\n    o.color = input.color;\n    if ((TransformControl.z & 1u) != 0u) {"
        dx12_src "${dx12_src}")
    string(REPLACE "${vs_0115_aff_anchor}"
        "    if ((TransformControl.z & 1u) != 0u) {\n        // Match the CPU path's per-channel RGBA8 clamp/truncation boundary."
        dx12_src "${dx12_src}")
    string(REPLACE "${vs_main_anchor}"
        "        float clipW = dot(TransformRow3, p);\n        if (abs(clipW) < 1.0e-12) clipW = 1.0;\n        float rawClipZ = dot(TransformRow2, p);\n        bool depthClip = (TransformControl.y & 1u) != 0u;\n        uint minZInt = (TransformControl.y >> 16u) & 0xFFFFu;\n        uint maxZInt = (TransformControl.z >> 16u) & 0xFFFFu;\n        bool customZRange = (minZInt > 0u) || (maxZInt < 65535u);\n        float minZ = float(minZInt) * (1.0 / 65535.0);\n        float maxZ = float(maxZInt) * (1.0 / 65535.0);\n        o.clipDist = customZRange ? float2(rawClipZ - minZ * clipW, maxZ * clipW - rawClipZ) : float2(1.0, 1.0);\n        float clipZ = rawClipZ;\n        if (!depthClip) clipZ = clamp(clipZ, 0.0, clipW);\n        float clipX = dot(TransformRow0, p);\n        float clipY = dot(TransformRow1, p);\n        float loZ = customZRange ? (minZ * clipW) : 0.0;\n        float hiZ = customZRange ? (maxZ * clipW) : clipW;\n        bool zInside = (!depthClip && !customZRange) || (rawClipZ >= loZ && rawClipZ <= hiZ);\n        if (clipW > 0.0 && zInside) {\n            float invW = 1.0 / clipW;\n            float offX = float(TransformControl.w & 0xFFFFu) * (1.0 / 16.0);\n            float offY = float((TransformControl.w >> 16u) & 0xFFFFu) * (1.0 / 16.0);\n            float rawX = (clipX * invW + 1.0) * FogParameters.z + offX;\n            float rawY = (1.0 - clipY * invW) * FogParameters.w + offY;\n            if (rawX < 0.0 || rawX >= 4096.0 || rawY < 0.0 || rawY >= 4096.0) {\n                float qnan = asfloat(0x7FC00000u);\n                o.position = float4(qnan, qnan, qnan, qnan);\n                o.color = float4(0.0, 0.0, 0.0, 0.0);\n                o.uv = float2(0.0, 0.0);\n                o.q = 1.0;\n                o.fogFactor = 0.0;\n                o.clipDist = float2(-1.0, -1.0);\n                return o;\n            }\n        }\n        o.position = float4(clipX, clipY, clipZ, clipW);"
        dx12_src "${dx12_src}")

    set(vs_0115_anchor "    float clipW = dot(TransformRow3, p);\n    if (abs(clipW) < 1.0e-12) clipW = 1.0;\n    float clipZ = dot(TransformRow2, p);\n    if (TransformControl.y == 0u) clipZ = clamp(clipZ, 0.0, clipW);\n    o.position = float4(dot(TransformRow0, p), dot(TransformRow1, p), clipZ, clipW);")
    string(FIND "${dx12_src}" "${vs_0115_anchor}" pos)
    if(pos EQUAL -1)
        message(FATAL_ERROR "Cannot find VSMainPacked0115 transform block in ge_gpu_backend_dx12.cpp")
    endif()
    string(REPLACE "${vs_0115_anchor}"
        "    float clipW = dot(TransformRow3, p);\n    if (abs(clipW) < 1.0e-12) clipW = 1.0;\n    float rawClipZ = dot(TransformRow2, p);\n    bool depthClip = (TransformControl.y & 1u) != 0u;\n    uint minZInt = (TransformControl.y >> 16u) & 0xFFFFu;\n    uint maxZInt = (TransformControl.z >> 16u) & 0xFFFFu;\n    bool customZRange = (minZInt > 0u) || (maxZInt < 65535u);\n    float minZ = float(minZInt) * (1.0 / 65535.0);\n    float maxZ = float(maxZInt) * (1.0 / 65535.0);\n    o.clipDist = customZRange ? float2(rawClipZ - minZ * clipW, maxZ * clipW - rawClipZ) : float2(1.0, 1.0);\n    float clipZ = rawClipZ;\n    if (!depthClip) clipZ = clamp(clipZ, 0.0, clipW);\n    float clipX = dot(TransformRow0, p);\n    float clipY = dot(TransformRow1, p);\n    float loZ = customZRange ? (minZ * clipW) : 0.0;\n    float hiZ = customZRange ? (maxZ * clipW) : clipW;\n    bool zInside = (!depthClip && !customZRange) || (rawClipZ >= loZ && rawClipZ <= hiZ);\n    if (clipW > 0.0 && zInside) {\n        float invW = 1.0 / clipW;\n        float offX = float(TransformControl.w & 0xFFFFu) * (1.0 / 16.0);\n        float offY = float((TransformControl.w >> 16u) & 0xFFFFu) * (1.0 / 16.0);\n        float rawX = (clipX * invW + 1.0) * FogParameters.z + offX;\n        float rawY = (1.0 - clipY * invW) * FogParameters.w + offY;\n        if (rawX < 0.0 || rawX >= 4096.0 || rawY < 0.0 || rawY >= 4096.0) {\n            float qnan = asfloat(0x7FC00000u);\n            o.position = float4(qnan, qnan, qnan, qnan);\n            o.color = float4(0.0, 0.0, 0.0, 0.0);\n            o.uv = float2(0.0, 0.0);\n            o.q = 1.0;\n            o.fogFactor = 0.0;\n            o.clipDist = float2(-1.0, -1.0);\n            return o;\n        }\n    }\n    o.position = float4(clipX, clipY, clipZ, clipW);"
        dx12_src "${dx12_src}")

    set(tf_const_anchor "    constants.fog = {hw.fog_end, hw.fog_slope, 0.0f, 0.0f};\n    constants.control = {1u, hw.depth_clip_enabled ? 1u : 0u,\n                         hw.vertex_color_affine ? 1u : 0u, 0u};")
    string(FIND "${dx12_src}" "${tf_const_anchor}" pos)
    if(pos EQUAL -1)
        message(FATAL_ERROR "Cannot find make_transform_constants fog/control anchor in ge_gpu_backend_dx12.cpp")
    endif()
    string(REPLACE "${tf_const_anchor}"
        "    constants.fog = {hw.fog_end, hw.fog_slope,\n                     static_cast<float>(logical_width) * 0.5f,\n                     static_cast<float>(logical_height) * 0.5f};\n    const std::uint32_t off_x_fp = static_cast<std::uint32_t>(\n        std::clamp(hw.viewport_offset_x * 16.0f, 0.0f, 65535.0f));\n    const std::uint32_t off_y_fp = static_cast<std::uint32_t>(\n        std::clamp(hw.viewport_offset_y * 16.0f, 0.0f, 65535.0f));\n    const std::uint32_t min_z_u16 = batch.draw.min_z & 0xFFFFu;\n    const std::uint32_t max_z_u16 = batch.draw.max_z & 0xFFFFu;\n    constants.control = {1u,\n                         (hw.depth_clip_enabled ? 1u : 0u) | (min_z_u16 << 16u),\n                         (hw.vertex_color_affine ? 1u : 0u) | (max_z_u16 << 16u),\n                         (off_x_fp & 0xFFFFu) | ((off_y_fp & 0xFFFFu) << 16u)};"
        dx12_src "${dx12_src}")

    set(m2d_anchor "    source.z = cz * z_a + cw * z_b;\n    source.w = cw;\n    if (!t.depth_clip_enabled)\n        source.z = std::clamp(source.z, 0.0f, cw);")
    string(FIND "${dx12_src}" "${m2d_anchor}" pos)
    if(pos EQUAL -1)
        message(FATAL_ERROR "Cannot find model_to_d3d anchor in ge_gpu_backend_dx12.cpp")
    endif()
    string(REPLACE "${m2d_anchor}"
        "    const float raw_clip_z = cz * z_a + cw * z_b;\n    source.z = raw_clip_z;\n    source.w = cw;\n    if (!t.depth_clip_enabled)\n        source.z = std::clamp(source.z, 0.0f, cw);\n    const bool z_inside = !t.depth_clip_enabled || (raw_clip_z >= 0.0f && raw_clip_z <= cw);\n    if (cw > 0.0f && z_inside) {\n        const float inv_w = 1.0f / cw;\n        const float raw_x = cx * inv_w * t.viewport_scale_x + t.viewport_center_x;\n        const float raw_y = cy * inv_w * t.viewport_scale_y + t.viewport_center_y;\n        if (!std::isfinite(raw_x) || !std::isfinite(raw_y) ||\n            raw_x < 0.0f || raw_x >= 4096.0f || raw_y < 0.0f || raw_y >= 4096.0f) {\n            const float qnan = std::numeric_limits<float>::quiet_NaN();\n            source.x = qnan; source.y = qnan; source.z = qnan; source.w = qnan;\n        }\n    }"
        dx12_src "${dx12_src}")

    # Preserve full visible scissor extent (e.g. 480x272) for offscreen backbuffers
    # like Driver '76's 0x044000 instead of shrinking them to their 512x512 power-of-two
    # feedback texture wrapper (which halved vertical resolution to 272/512 = 53%!).
    set(obs_fb_anchor "        const std::uint32_t logical_width = target == s.display_framebuffer\n            ? kReferenceWidth\n            : std::max<std::uint32_t>(1u, draw.framebuffer_stride != 0u\n                  ? draw.framebuffer_stride\n                  : static_cast<std::uint32_t>(std::max(1, draw.scissor_x1 + 1)));\n        const std::uint32_t logical_height = target == s.display_framebuffer\n            ? kReferenceHeight\n            : static_cast<std::uint32_t>(std::max(1, draw.scissor_y1 + 1));\n        note_framebuffer_logical_extent(s, target, logical_width, logical_height);\n    }\n    // When a later composition pass samples a render target, the texture state\n    // provides the authoritative logical texture extent. This is available\n    // before command recording, so all earlier accumulated vertices can still\n    // be mapped into the correct coordinate space at finish_color_frame().\n    if (draw.texture_enabled) {\n        const std::uint32_t feedback = draw.texture_address & 0x001FFFF0u;\n        if (Dx12FramebufferTarget *feedback_target = find_framebuffer_target(s, feedback)) {\n            if (feedback == s.display_framebuffer) {\n                feedback_target->logical_width = kReferenceWidth;\n                feedback_target->logical_height = kReferenceHeight;\n            } else {\n                // Texture state is authoritative once the render target is used\n                // as a texture. Framebuffer stride is allocation pitch, not\n                // necessarily visible width (the display itself is 480 wide\n                // with a 512-pixel stride).\n                const std::uint32_t texture_width = draw.texture_width != 0u\n                    ? draw.texture_width : draw.texture_buffer_width;\n                if (texture_width != 0u) feedback_target->logical_width = texture_width;\n                if (draw.texture_height != 0u) feedback_target->logical_height = draw.texture_height;\n            }\n        }\n    }")
    string(FIND "${dx12_src}" "${obs_fb_anchor}" pos)
    if(pos EQUAL -1)
        message(FATAL_ERROR "Cannot find observe_draw logical_width anchor in ge_gpu_backend_dx12.cpp")
    endif()
    string(REPLACE "${obs_fb_anchor}"
        "        const std::uint32_t scissor_w = draw.scissor_x1 > 0\n            ? static_cast<std::uint32_t>(draw.scissor_x1 + 1)\n            : (draw.framebuffer_stride != 0u ? draw.framebuffer_stride : kReferenceWidth);\n        const std::uint32_t scissor_h = draw.scissor_y1 > 0\n            ? static_cast<std::uint32_t>(draw.scissor_y1 + 1) : kReferenceHeight;\n        const std::uint32_t logical_width = target == s.display_framebuffer ? kReferenceWidth : scissor_w;\n        const std::uint32_t logical_height = target == s.display_framebuffer ? kReferenceHeight : scissor_h;\n        note_framebuffer_logical_extent(s, target, logical_width, logical_height);\n    }\n    if (draw.texture_enabled) {\n        const std::uint32_t feedback = draw.texture_address & 0x001FFFF0u;\n        if (Dx12FramebufferTarget *feedback_target = find_framebuffer_target(s, feedback)) {\n            if (feedback == s.display_framebuffer) {\n                feedback_target->logical_width = kReferenceWidth;\n                feedback_target->logical_height = kReferenceHeight;\n            } else if (feedback_target->logical_width == 0u || feedback_target->logical_height == 0u) {\n                const std::uint32_t texture_width = draw.texture_width != 0u\n                    ? draw.texture_width : draw.texture_buffer_width;\n                if (feedback_target->logical_width == 0u && texture_width != 0u)\n                    feedback_target->logical_width = texture_width;\n                if (feedback_target->logical_height == 0u && draw.texture_height != 0u)\n                    feedback_target->logical_height = draw.texture_height;\n            }\n        }\n    }"
        dx12_src "${dx12_src}")

    set(acc_uv_anchor "        const std::uint32_t first = static_cast<std::uint32_t>(s.vertices.size());\n        for (const GeGpuVertex &source : triangle_vertices) {\n            Dx12UploadVertex vertex = make_upload_vertex(source);\n            if (sampled_texture && draw.texture_width != 0u && draw.texture_height != 0u) {\n                vertex.u /= static_cast<float>(draw.texture_width);\n                vertex.v /= static_cast<float>(draw.texture_height);\n            }\n            s.vertices.push_back(vertex);\n        }\n        const std::uint32_t feedback_address = draw.texture_address & 0x001FFFF0u;\n        const bool framebuffer_feedback = draw.texture_enabled &&\n            find_framebuffer_target(s, feedback_address) != nullptr;")
    string(FIND "${dx12_src}" "${acc_uv_anchor}" pos)
    if(pos EQUAL -1)
        message(FATAL_ERROR "Cannot find accumulate_color_triangles UV anchor in ge_gpu_backend_dx12.cpp")
    endif()
    string(REPLACE "${acc_uv_anchor}"
        "        const std::uint32_t feedback_address = draw.texture_address & 0x001FFFF0u;\n        const Dx12FramebufferTarget *feedback_target = draw.texture_enabled\n            ? find_framebuffer_target(s, feedback_address) : nullptr;\n        const bool framebuffer_feedback = feedback_target != nullptr;\n        const float uv_div_w = framebuffer_feedback\n            ? static_cast<float>(feedback_target->logical_width != 0u ? feedback_target->logical_width : kReferenceWidth)\n            : static_cast<float>(draw.texture_width);\n        const float uv_div_h = framebuffer_feedback\n            ? static_cast<float>(feedback_target->logical_height != 0u ? feedback_target->logical_height : kReferenceHeight)\n            : static_cast<float>(draw.texture_height);\n        // At internal resolutions > 1x, bilinear filtering on small 2D through-mode\n        // atlas sprites (e.g. 16x16 font glyphs) can sample subpixels past [u0+0.5, u1-0.5]\n        // into adjacent glyphs. Restrict insetting to small alpha-blended/tested sprites\n        // so tiled fullscreen strips (such as 64x272 PMF video slices) stay seamless.\n        bool inset_sprite_uv = false;\n        float u_min = 0.0f, u_max = 0.0f, v_min = 0.0f, v_max = 0.0f;\n        float inset_u = 0.0f, inset_v = 0.0f;\n        if (sampled_texture && draw.through && !framebuffer_feedback &&\n            (draw.blend_enabled || draw.alpha_test_enabled) &&\n            (draw.texture_min_linear || draw.texture_mag_linear) &&\n            triangle_vertices.size() == 6u &&\n            (s.target_width > kReferenceWidth || s.target_height > kReferenceHeight)) {\n            u_min = u_max = triangle_vertices[0].u;\n            v_min = v_max = triangle_vertices[0].v;\n            for (const GeGpuVertex &sv : triangle_vertices) {\n                u_min = std::min(u_min, sv.u); u_max = std::max(u_max, sv.u);\n                v_min = std::min(v_min, sv.v); v_max = std::max(v_max, sv.v);\n            }\n            const float u_span = u_max - u_min;\n            const float v_span = v_max - v_min;\n            if (u_span <= 64.0f && v_span <= 64.0f) {\n                if (s.target_width > kReferenceWidth && u_span >= 2.0f)\n                    inset_u = std::min(0.49f, 0.5f * (1.0f - static_cast<float>(kReferenceWidth) / static_cast<float>(s.target_width)) + 0.02f);\n                if (s.target_height > kReferenceHeight && v_span >= 2.0f)\n                    inset_v = std::min(0.49f, 0.5f * (1.0f - static_cast<float>(kReferenceHeight) / static_cast<float>(s.target_height)) + 0.02f);\n                inset_sprite_uv = (inset_u > 0.0f || inset_v > 0.0f);\n            }\n        }\n        const std::uint32_t first = static_cast<std::uint32_t>(s.vertices.size());\n        for (const GeGpuVertex &source : triangle_vertices) {\n            Dx12UploadVertex vertex = make_upload_vertex(source);\n            if (sampled_texture && uv_div_w > 0.0f && uv_div_h > 0.0f) {\n                if (inset_sprite_uv) {\n                    if (inset_u > 0.0f) {\n                        if (vertex.u == u_min) vertex.u += inset_u;\n                        else if (vertex.u == u_max) vertex.u -= inset_u;\n                    }\n                    if (inset_v > 0.0f) {\n                        if (vertex.v == v_min) vertex.v += inset_v;\n                        else if (vertex.v == v_max) vertex.v -= inset_v;\n                    }\n                }\n                vertex.u /= uv_div_w;\n                vertex.v /= uv_div_h;\n            }\n            s.vertices.push_back(vertex);\n        }"
        dx12_src "${dx12_src}")

    set(hw_acc_anchor [=[        if (indexed || triangle_indices.empty()) {
            for (const GeGpuVertex &source : vertices)
                s.vertices.push_back(make_upload_vertex(source));
        } else {
            // Exact Stage 44.7 fallback: expand the index stream on the CPU.
            for (std::uint32_t index : triangle_indices) {
                if (static_cast<std::size_t>(index) >= vertices.size()) {
                    ++s.report.game_vertex_overflows;
                    s.vertices.resize(first_vertex);
                    return;
                }
                s.vertices.push_back(make_upload_vertex(vertices[index]));
            }
        }

        if (indexed) {
            for (std::uint32_t index : triangle_indices) {
                if (static_cast<std::size_t>(index) >= vertices.size()) {
                    ++s.report.game_vertex_overflows;
                    s.vertices.resize(first_vertex);
                    s.indices.resize(first_index);
                    return;
                }
                s.indices.push_back(index);
            }
        }]=])
    string(FIND "${dx12_src}" "${hw_acc_anchor}" pos)
    if(pos EQUAL -1)
        message(FATAL_ERROR "Cannot find accumulate_hardware_triangles copy loop in ge_gpu_backend_dx12.cpp")
    endif()
    string(REPLACE "${hw_acc_anchor}" [=[        if (indexed || triangle_indices.empty()) {
            const std::size_t n = vertices.size();
            s.vertices.resize(first_vertex + n);
            Dx12UploadVertex *dst = s.vertices.data() + first_vertex;
            const GeGpuVertex *src = vertices.data();
            for (std::size_t i = 0u; i < n; ++i)
                dst[i] = make_upload_vertex(src[i]);
        } else {
            const std::size_t n = triangle_indices.size();
            s.vertices.resize(first_vertex + n);
            Dx12UploadVertex *dst = s.vertices.data() + first_vertex;
            for (std::size_t i = 0u; i < n; ++i) {
                const std::uint32_t index = triangle_indices[i];
                if (static_cast<std::size_t>(index) >= vertices.size()) {
                    ++s.report.game_vertex_overflows;
                    s.vertices.resize(first_vertex);
                    return;
                }
                dst[i] = make_upload_vertex(vertices[index]);
            }
        }

        if (indexed) {
            std::uint32_t max_idx = 0u;
            for (std::uint32_t index : triangle_indices)
                if (index > max_idx) max_idx = index;
            if (static_cast<std::size_t>(max_idx) >= vertices.size()) {
                ++s.report.game_vertex_overflows;
                s.vertices.resize(first_vertex);
                s.indices.resize(first_index);
                return;
            }
            s.indices.resize(first_index + triangle_indices.size());
            std::memcpy(s.indices.data() + first_index, triangle_indices.data(),
                        triangle_indices.size() * sizeof(std::uint32_t));
        }]=] dx12_src "${dx12_src}")

    set(adapted_dx12 "${CMAKE_BINARY_DIR}/driver76_ge_gpu_backend_dx12.cpp")
    file(CONFIGURE OUTPUT "${adapted_dx12}" CONTENT "${dx12_src}" @ONLY)
    list(REMOVE_ITEM sources "${orig_dx12}")
    list(APPEND sources "${adapted_dx12}")

    # 3b. Patch audio_output.cpp so a channel submitting a future-scheduled buffer
    #     (start_us > virtual_time_us) never seals the mixer ring ahead of other
    #     PSP channels still submitting for [virtual_time_us, start_us], and pause/flush
    #     waveOut immediately when the game window loses focus (Alt+Tab).
    set(orig_audio "${host_dir}/audio_output.cpp")
    if(orig_audio IN_LIST sources)
        set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${orig_audio}")
        file(READ "${orig_audio}" audio_src)
        set(mutex_anchor "#include <mutex>")
        set(as_anchor "    std::uint64_t guest_anchor_us{};\n    bool timeline_anchored{};")
        set(safety_anchor "constexpr std::uint64_t kMixSafetyFrames = 1024u;")
        set(adv_locked_anchor "void advance_locked(AudioState &state, std::uint64_t guest_time_us) {\n    if (!state.timeline_anchored || !state.opened) return;")
        set(sub_adv1 "    advance_locked(state, guest_time_us);\n\n    ChannelStream &stream = state.channels[channel];")
        set(sub_adv2 "    stream.last_guest_time_us = guest_time_us;\n    // A submission can make enough older samples complete to fill another\n    // device block, so try once more after mixing it.\n    advance_locked(state, guest_time_us);")
        set(adv_fn "void audio_output_advance(std::uint64_t guest_time_us) {\n    if (!audio_output_enabled()) return;\n    AudioState &state = audio_state();\n    std::lock_guard<std::mutex> guard(state.mutex);\n    if (!state.opened) return;\n    advance_locked(state, guest_time_us);")
        set(shut_anchor "    state.timeline_anchored = false;")
        set(win_end_anchor "void audio_output_shutdown() {")
        set(nonwin_end_anchor "void audio_output_shutdown() {}")
        foreach(needle IN ITEMS "${mutex_anchor}" "${as_anchor}" "${safety_anchor}" "${adv_locked_anchor}"
                "${sub_adv1}" "${sub_adv2}" "${adv_fn}" "${shut_anchor}" "${win_end_anchor}" "${nonwin_end_anchor}")
            string(FIND "${audio_src}" "${needle}" pos)
            if(pos EQUAL -1)
                message(FATAL_ERROR "Cannot find audio_output.cpp anchor: ${needle}")
            endif()
        endforeach()
        string(REPLACE "${mutex_anchor}"
            "#include <atomic>\n#include <mutex>"
            audio_src "${audio_src}")
        string(REPLACE "${safety_anchor}"
            "constexpr std::uint64_t kMixSafetyFrames = 2048u;\nstd::atomic<bool> g_d76_audio_focus_muted{false};"
            audio_src "${audio_src}")
        string(REPLACE "${as_anchor}"
            "${as_anchor}\n    std::uint64_t last_advance_guest_us{};\n    bool has_advance{};\n    bool focus_muted_active{};"
            audio_src "${audio_src}")
        string(REPLACE "${adv_locked_anchor}" [=[void reset_channel_locked(AudioState &state, std::uint32_t channel);

void advance_locked(AudioState &state, std::uint64_t guest_time_us) {
    if (!state.timeline_anchored || !state.opened) return;
    const bool want_muted = g_d76_audio_focus_muted.load(std::memory_order_acquire);
    if (want_muted) {
        if (!state.focus_muted_active) {
            state.focus_muted_active = true;
            if (!state.playback_started) (void)waveOutRestart(state.device);
            (void)waveOutReset(state.device);
            for (Block &block : state.blocks) {
                if ((block.header.dwFlags & WHDR_PREPARED) != 0u)
                    (void)waveOutUnprepareHeader(state.device, &block.header, sizeof(WAVEHDR));
            }
            (void)waveOutPause(state.device);
            std::fill(state.ring.begin(), state.ring.end(), 0);
            state.playback_started = false;
            state.recovering_from_underrun = false;
        }
        const std::uint64_t guest_frame = guest_frame_for(state, guest_time_us);
        const std::uint64_t sealed_frame = guest_frame > kMixSafetyFrames
            ? guest_frame - kMixSafetyFrames : 0u;
        if (sealed_frame > state.output_frame) state.output_frame = sealed_frame;
        return;
    }
    if (state.focus_muted_active) {
        state.focus_muted_active = false;
        std::fill(state.ring.begin(), state.ring.end(), 0);
        state.output_frame = guest_frame_for(state, guest_time_us);
        for (std::uint32_t ch = 0u; ch < kGuestChannels; ++ch)
            reset_channel_locked(state, ch);
        return;
    }]=]
            audio_src "${audio_src}")
        string(REPLACE "${sub_adv1}"
            "    const std::uint64_t advance_us = state.has_advance\n        ? std::min(guest_time_us, state.last_advance_guest_us) : guest_time_us;\n    advance_locked(state, advance_us);\n    if (state.focus_muted_active) return;\n\n    ChannelStream &stream = state.channels[channel];"
            audio_src "${audio_src}")
        string(REPLACE "${sub_adv2}"
            "    stream.last_guest_time_us = guest_time_us;\n    // A submission can make enough older samples complete to fill another\n    // device block, so try once more after mixing it.\n    advance_locked(state, advance_us);"
            audio_src "${audio_src}")
        string(REPLACE "${adv_fn}"
            "void audio_output_advance(std::uint64_t guest_time_us) {\n    if (!audio_output_enabled()) return;\n    AudioState &state = audio_state();\n    std::lock_guard<std::mutex> guard(state.mutex);\n    state.last_advance_guest_us = state.has_advance\n        ? std::max(state.last_advance_guest_us, guest_time_us) : guest_time_us;\n    state.has_advance = true;\n    if (!state.opened) return;\n    advance_locked(state, guest_time_us);"
            audio_src "${audio_src}")
        string(REPLACE "${shut_anchor}"
            "${shut_anchor}\n    state.last_advance_guest_us = 0u;\n    state.has_advance = false;\n    state.focus_muted_active = false;"
            audio_src "${audio_src}")
        string(REPLACE "${win_end_anchor}"
            "void d76_audio_set_focus_muted(bool muted) noexcept {\n    g_d76_audio_focus_muted.store(muted, std::memory_order_release);\n}\n\n${win_end_anchor}"
            audio_src "${audio_src}")
        string(REPLACE "${nonwin_end_anchor}"
            "void d76_audio_set_focus_muted(bool) noexcept {}\n${nonwin_end_anchor}"
            audio_src "${audio_src}")
        set(adapted_audio "${CMAKE_BINARY_DIR}/driver76_audio_output.cpp")
        file(CONFIGURE OUTPUT "${adapted_audio}" CONTENT "${audio_src}" @ONLY)
        list(REMOVE_ITEM sources "${orig_audio}")
        list(APPEND sources "${adapted_audio}")
    endif()

    # 4. Recompile other host TUs that hold GeGpuDrawDescriptor by value against
    #    the adapted header in CMAKE_BINARY_DIR so struct layouts match 100%.
    #    For vcs_fps_overlay.cpp, also track framebuffer 0x0 (Driver '76 double-buffers
    #    0x0 and 0x44000) and render Driver '76's contextual PC controls overlay.
    set(d76_ov_src_dir "${CMAKE_CURRENT_FUNCTION_LIST_DIR}/../src")
    foreach(tu IN ITEMS vcs_fps_overlay.cpp vcs_project2dfx.cpp)
        set(orig_tu "${host_dir}/${tu}")
        if(orig_tu IN_LIST sources)
            set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${orig_tu}")
            file(READ "${orig_tu}" tu_src)
            if(tu STREQUAL "vcs_fps_overlay.cpp")
                set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS
                    "${d76_ov_src_dir}/controls_overlay.inl" "${d76_ov_src_dir}/keybindings.hpp")
                file(READ "${d76_ov_src_dir}/controls_overlay.inl" d76_ov_inl)
                string(REPLACE "#include \"vcs_config.hpp\""
                    "#include \"vcs_config.hpp\"\n#include \"${d76_ov_src_dir}/keybindings.hpp\"\n${d76_ov_inl}"
                    tu_src "${tu_src}")
                string(REPLACE "std::uint32_t g_last_observed_target{};"
                    "std::uint32_t g_last_observed_target{0xFFFFFFFFu};"
                    tu_src "${tu_src}")
                string(REPLACE "g_last_observed_target = 0u;"
                    "g_last_observed_target = 0xFFFFFFFFu;"
                    tu_src "${tu_src}")
                string(REPLACE "    if (!enabled() || draw.clear_mode || vertex_weight == 0u) return;\n    const std::uint32_t target = draw.framebuffer_address & 0x001FFFF0u;\n    if (target == 0u) return;"
                    "    if ((!enabled() && !d76_controls_overlay_visible()) || draw.clear_mode || vertex_weight == 0u) return;\n    const std::uint32_t target = draw.framebuffer_address & 0x001FFFF0u;"
                    tu_src "${tu_src}")
                string(REPLACE "    if (!enabled() || !ge_gpu_backend_graphics_ready()) {\n        clear_targets();\n        return;\n    }\n\n    const std::uint32_t target = selected_framebuffer & 0x001FFFF0u;\n    TargetCandidate *found = target != 0u ? find_target(target) : nullptr;"
                    "    const bool show_fps_now = enabled();\n    const bool show_ctrl_now = d76_controls_overlay_visible();\n    if ((!show_fps_now && !show_ctrl_now) || !ge_gpu_backend_graphics_ready()) {\n        clear_targets();\n        return;\n    }\n\n    const std::uint32_t target = selected_framebuffer & 0x001FFFF0u;\n    TargetCandidate *found = find_target(target);"
                    tu_src "${tu_src}")
                string(REPLACE "    GeGpuDrawDescriptor draw = found->draw;\n    clear_targets();"
                    "    GeGpuDrawDescriptor draw = found->draw;\n    clear_targets();\n    if (show_ctrl_now) d76_render_controls_overlay(draw);\n    if (!show_fps_now) return;"
                    tu_src "${tu_src}")
                string(REPLACE "    emit_text(vertices, label, 9.0f, 9.0f, 1.5f, 0xFF000000u);\n    emit_text(vertices, label, 8.0f, 8.0f, 1.5f, 0xFFE8F8FFu);"
                    "    emit_text(vertices, label, 5.6f, 5.6f, 0.85f, 0xFF000000u);\n    emit_text(vertices, label, 5.0f, 5.0f, 0.85f, 0xFFE8F8FFu);"
                    tu_src "${tu_src}")
                string(REPLACE "    draw.depth_write_enabled = false;"
                    "    draw.depth_write_enabled = false;\n    draw.stencil_test_enabled = false;"
                    tu_src "${tu_src}")
            endif()
            set(adapted_tu "${CMAKE_BINARY_DIR}/driver76_${tu}")
            file(CONFIGURE OUTPUT "${adapted_tu}" CONTENT "${tu_src}" @ONLY)
            if(tu STREQUAL "vcs_fps_overlay.cpp")
                set_source_files_properties("${adapted_tu}" PROPERTIES OBJECT_DEPENDS
                    "${d76_ov_src_dir}/controls_overlay.inl;${d76_ov_src_dir}/keybindings.hpp")
            endif()
            list(REMOVE_ITEM sources "${orig_tu}")
            list(APPEND sources "${adapted_tu}")
        endif()
    endforeach()

    # Ensure adapted files in CMAKE_BINARY_DIR still find original host/ headers.
    target_include_directories(PSPNative PRIVATE "${CMAKE_BINARY_DIR}" "${host_dir}")
    set(${sources_var} "${sources}" PARENT_SCOPE)
endfunction()
