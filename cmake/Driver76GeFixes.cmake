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
    set(hdr_p0115_anchor "bool ge_gpu_backend_accumulate_hardware_packed_0115(")
    string(FIND "${hdr_src}" "${hdr_p0115_anchor}" pos)
    if(pos EQUAL -1)
        message(FATAL_ERROR "Cannot find packed_0115 decl in ge_gpu_backend.hpp")
    endif()
    string(REPLACE "${hdr_p0115_anchor}"
        "bool ge_gpu_backend_accumulate_hardware_packed_d76(\n    const GeGpuDrawDescriptor &draw,\n    const GeGpuHardwareTransform &transform,\n    std::uint32_t packed_mode,\n    std::span<const std::byte> packed_vertices,\n    std::uint32_t vertex_count,\n    std::span<const std::uint32_t> triangle_indices) noexcept;\n${hdr_p0115_anchor}"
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

    # Enable native DX12 indexed drawing by default (cuts geometry upload traffic
    # ~25% by uploading unique strip/mesh vertices + compact uint32 indices instead
    # of expanding duplicate vertices on CPU). Overridable via PSPRECOMP_DX12_NATIVE_INDEXED_DRAW=0.
    set(nat_idx_anchor "        const char *text = std::getenv(\"PSPRECOMP_DX12_NATIVE_INDEXED_DRAW\");\n        if (text == nullptr || *text == '\\0') return false;")
    string(FIND "${dx12_src}" "${nat_idx_anchor}" pos)
    if(pos EQUAL -1)
        message(FATAL_ERROR "Cannot find native_indexed_draw_enabled anchor in ge_gpu_backend_dx12.cpp")
    endif()
    string(REPLACE "${nat_idx_anchor}"
        "        const char *text = std::getenv(\"PSPRECOMP_DX12_NATIVE_INDEXED_DRAW\");\n        if (text == nullptr || *text == '\\0') return true;"
        dx12_src "${dx12_src}")

    # Phase 1 DX12 optimizations:
    # 1. Triple buffering (kFrameCount = 3) to avoid GPU fence stalls at 250-500+ FPS.
    set(kfc_anchor "constexpr UINT kFrameCount = 2u;")
    string(FIND "${dx12_src}" "${kfc_anchor}" pos)
    if(pos EQUAL -1)
        message(FATAL_ERROR "Cannot find kFrameCount in ge_gpu_backend_dx12.cpp")
    endif()
    string(REPLACE "${kfc_anchor}" "constexpr UINT kFrameCount = 3u;" dx12_src "${dx12_src}")

    # 2. Early-out select_cloud_camera when no cloud cameras were observed (avoids
    #    per-frame std::vector heap allocation and full s.batches scan).
    set(scc_anchor "const CloudCameraCandidate *select_cloud_camera(const Dx12GeState &s) noexcept {\n    if (s.display_framebuffer == 0u) return nullptr;")
    string(FIND "${dx12_src}" "${scc_anchor}" pos)
    if(pos EQUAL -1)
        message(FATAL_ERROR "Cannot find select_cloud_camera anchor in ge_gpu_backend_dx12.cpp")
    endif()
    string(REPLACE "${scc_anchor}"
        "const CloudCameraCandidate *select_cloud_camera(const Dx12GeState &s) noexcept {\n    if (s.cloud_cameras.empty() || s.display_framebuffer == 0u) return nullptr;"
        dx12_src "${dx12_src}")

    # 3. 64-bit word fnv1a64 hash (8x-10x faster on decoded RGBA8 texture uploads).
    set(fnv_anchor "std::uint64_t fnv1a64(std::span<const std::byte> bytes) noexcept {\n    std::uint64_t hash = 1469598103934665603ull;\n    for (const std::byte b : bytes) {\n        hash ^= static_cast<std::uint8_t>(b);\n        hash *= 1099511628211ull;\n    }\n    return hash;\n}")
    string(FIND "${dx12_src}" "${fnv_anchor}" pos)
    if(pos EQUAL -1)
        message(FATAL_ERROR "Cannot find fnv1a64 anchor in ge_gpu_backend_dx12.cpp")
    endif()
    string(REPLACE "${fnv_anchor}" [=[std::uint64_t fnv1a64(std::span<const std::byte> bytes) noexcept {
    std::uint64_t hash = 1469598103934665603ull;
    const std::byte *p = bytes.data();
    std::size_t n = bytes.size();
    while (n >= 8u) {
        std::uint64_t word{};
        std::memcpy(&word, p, 8u);
        hash ^= word;
        hash *= 1099511628211ull;
        p += 8;
        n -= 8u;
    }
    while (n-- > 0u) {
        hash ^= static_cast<std::uint8_t>(*p++);
        hash *= 1099511628211ull;
    }
    return hash;
}]=] dx12_src "${dx12_src}")

    # 4. Release CPU texture.rgba8 immediately after GPU upload & skip dead
    #    s.last_texture_rgba.assign() copy unless readback is active.
    set(tex_struct_anchor "    std::vector<std::byte> rgba8;\n};")
    set(tex_evict1_anchor "        s.texture_cache_bytes -= std::min<std::uint64_t>(s.texture_cache_bytes, found->second.rgba8.size());")
    set(tex_evict2_anchor "        s.texture_cache_bytes -= std::min<std::uint64_t>(\n            s.texture_cache_bytes, victim->second.rgba8.size());")
    set(tex_keep_anchor "    texture.rgba8 = std::move(packed);")
    set(tex_last_anchor "    s.last_texture_rgba.assign(texture.rgba8.begin(), texture.rgba8.begin() + static_cast<std::size_t>(base_width) * base_height * 4u);")
    set(tex_done_anchor "        texture.pending_upload.Reset();\n    }\n    s.pending_texture_keys.clear();")
    foreach(needle IN ITEMS "${tex_struct_anchor}" "${tex_evict1_anchor}" "${tex_evict2_anchor}" "${tex_keep_anchor}" "${tex_last_anchor}" "${tex_done_anchor}")
        string(FIND "${dx12_src}" "${needle}" pos)
        if(pos EQUAL -1)
            message(FATAL_ERROR "Cannot find texture memory anchor in ge_gpu_backend_dx12.cpp: ${needle}")
        endif()
    endforeach()
    string(REPLACE "${tex_struct_anchor}"
        "    std::size_t resident_bytes{};\n    bool is_d76_prompt_atlas{};\n    std::vector<std::byte> rgba8;\n};"
        dx12_src "${dx12_src}")
    string(REPLACE "${tex_evict1_anchor}"
        "        s.texture_cache_bytes -= std::min<std::uint64_t>(s.texture_cache_bytes, found->second.resident_bytes);"
        dx12_src "${dx12_src}")
    string(REPLACE "${tex_evict2_anchor}"
        "        s.texture_cache_bytes -= std::min<std::uint64_t>(\n            s.texture_cache_bytes, victim->second.resident_bytes);"
        dx12_src "${dx12_src}")
    string(REPLACE "${tex_keep_anchor}"
        "    texture.resident_bytes = packed.size();\n    texture.rgba8 = std::move(packed);"
        dx12_src "${dx12_src}")
    string(REPLACE "${tex_last_anchor}"
        "    if (s.readback_enabled) s.last_texture_rgba.assign(texture.rgba8.begin(), texture.rgba8.begin() + static_cast<std::size_t>(base_width) * base_height * 4u);"
        dx12_src "${dx12_src}")
    string(REPLACE "${tex_done_anchor}"
        "        texture.pending_upload.Reset();\n        std::vector<std::byte>().swap(texture.rgba8);\n    }\n    s.pending_texture_keys.clear();"
        dx12_src "${dx12_src}")

    # 5. Fast 2-slot inline cache for find_framebuffer_target() (Driver '76 uses
    #    only 2 targets 0x0 and 0x44000; avoids ~5,000 unordered_map probes/frame).
    set(fb_state_anchor "    std::unordered_map<std::uint32_t, Dx12FramebufferTarget> frame_targets;")
    set(fb_find_anchor "Dx12FramebufferTarget *find_framebuffer_target(Dx12GeState &s, std::uint32_t address) noexcept {\n    const auto found = s.frame_targets.find(address & 0x001FFFF0u);\n    return found == s.frame_targets.end() ? nullptr : &found->second;\n}\n\nconst Dx12FramebufferTarget *find_framebuffer_target(const Dx12GeState &s,\n                                                      std::uint32_t address) noexcept {\n    const auto found = s.frame_targets.find(address & 0x001FFFF0u);\n    return found == s.frame_targets.end() ? nullptr : &found->second;\n}")
    set(fb_ins_anchor "    s.frame_targets.emplace(address, std::move(target));")
    set(fb_clr_anchor "    s.frame_targets.clear();")
    foreach(needle IN ITEMS "${fb_state_anchor}" "${fb_find_anchor}" "${fb_ins_anchor}" "${fb_clr_anchor}")
        string(FIND "${dx12_src}" "${needle}" pos)
        if(pos EQUAL -1)
            message(FATAL_ERROR "Cannot find framebuffer cache anchor in ge_gpu_backend_dx12.cpp: ${needle}")
        endif()
    endforeach()
    string(REPLACE "${fb_state_anchor}"
        "    std::unordered_map<std::uint32_t, Dx12FramebufferTarget> frame_targets;\n    std::array<std::uint32_t, 4> fb_fast_addr{0xFFFFFFFFu, 0xFFFFFFFFu, 0xFFFFFFFFu, 0xFFFFFFFFu};\n    std::array<Dx12FramebufferTarget *, 4> fb_fast_ptr{};\n    std::uint32_t fb_fast_count{};"
        dx12_src "${dx12_src}")
    string(REPLACE "${fb_find_anchor}" [=[Dx12FramebufferTarget *find_framebuffer_target(Dx12GeState &s, std::uint32_t address) noexcept {
    const std::uint32_t addr = address & 0x001FFFF0u;
    const std::uint32_t n = s.fb_fast_count;
    for (std::uint32_t i = 0u; i < n; ++i)
        if (s.fb_fast_addr[i] == addr) return s.fb_fast_ptr[i];
    if (n == s.frame_targets.size()) return nullptr;
    const auto found = s.frame_targets.find(addr);
    return found == s.frame_targets.end() ? nullptr : &found->second;
}

const Dx12FramebufferTarget *find_framebuffer_target(const Dx12GeState &s,
                                                      std::uint32_t address) noexcept {
    const std::uint32_t addr = address & 0x001FFFF0u;
    const std::uint32_t n = s.fb_fast_count;
    for (std::uint32_t i = 0u; i < n; ++i)
        if (s.fb_fast_addr[i] == addr) return s.fb_fast_ptr[i];
    if (n == s.frame_targets.size()) return nullptr;
    const auto found = s.frame_targets.find(addr);
    return found == s.frame_targets.end() ? nullptr : &found->second;
}]=] dx12_src "${dx12_src}")
    string(REPLACE "${fb_ins_anchor}"
        "    auto [fb_it, fb_ins] = s.frame_targets.emplace(address, std::move(target));\n    if (fb_ins && s.fb_fast_count < s.fb_fast_addr.size()) {\n        s.fb_fast_addr[s.fb_fast_count] = address;\n        s.fb_fast_ptr[s.fb_fast_count] = &fb_it->second;\n        ++s.fb_fast_count;\n    }"
        dx12_src "${dx12_src}")
    string(REPLACE "${fb_clr_anchor}"
        "    s.frame_targets.clear();\n    s.fb_fast_count = 0u;\n    s.fb_fast_addr.fill(0xFFFFFFFFu);\n    s.fb_fast_ptr.fill(nullptr);"
        dx12_src "${dx12_src}")

    # 6. Separate opaque pixel shader (PSMainOpaque without discard) so opaque
    #    world geometry keeps hardware Early-Z / Hi-Z enabled.
    set(ps_blob_anchor "    ComPtr<ID3DBlob> pixel_shader;")
    set(ps_end_anchor "    if ((FramebufferFormat & 0x10u) != 0u) color.a = saturate(color.a * 2.0);\n    return QuantizeFramebuffer(color, FramebufferFormat);\n}\n)HLSL\";")
    set(ps_comp_anchor "    hr = D3DCompile(shader, std::strlen(shader), \"PSPNativeDX12GE\", nullptr, nullptr,\n                    \"PSMain\", \"ps_5_1\", flags, 0u, &s.pixel_shader, &errors);")
    set(ps_pso_anchor "    pso.PS = {s.pixel_shader->GetBufferPointer(), s.pixel_shader->GetBufferSize()};")
    set(ps_reset_anchor "    s.pixel_shader.Reset();")
    set(ps_pkey_anchor "    key |= static_cast<std::uint64_t>(color_write_mask(draw) & 0xFu) << 8u;")
    foreach(needle IN ITEMS "${ps_blob_anchor}" "${ps_end_anchor}" "${ps_comp_anchor}" "${ps_pso_anchor}" "${ps_reset_anchor}" "${ps_pkey_anchor}")
        string(FIND "${dx12_src}" "${needle}" pos)
        if(pos EQUAL -1)
            message(FATAL_ERROR "Cannot find opaque PS anchor in ge_gpu_backend_dx12.cpp: ${needle}")
        endif()
    endforeach()
    string(REPLACE "${ps_blob_anchor}"
        "    ComPtr<ID3DBlob> pixel_shader;\n    ComPtr<ID3DBlob> pixel_shader_opaque;"
        dx12_src "${dx12_src}")
    string(REPLACE "${ps_end_anchor}" [=[    if ((FramebufferFormat & 0x10u) != 0u) color.a = saturate(color.a * 2.0);
    return QuantizeFramebuffer(color, FramebufferFormat);
}
float4 PSMainOpaque(VSOut input) : SV_TARGET {
    const uint4 textureControl = uint4(TextureControlPacked & 0xFFu,
        (TextureControlPacked >> 8u) & 0xFFu, (TextureControlPacked >> 16u) & 0xFFu,
        (TextureControlPacked >> 24u) & 0xFFu);
    const uint4 textureEnv = uint4(TextureEnvPacked & 0xFFu,
        (TextureEnvPacked >> 8u) & 0xFFu, (TextureEnvPacked >> 16u) & 0xFFu, 0u);
    const uint4 fogControl = uint4(FogControlPacked & 0xFFu,
        (FogControlPacked >> 8u) & 0xFFu, (FogControlPacked >> 16u) & 0xFFu,
        (FogControlPacked >> 24u) & 0xFFu);
    float4 color = saturate(input.color);
    if (textureControl.w != 0u) {
        float q = abs(input.q) < 1.0e-20 ? 1.0 : input.q;
        float2 uv = input.uv / q;
        float4 texel = SourceTexture.Sample(SourceSampler, uv);
        color = ApplyTextureFunction(color, texel, textureControl, textureEnv);
    }
    if (fogControl.w != 0u) {
        float3 fog = float3(fogControl.xyz) / 255.0;
        color.rgb = lerp(fog, color.rgb, saturate(input.fogFactor));
    }
    if ((FramebufferFormat & 0x10u) != 0u) color.a = saturate(color.a * 2.0);
    return QuantizeFramebuffer(color, FramebufferFormat);
}
)HLSL";]=] dx12_src "${dx12_src}")
    string(REPLACE "${ps_comp_anchor}"
        "${ps_comp_anchor}\n    if (FAILED(hr)) { error = errors ? std::string(static_cast<const char *>(errors->GetBufferPointer()), errors->GetBufferSize()) : hr_text(hr, \"D3DCompile(DX12 GE PS)\"); return false; }\n    errors.Reset();\n    hr = D3DCompile(shader, std::strlen(shader), \"PSPNativeDX12GE\", nullptr, nullptr,\n                    \"PSMainOpaque\", \"ps_5_1\", flags, 0u, &s.pixel_shader_opaque, &errors);"
        dx12_src "${dx12_src}")
    string(REPLACE "${ps_pso_anchor}"
        "    ID3DBlob *ps = (!draw.alpha_test_enabled && s.pixel_shader_opaque) ? s.pixel_shader_opaque.Get() : s.pixel_shader.Get();\n    pso.PS = {ps->GetBufferPointer(), ps->GetBufferSize()};"
        dx12_src "${dx12_src}")
    string(REPLACE "${ps_reset_anchor}"
        "    s.pixel_shader.Reset();\n    s.pixel_shader_opaque.Reset();"
        dx12_src "${dx12_src}")
    string(REPLACE "${ps_pkey_anchor}"
        "${ps_pkey_anchor}\n    if (draw.alpha_test_enabled) key |= (std::uint64_t{1} << 56u);"
        dx12_src "${dx12_src}")

    # Phase 2 DX12 optimizations:
    # Direct GPU packed vertex shaders for Driver '76's dominant city/world formats:
    #   packed_d76_mode == 1 -> vtype 0x000121 (12 B: u8 UV + s8 N + pad + s16 XYZ, 73.6% of verts)
    #   packed_d76_mode == 2 -> vtype 0x0000A1 ( 8 B: u8 UV + s8 N + s8 XYZ, 11.9% of verts)
    # Eliminates 85.5% of CPU vertex decoding, world transform, normal lighting, and
    # GeGpuVertex(64B)->Dx12UploadVertex(36B) conversion.
    set(p2_batch_anchor "    bool packed_0115{};")
    set(p2_state_vec_anchor "    std::vector<std::byte> packed_0115_vertices;")
    set(p2_state_vs_anchor "    ComPtr<ID3DBlob> packed_0115_vertex_shader;")
    set(p2_merge_anchor "    if (a.packed_0115 != b.packed_0115) return false;")
    set(p2_hlsl_anchor "bool AlphaPass(uint fn, uint lhs, uint rhs) {")
    set(p2_comp_anchor "    hr = D3DCompile(shader, std::strlen(shader), \"PSPNativeDX12GE\", nullptr, nullptr,\n                    \"VSMainPacked0115\", \"vs_5_1\", flags, 0u,\n                    &s.packed_0115_vertex_shader, &errors);")
    set(p2_cpipe_sig "ComPtr<ID3D12PipelineState> create_pipeline(Dx12GeState &s,\n                                            const GeGpuDrawDescriptor &draw,\n                                            bool packed_0115, bool cull_enabled,\n                                            bool accept_counter_clockwise,\n                                            std::string &error) noexcept {")
    set(p2_cpipe_vs "    ID3DBlob *vs = packed_0115 ? s.packed_0115_vertex_shader.Get() : s.vertex_shader.Get();\n    pso.VS = {vs->GetBufferPointer(), vs->GetBufferSize()};\n    ID3DBlob *ps = (!draw.alpha_test_enabled && s.pixel_shader_opaque) ? s.pixel_shader_opaque.Get() : s.pixel_shader.Get();\n    pso.PS = {ps->GetBufferPointer(), ps->GetBufferSize()};\n    pso.InputLayout = packed_0115\n        ? D3D12_INPUT_LAYOUT_DESC{packed_layout, static_cast<UINT>(std::size(packed_layout))}\n        : D3D12_INPUT_LAYOUT_DESC{layout, static_cast<UINT>(std::size(layout))};")
    set(p2_pfor_anchor "ID3D12PipelineState *pipeline_for(Dx12GeState &s, const GeGpuDrawDescriptor &draw,\n                                  bool packed_0115, bool cull_enabled,\n                                  bool accept_counter_clockwise, std::string &error) noexcept {\n    const std::uint64_t key = pipeline_key(draw) |\n        (packed_0115 ? (std::uint64_t{1} << 63u) : 0u) |\n        (cull_enabled ? (std::uint64_t{1} << 62u) : 0u) |\n        (accept_counter_clockwise ? (std::uint64_t{1} << 61u) : 0u);\n    const auto found = s.pipelines.find(key);\n    if (found != s.pipelines.end()) return found->second.Get();\n    ComPtr<ID3D12PipelineState> pipeline = create_pipeline(\n        s, draw, packed_0115, cull_enabled, accept_counter_clockwise, error);")
    set(p2_clr_anchor "    s.packed_0115_vertices.clear();")
    set(p2_rst_anchor "    s.packed_0115_vertex_shader.Reset();")
    set(p2_acc_cap_anchor "        s.packed_0115_vertices.size() +")
    set(p2_acc_fn_anchor "bool ge_gpu_backend_accumulate_hardware_packed_0115(")
    set(p2_fin_empty "    if ((s.vertices.empty() && s.packed_0115_vertices.empty()) || s.batches.empty()) {")
    set(p2_fin_off "    const std::size_t packed_offset = (vertex_bytes + 3u) & ~std::size_t{3u};\n    const std::size_t packed_bytes = s.packed_0115_vertices.size();\n    const std::size_t index_offset = (packed_offset + packed_bytes + 3u) & ~std::size_t{3u};")
    set(p2_fin_cpy "    if (packed_bytes != 0u)\n        std::memcpy(frame.mapped_upload + packed_offset, s.packed_0115_vertices.data(), packed_bytes);")
    set(p2_fin_vb "    const D3D12_VERTEX_BUFFER_VIEW packed_vb{\n        frame.upload_buffer->GetGPUVirtualAddress() + packed_offset,\n        static_cast<UINT>(packed_bytes), 10u};")
    set(p2_fin_act "    bool active_packed_0115 = false;\n    bool active_vertex_layout_valid = false;")
    set(p2_fin_bind "        if (!active_vertex_layout_valid || active_packed_0115 != batch.packed_0115) {\n            const D3D12_VERTEX_BUFFER_VIEW &active_vb = batch.packed_0115 ? packed_vb : vb;\n            s.list->IASetVertexBuffers(0u, 1u, &active_vb);\n            active_packed_0115 = batch.packed_0115;\n            active_vertex_layout_valid = true;\n        }\n\n        const bool batch_cull = batch.hardware_transform && batch.transform.cull_enabled;\n        const bool batch_accept_ccw = batch_cull && batch.transform.accept_counter_clockwise;\n        const std::uint64_t batch_pipeline_key = pipeline_key(batch.draw) |\n            (batch.packed_0115 ? (std::uint64_t{1} << 63u) : 0u) |\n            (batch_cull ? (std::uint64_t{1} << 62u) : 0u) |\n            (batch_accept_ccw ? (std::uint64_t{1} << 61u) : 0u);\n        if (active_pipeline == nullptr || batch_pipeline_key != active_pipeline_key) {\n            ID3D12PipelineState *pipeline = pipeline_for(\n                s, batch.draw, batch.packed_0115, batch_cull, batch_accept_ccw, error);")
    set(p2_stub_anchor "bool ge_gpu_backend_accumulate_hardware_packed_0115(const GeGpuDrawDescriptor &, const GeGpuHardwareTransform &, std::span<const std::byte>, std::uint32_t, std::span<const std::uint32_t>) noexcept { return false; }")
    foreach(needle IN ITEMS "${p2_batch_anchor}" "${p2_state_vec_anchor}" "${p2_state_vs_anchor}" "${p2_merge_anchor}"
            "${p2_hlsl_anchor}" "${p2_comp_anchor}" "${p2_cpipe_sig}" "${p2_cpipe_vs}" "${p2_pfor_anchor}"
            "${p2_clr_anchor}" "${p2_rst_anchor}" "${p2_acc_cap_anchor}" "${p2_acc_fn_anchor}"
            "${p2_fin_empty}" "${p2_fin_off}" "${p2_fin_cpy}" "${p2_fin_vb}" "${p2_fin_act}" "${p2_fin_bind}" "${p2_stub_anchor}")
        string(FIND "${dx12_src}" "${needle}" pos)
        if(pos EQUAL -1)
            message(FATAL_ERROR "Cannot find Phase 2 packed VS anchor in ge_gpu_backend_dx12.cpp: ${needle}")
        endif()
    endforeach()
    string(REPLACE "${p2_batch_anchor}"
        "    bool packed_0115{};\n    std::uint8_t packed_d76_mode{};"
        dx12_src "${dx12_src}")
    string(REPLACE "${p2_state_vec_anchor}"
        "    std::vector<std::byte> packed_0115_vertices;\n    std::vector<std::byte> packed_0121_vertices;\n    std::vector<std::byte> packed_00a1_vertices;"
        dx12_src "${dx12_src}")
    string(REPLACE "${p2_state_vs_anchor}"
        "    ComPtr<ID3DBlob> packed_0115_vertex_shader;\n    ComPtr<ID3DBlob> packed_0121_vertex_shader;\n    ComPtr<ID3DBlob> packed_00a1_vertex_shader;"
        dx12_src "${dx12_src}")
    string(REPLACE "${p2_merge_anchor}"
        "    if (a.packed_0115 != b.packed_0115 || a.packed_d76_mode != b.packed_d76_mode) return false;"
        dx12_src "${dx12_src}")
    string(REPLACE "${p2_hlsl_anchor}" [=[)HLSL"
R"HLSL(
VSOut D76FinishPackedVS(float3 model, float2 rawUv, float3 rn) {
    VSOut o = (VSOut)0;
    o.clipDist = float2(1.0, 1.0);
    float4 p = float4(model, 1.0);
    float clipW = dot(TransformRow3, p);
    if (abs(clipW) < 1.0e-12) clipW = 1.0;
    float rawClipZ = dot(TransformRow2, p);
    bool depthClip = (TransformControl.y & 1u) != 0u;
    uint minZInt = (TransformControl.y >> 16u) & 0xFFFFu;
    uint maxZInt = (TransformControl.z >> 16u) & 0xFFFFu;
    bool customZRange = (minZInt > 0u) || (maxZInt < 65535u);
    float minZ = float(minZInt) * (1.0 / 65535.0);
    float maxZ = float(maxZInt) * (1.0 / 65535.0);
    o.clipDist = customZRange ? float2(rawClipZ - minZ * clipW, maxZ * clipW - rawClipZ) : float2(1.0, 1.0);
    float clipZ = rawClipZ;
    if (!depthClip) clipZ = clamp(clipZ, 0.0, clipW);
    float clipX = dot(TransformRow0, p);
    float clipY = dot(TransformRow1, p);
    float loZ = customZRange ? (minZ * clipW) : 0.0;
    float hiZ = customZRange ? (maxZ * clipW) : clipW;
    bool zInside = (!depthClip && !customZRange) || (rawClipZ >= loZ && rawClipZ <= hiZ);
    bool guardDiscard = false;
    if (clipW > 0.0 && zInside) {
        float invW = 1.0 / clipW;
        float offX = float(TransformControl.w & 0xFFFFu) * (1.0 / 16.0);
        float offY = float((TransformControl.w >> 16u) & 0xFFFFu) * (1.0 / 16.0);
        float rawX = (clipX * invW + 1.0) * FogParameters.z + offX;
        float rawY = (1.0 - clipY * invW) * FogParameters.w + offY;
        guardDiscard = (rawX < 0.0 || rawX >= 4096.0 || rawY < 0.0 || rawY >= 4096.0);
    }
    if (guardDiscard) {
        float qnan = asfloat(0x7FC00000u);
        o.position = float4(qnan, qnan, qnan, qnan);
        o.color = float4(0.0, 0.0, 0.0, 0.0);
        o.uv = float2(0.0, 0.0);
        o.q = 1.0;
        o.fogFactor = 0.0;
        o.clipDist = float2(-1.0, -1.0);
    } else {
        o.position = float4(clipX, clipY, clipZ, clipW);
        o.uv = rawUv * UvScaleOffset.xy + UvScaleOffset.zw;
        float viewZ = dot(ModelToViewZ, p);
        o.fogFactor = saturate((viewZ + FogParameters.x) * FogParameters.y);
        if ((TransformControl.z & 1u) != 0u) {
            uint4 la = asuint(VertexColorAdd);
            uint4 lm = asuint(VertexColorMul);
            float3 baseRgb = float3(f16tof32(la.x & 0xFFFFu), f16tof32(la.x >> 16u), f16tof32(la.y & 0xFFFFu));
            float baseA = f16tof32(la.y >> 16u);
            float3 diff0 = float3(f16tof32(la.z & 0xFFFFu), f16tof32(la.z >> 16u), f16tof32(la.w & 0xFFFFu));
            float3 diff1 = float3(f16tof32(la.w >> 16u), f16tof32(lm.y >> 16u), f16tof32(lm.w >> 16u));
            float3 l0 = float3(f16tof32(lm.x & 0xFFFFu), f16tof32(lm.x >> 16u), f16tof32(lm.y & 0xFFFFu));
            float3 l1 = float3(f16tof32(lm.z & 0xFFFFu), f16tof32(lm.z >> 16u), f16tof32(lm.w & 0xFFFFu));
            float l2 = dot(rn, rn);
            float invLen = (l2 > 1.0e-12) ? rsqrt(l2) : 0.0;
            float ndotl0 = (l2 > 1.0e-12) ? max(0.0, dot(l0, rn) * invLen) : max(0.0, l0.z);
            float ndotl1 = (l2 > 1.0e-12) ? max(0.0, dot(l1, rn) * invLen) : max(0.0, l1.z);
            float3 lit = saturate(baseRgb + diff0 * ndotl0 + diff1 * ndotl1);
            o.color = float4(floor(lit * 255.0 + 0.5) * (1.0 / 255.0), baseA);
        } else {
            o.color = VertexColorAdd;
        }
        o.q = 1.0;
    }
    return o;
}
struct VSInPacked0121 { uint3 raw : TEXCOORD3; };
VSOut VSMainPacked0121(VSInPacked0121 input) {
    uint3 r = input.raw;
    float2 rawUv = float2(float(r.x & 0xFFu), float((r.x >> 8u) & 0xFFu)) * (1.0 / 128.0);
    float3 rn = float3(float(asint(r.x << 8u) >> 24), float(asint(r.x) >> 24), float(asint(r.y << 24u) >> 24));
    float3 model = float3(float(asint(r.y) >> 16), float(asint(r.z << 16u) >> 16), float(asint(r.z) >> 16)) * (1.0 / 32768.0);
    return D76FinishPackedVS(model, rawUv, rn);
}
struct VSInPacked00A1 { uint2 raw : TEXCOORD3; };
VSOut VSMainPacked00A1(VSInPacked00A1 input) {
    uint2 r = input.raw;
    float2 rawUv = float2(float(r.x & 0xFFu), float((r.x >> 8u) & 0xFFu)) * (1.0 / 128.0);
    float3 rn = float3(float(asint(r.x << 8u) >> 24), float(asint(r.x) >> 24), float(asint(r.y << 24u) >> 24));
    float3 model = float3(float(asint(r.y << 16u) >> 24), float(asint(r.y << 8u) >> 24), float(asint(r.y) >> 24)) * (1.0 / 128.0);
    return D76FinishPackedVS(model, rawUv, rn);
}

bool AlphaPass(uint fn, uint lhs, uint rhs) {]=] dx12_src "${dx12_src}")
    string(REPLACE "${p2_comp_anchor}"
        "${p2_comp_anchor}\n    if (FAILED(hr)) { error = errors ? std::string(static_cast<const char *>(errors->GetBufferPointer()), errors->GetBufferSize()) : hr_text(hr, \"D3DCompile(DX12 GE packed 0115 VS)\"); return false; }\n    errors.Reset();\n    hr = D3DCompile(shader, std::strlen(shader), \"PSPNativeDX12GE\", nullptr, nullptr,\n                    \"VSMainPacked0121\", \"vs_5_1\", flags, 0u,\n                    &s.packed_0121_vertex_shader, &errors);\n    if (FAILED(hr)) { error = errors ? std::string(static_cast<const char *>(errors->GetBufferPointer()), errors->GetBufferSize()) : hr_text(hr, \"D3DCompile(DX12 GE packed 0121 VS)\"); return false; }\n    errors.Reset();\n    hr = D3DCompile(shader, std::strlen(shader), \"PSPNativeDX12GE\", nullptr, nullptr,\n                    \"VSMainPacked00A1\", \"vs_5_1\", flags, 0u,\n                    &s.packed_00a1_vertex_shader, &errors);"
        dx12_src "${dx12_src}")
    string(REPLACE "${p2_cpipe_sig}"
        "ComPtr<ID3D12PipelineState> create_pipeline(Dx12GeState &s,\n                                            const GeGpuDrawDescriptor &draw,\n                                            bool packed_0115, std::uint8_t packed_d76_mode, bool cull_enabled,\n                                            bool accept_counter_clockwise,\n                                            std::string &error) noexcept {"
        dx12_src "${dx12_src}")
    string(REPLACE "${p2_cpipe_vs}" [=[    static const D3D12_INPUT_ELEMENT_DESC packed_0121_layout[] = {
        {"TEXCOORD", 3u, DXGI_FORMAT_R32G32B32_UINT, 0u, 0u,
         D3D12_INPUT_CLASSIFICATION_PER_VERTEX_DATA, 0u},
    };
    static const D3D12_INPUT_ELEMENT_DESC packed_00a1_layout[] = {
        {"TEXCOORD", 3u, DXGI_FORMAT_R32G32_UINT, 0u, 0u,
         D3D12_INPUT_CLASSIFICATION_PER_VERTEX_DATA, 0u},
    };
    ID3DBlob *vs = packed_0115 ? s.packed_0115_vertex_shader.Get()
        : (packed_d76_mode == 1u ? s.packed_0121_vertex_shader.Get()
        : (packed_d76_mode == 2u ? s.packed_00a1_vertex_shader.Get() : s.vertex_shader.Get()));
    ID3DBlob *ps = (!draw.alpha_test_enabled && s.pixel_shader_opaque)
        ? s.pixel_shader_opaque.Get() : s.pixel_shader.Get();
    pso.VS = {vs->GetBufferPointer(), vs->GetBufferSize()};
    pso.PS = {ps->GetBufferPointer(), ps->GetBufferSize()};
    pso.InputLayout = packed_0115
        ? D3D12_INPUT_LAYOUT_DESC{packed_layout, static_cast<UINT>(std::size(packed_layout))}
        : (packed_d76_mode == 1u
            ? D3D12_INPUT_LAYOUT_DESC{packed_0121_layout, 1u}
            : (packed_d76_mode == 2u
                ? D3D12_INPUT_LAYOUT_DESC{packed_00a1_layout, 1u}
                : D3D12_INPUT_LAYOUT_DESC{layout, static_cast<UINT>(std::size(layout))}));]=]
        dx12_src "${dx12_src}")
    string(REPLACE "${p2_pfor_anchor}"
        "ID3D12PipelineState *pipeline_for(Dx12GeState &s, const GeGpuDrawDescriptor &draw,\n                                  bool packed_0115, std::uint8_t packed_d76_mode, bool cull_enabled,\n                                  bool accept_counter_clockwise, std::string &error) noexcept {\n    const std::uint64_t key = pipeline_key(draw) |\n        (packed_0115 ? (std::uint64_t{1} << 63u) : 0u) |\n        (static_cast<std::uint64_t>(packed_d76_mode & 3u) << 57u) |\n        (cull_enabled ? (std::uint64_t{1} << 62u) : 0u) |\n        (accept_counter_clockwise ? (std::uint64_t{1} << 61u) : 0u);\n    const auto found = s.pipelines.find(key);\n    if (found != s.pipelines.end()) return found->second.Get();\n    ComPtr<ID3D12PipelineState> pipeline = create_pipeline(\n        s, draw, packed_0115, packed_d76_mode, cull_enabled, accept_counter_clockwise, error);"
        dx12_src "${dx12_src}")
    string(REPLACE "${p2_clr_anchor}"
        "    s.packed_0115_vertices.clear();\n    s.packed_0121_vertices.clear();\n    s.packed_00a1_vertices.clear();"
        dx12_src "${dx12_src}")
    string(REPLACE "${p2_rst_anchor}"
        "    s.packed_0115_vertex_shader.Reset();\n    s.packed_0121_vertex_shader.Reset();\n    s.packed_00a1_vertex_shader.Reset();"
        dx12_src "${dx12_src}")
    string(REPLACE "${p2_acc_cap_anchor}"
        "        s.packed_0115_vertices.size() + s.packed_0121_vertices.size() + s.packed_00a1_vertices.size() +"
        dx12_src "${dx12_src}")
    string(REPLACE "${p2_acc_fn_anchor}" [=[bool ge_gpu_backend_accumulate_hardware_packed_d76(
    const GeGpuDrawDescriptor &draw,
    const GeGpuHardwareTransform &transform,
    std::uint32_t packed_mode,
    std::span<const std::byte> packed_vertices,
    std::uint32_t vertex_count,
    std::span<const std::uint32_t> triangle_indices) noexcept {
    Dx12GeState &s = state();
    if (!s.enabled || vertex_count == 0u || (packed_mode != 1u && packed_mode != 2u))
        return false;
    const std::size_t stride = packed_mode == 1u ? 12u : 8u;
    if (packed_vertices.size() != static_cast<std::size_t>(vertex_count) * stride)
        return false;
    const bool indexed = !triangle_indices.empty();
    const std::size_t emitted_count = indexed ? triangle_indices.size() : static_cast<std::size_t>(vertex_count);
    if (emitted_count == 0u ||
        (transform.primitive == 4u ? emitted_count < 3u : (emitted_count % 3u) != 0u))
        return false;
    auto &dest_vec = packed_mode == 1u ? s.packed_0121_vertices : s.packed_00a1_vertices;
    const std::size_t first_byte = dest_vec.size();
    const std::size_t first_vertex64 = first_byte / stride;
    if (first_vertex64 > std::numeric_limits<std::uint32_t>::max() ||
        s.indices.size() > std::numeric_limits<std::uint32_t>::max())
        return false;
    const std::size_t required = s.vertices.size() * sizeof(Dx12UploadVertex) +
        s.packed_0115_vertices.size() + s.packed_0121_vertices.size() + s.packed_00a1_vertices.size() +
        packed_vertices.size() + (s.indices.size() + (indexed ? triangle_indices.size() : 0u)) * sizeof(std::uint32_t) + 32u;
    if (required > kGeometryUploadCapacity) {
        ++s.report.game_vertex_overflows;
        return false;
    }
    const std::uint32_t first_vertex = static_cast<std::uint32_t>(first_vertex64);
    const std::uint32_t first_index = static_cast<std::uint32_t>(s.indices.size());
    try {
        dest_vec.resize(first_byte + packed_vertices.size());
        std::memcpy(dest_vec.data() + first_byte, packed_vertices.data(), packed_vertices.size());
        if (indexed) {
            s.indices.resize(first_index + triangle_indices.size());
            std::memcpy(s.indices.data() + first_index, triangle_indices.data(),
                        triangle_indices.size() * sizeof(std::uint32_t));
        }
        const std::uint32_t logical = std::max<std::uint32_t>(1u, transform.logical_prim_batches);
        const std::uint32_t feedback_address = draw.texture_address & 0x001FFFF0u;
        const bool framebuffer_feedback = draw.texture_enabled &&
            find_framebuffer_target(s, feedback_address) != nullptr;
        Dx12Batch batch{};
        batch.draw = draw;
        batch.first_vertex = first_vertex;
        batch.vertex_count = vertex_count;
        batch.first_index = first_index;
        batch.index_count = indexed ? static_cast<std::uint32_t>(triangle_indices.size()) : 0u;
        batch.indexed = indexed;
        batch.packed_d76_mode = static_cast<std::uint8_t>(packed_mode);
        batch.logical_draw_count = logical;
        batch.framebuffer_feedback = framebuffer_feedback;
        batch.feedback_address = feedback_address;
        batch.hardware_transform = true;
        batch.transform = transform;
        bool sampled_texture = false;
        if (draw.texture_enabled && !framebuffer_feedback) {
            if (Dx12Texture *tex = find_cached_texture(s, texture_key(draw)); tex != nullptr && tex->image) {
                batch.bound_srv_index = tex->srv_index;
                batch.bound_sampler_index = tex->sampler_index;
                sampled_texture = true;
            }
        } else if (framebuffer_feedback) {
            sampled_texture = true;
        }
        (void)append_or_merge_batch(s, std::move(batch));
        s.report.game_draw_calls += logical;
        s.report.game_triangles += transform.primitive == 4u
            ? (emitted_count > 2u ? emitted_count - 2u : 0u) : emitted_count / 3u;
        s.report.game_vertices += emitted_count;
        s.report.hw_transform_draw_calls += logical;
        s.report.hw_transform_vertices += vertex_count;
        s.report.hw_transform_prim_batches += logical;
        s.report.hw_transform_unique_vertices_decoded += transform.unique_vertices_decoded;
        s.report.hw_transform_index_reuses += transform.index_reuses;
        if (draw.texture_enabled && sampled_texture) s.report.textured_game_draw_calls += logical;
        else if (draw.texture_enabled) s.report.game_textured_draws_without_texture += logical;
        return true;
    } catch (...) {
        dest_vec.resize(first_byte);
        s.indices.resize(first_index);
        ++s.report.game_vertex_overflows;
        return false;
    }
}

bool ge_gpu_backend_accumulate_hardware_packed_0115(]=] dx12_src "${dx12_src}")
    string(REPLACE "${p2_fin_empty}"
        "    if ((s.vertices.empty() && s.packed_0115_vertices.empty() && s.packed_0121_vertices.empty() && s.packed_00a1_vertices.empty()) || s.batches.empty()) {"
        dx12_src "${dx12_src}")
    string(REPLACE "${p2_fin_off}"
        "    const std::size_t packed_offset = (vertex_bytes + 3u) & ~std::size_t{3u};\n    const std::size_t packed_bytes = s.packed_0115_vertices.size();\n    const std::size_t packed_0121_offset = (packed_offset + packed_bytes + 3u) & ~std::size_t{3u};\n    const std::size_t packed_0121_bytes = s.packed_0121_vertices.size();\n    const std::size_t packed_00a1_offset = (packed_0121_offset + packed_0121_bytes + 3u) & ~std::size_t{3u};\n    const std::size_t packed_00a1_bytes = s.packed_00a1_vertices.size();\n    const std::size_t index_offset = (packed_00a1_offset + packed_00a1_bytes + 3u) & ~std::size_t{3u};"
        dx12_src "${dx12_src}")
    string(REPLACE "${p2_fin_cpy}"
        "    if (packed_bytes != 0u)\n        std::memcpy(frame.mapped_upload + packed_offset, s.packed_0115_vertices.data(), packed_bytes);\n    if (packed_0121_bytes != 0u)\n        std::memcpy(frame.mapped_upload + packed_0121_offset, s.packed_0121_vertices.data(), packed_0121_bytes);\n    if (packed_00a1_bytes != 0u)\n        std::memcpy(frame.mapped_upload + packed_00a1_offset, s.packed_00a1_vertices.data(), packed_00a1_bytes);"
        dx12_src "${dx12_src}")
    string(REPLACE "${p2_fin_vb}"
        "    const D3D12_VERTEX_BUFFER_VIEW packed_vb{\n        frame.upload_buffer->GetGPUVirtualAddress() + packed_offset,\n        static_cast<UINT>(packed_bytes), 10u};\n    const D3D12_VERTEX_BUFFER_VIEW packed_0121_vb{\n        frame.upload_buffer->GetGPUVirtualAddress() + packed_0121_offset,\n        static_cast<UINT>(packed_0121_bytes), 12u};\n    const D3D12_VERTEX_BUFFER_VIEW packed_00a1_vb{\n        frame.upload_buffer->GetGPUVirtualAddress() + packed_00a1_offset,\n        static_cast<UINT>(packed_00a1_bytes), 8u};"
        dx12_src "${dx12_src}")
    string(REPLACE "${p2_fin_act}"
        "    std::uint8_t active_vertex_layout_mode = 0xFFu;\n    bool active_vertex_layout_valid = false;"
        dx12_src "${dx12_src}")
    string(REPLACE "${p2_fin_bind}"
        "        const std::uint8_t batch_vlayout = batch.packed_0115 ? 1u : (batch.packed_d76_mode != 0u ? static_cast<std::uint8_t>(batch.packed_d76_mode + 1u) : 0u);\n        if (!active_vertex_layout_valid || active_vertex_layout_mode != batch_vlayout) {\n            const D3D12_VERTEX_BUFFER_VIEW &active_vb = batch_vlayout == 1u ? packed_vb : (batch_vlayout == 2u ? packed_0121_vb : (batch_vlayout == 3u ? packed_00a1_vb : vb));\n            s.list->IASetVertexBuffers(0u, 1u, &active_vb);\n            active_vertex_layout_mode = batch_vlayout;\n            active_vertex_layout_valid = true;\n        }\n\n        const bool batch_cull = batch.hardware_transform && batch.transform.cull_enabled;\n        const bool batch_accept_ccw = batch_cull && batch.transform.accept_counter_clockwise;\n        const std::uint64_t batch_pipeline_key = pipeline_key(batch.draw) |\n            (batch.packed_0115 ? (std::uint64_t{1} << 63u) : 0u) |\n            (static_cast<std::uint64_t>(batch.packed_d76_mode & 3u) << 57u) |\n            (batch_cull ? (std::uint64_t{1} << 62u) : 0u) |\n            (batch_accept_ccw ? (std::uint64_t{1} << 61u) : 0u);\n        if (active_pipeline == nullptr || batch_pipeline_key != active_pipeline_key) {\n            ID3D12PipelineState *pipeline = pipeline_for(\n                s, batch.draw, batch.packed_0115, batch.packed_d76_mode, batch_cull, batch_accept_ccw, error);"
        dx12_src "${dx12_src}")
    string(REPLACE "${p2_stub_anchor}"
        "bool ge_gpu_backend_accumulate_hardware_packed_d76(const GeGpuDrawDescriptor &, const GeGpuHardwareTransform &, std::uint32_t, std::span<const std::byte>, std::uint32_t, std::span<const std::uint32_t>) noexcept { return false; }\n${p2_stub_anchor}"
        dx12_src "${dx12_src}")

    # Dynamic on-screen button prompt atlas replacement (Keyboard+Mouse / Xbox / PlayStation).
    get_filename_component(d76_src_dir "${CMAKE_CURRENT_FUNCTION_LIST_DIR}/../src" ABSOLUTE)
    set(bp_inc_anchor "#include \"vcs_config.hpp\"")
    set(bp_state_anchor "    std::vector<std::uint64_t> pending_texture_keys;")
    set(bp_upload_anchor "    D3D12_RESOURCE_DESC desc{};\n    desc.Dimension = D3D12_RESOURCE_DIMENSION_TEXTURE2D;\n    desc.Width = base_width;\n    desc.Height = base_height;")
    set(bp_emplace_anchor "    s.pending_texture_keys.push_back(key);\n    s.textures.emplace(key, std::move(texture));")
    set(bp_finish_anchor "    record_pending_texture_uploads(s, frame);")
    set(bp_reset_anchor "    s.textures.clear();\n    s.pending_texture_keys.clear();")
    foreach(needle IN ITEMS "${bp_inc_anchor}" "${bp_state_anchor}" "${bp_upload_anchor}" "${bp_emplace_anchor}" "${bp_finish_anchor}" "${bp_reset_anchor}")
        string(FIND "${dx12_src}" "${needle}" pos)
        if(pos EQUAL -1)
            message(FATAL_ERROR "Cannot find button prompt atlas anchor in ge_gpu_backend_dx12.cpp: ${needle}")
        endif()
    endforeach()
    string(REPLACE "${bp_inc_anchor}"
        "${bp_inc_anchor}\n#include \"${d76_src_dir}/button_prompts.hpp\"\nnamespace vcs {\nint d76_controls_overlay_context() noexcept;\nstd::uint8_t d76_active_prompt_style() noexcept;\nstd::uint32_t d76_prompt_device_generation() noexcept;\n}\nnamespace {\nconst d76::KeyBindings &d76_dx12_key_bindings() {\n    static const d76::KeyBindings kb = []() {\n        d76::KeyBindings b = d76::default_key_bindings();\n        const auto &cfg = vcs::vcs_configuration();\n        if (cfg.initialized && !cfg.source_path.empty()) d76::load_keyboard_section(cfg.source_path, b);\n        else if (cfg.initialized && !cfg.executable_directory.empty()) d76::load_keyboard_section(cfg.executable_directory / \"PSPNative.ini\", b);\n        return b;\n    }();\n    return kb;\n}\nconst d76::GamepadBindings &d76_dx12_gamepad_bindings() {\n    static const d76::GamepadBindings gp = []() {\n        const auto &cfg = vcs::vcs_configuration();\n        d76::GamepadBindings b = d76::default_gamepad_bindings(cfg.controls.modern_control_scheme);\n        if (cfg.initialized && !cfg.source_path.empty()) d76::load_gamepad_section(cfg.source_path, b);\n        else if (cfg.initialized && !cfg.executable_directory.empty()) d76::load_gamepad_section(cfg.executable_directory / \"PSPNative.ini\", b);\n        return b;\n    }();\n    return gp;\n}\nstd::uint32_t d76_prompt_atlas_generation() noexcept {\n    const std::uint8_t style = vcs::d76_active_prompt_style();\n    const int raw_ctx = vcs::d76_controls_overlay_context();\n    const std::uint32_t ctx_bucket = (raw_ctx == 0 || raw_ctx == 3) ? 0u : (raw_ctx == 2 ? 2u : 1u);\n    const std::uint32_t ctx_bits = (style == 0u || (style == 1u && vcs::vcs_configuration().controls.modern_control_scheme)) ? ctx_bucket : 0u;\n    return (vcs::d76_prompt_device_generation() * 131u) ^ (static_cast<std::uint32_t>(style) << 20u) ^ (ctx_bits << 24u);\n}\nstd::vector<std::byte> d76_build_active_prompt_atlas(const std::vector<std::byte> &orig, std::uint32_t &out_w, std::uint32_t &out_h) {\n    const std::uint8_t style = vcs::d76_active_prompt_style();\n    if (style >= 2u) {\n        out_w = d76::kPromptAtlasOrigWidth;\n        out_h = d76::kPromptAtlasOrigHeight;\n        return orig;\n    }\n    out_w = d76::kPromptAtlasHiWidth;\n    out_h = d76::kPromptAtlasHiHeight;\n    return d76::build_prompt_atlas_rgba8(\n        orig, static_cast<d76::PromptDevice>(style), vcs::d76_controls_overlay_context(),\n        d76_dx12_key_bindings(), d76_dx12_gamepad_bindings(),\n        vcs::vcs_configuration().controls.modern_control_scheme);\n}\n}"
        dx12_src "${dx12_src}")
    string(REPLACE "${bp_state_anchor}"
        "${bp_state_anchor}\n    std::uint64_t d76_prompt_atlas_key{};\n    std::uint32_t d76_prompt_atlas_gen{};\n    std::vector<std::byte> d76_prompt_orig_rgba;"
        dx12_src "${dx12_src}")
    string(REPLACE "${bp_upload_anchor}"
        "    bool d76_is_prompt_atlas = false;\n    if (base_width == d76::kPromptAtlasOrigWidth && base_height == d76::kPromptAtlasOrigHeight &&\n        mip_levels == 1u && checksum == d76::kPromptAtlasWord64Hash) {\n        d76_is_prompt_atlas = true;\n        s.d76_prompt_orig_rgba = packed;\n        s.d76_prompt_atlas_key = key;\n        s.d76_prompt_atlas_gen = d76_prompt_atlas_generation();\n        std::uint32_t rw = base_width, rh = base_height;\n        packed = d76_build_active_prompt_atlas(s.d76_prompt_orig_rgba, rw, rh);\n        base_width = rw;\n        base_height = rh;\n        expected = packed.size();\n    }\n${bp_upload_anchor}"
        dx12_src "${dx12_src}")
    string(REPLACE "${bp_emplace_anchor}"
        "    texture.is_d76_prompt_atlas = d76_is_prompt_atlas;\n${bp_emplace_anchor}"
        dx12_src "${dx12_src}")
    string(REPLACE "${bp_finish_anchor}" [=[    if (s.d76_prompt_atlas_key != 0u && !s.d76_prompt_orig_rgba.empty()) {
        const std::uint32_t cur_gen = d76_prompt_atlas_generation();
        if (cur_gen != s.d76_prompt_atlas_gen) {
            s.d76_prompt_atlas_gen = cur_gen;
            auto found = s.textures.find(s.d76_prompt_atlas_key);
            if (found != s.textures.end() && found->second.is_d76_prompt_atlas) {
                Dx12Texture &tex = found->second;
                std::uint32_t rw = d76::kPromptAtlasOrigWidth;
                std::uint32_t rh = d76::kPromptAtlasOrigHeight;
                std::vector<std::byte> rebuilt = d76_build_active_prompt_atlas(s.d76_prompt_orig_rgba, rw, rh);
                D3D12_RESOURCE_DESC rdesc{};
                rdesc.Dimension = D3D12_RESOURCE_DIMENSION_TEXTURE2D;
                rdesc.Width = rw;
                rdesc.Height = rh;
                rdesc.DepthOrArraySize = 1u;
                rdesc.MipLevels = 1u;
                rdesc.Format = kColorFormat;
                rdesc.SampleDesc.Count = 1u;
                rdesc.Layout = D3D12_TEXTURE_LAYOUT_UNKNOWN;
                D3D12_HEAP_PROPERTIES rheap{};
                rheap.Type = D3D12_HEAP_TYPE_DEFAULT;
                ComPtr<ID3D12Resource> new_img;
                if (SUCCEEDED(s.device->CreateCommittedResource(
                        &rheap, D3D12_HEAP_FLAG_NONE, &rdesc,
                        D3D12_RESOURCE_STATE_COPY_DEST, nullptr, IID_PPV_ARGS(&new_img)))) {
                    const std::uint32_t new_srv = allocate_texture_srv(s);
                    if (new_srv != 0u) {
                        const std::uint32_t old_srv = tex.srv_index;
                        for (Dx12FrameResources &retire : s.frames)
                            retire.transient_resources.push_back(tex.image);
                        retire_texture_srv(s, old_srv);
                        s.texture_cache_bytes -= std::min<std::uint64_t>(s.texture_cache_bytes, tex.resident_bytes);
                        tex.image = std::move(new_img);
                        tex.srv_index = new_srv;
                        tex.width = rw;
                        tex.height = rh;
                        tex.mip_levels = 1u;
                        tex.resident_bytes = rebuilt.size();
                        tex.rgba8 = std::move(rebuilt);
                        s.texture_cache_bytes += tex.resident_bytes;
                        D3D12_SHADER_RESOURCE_VIEW_DESC srv_d{};
                        srv_d.Shader4ComponentMapping = D3D12_DEFAULT_SHADER_4_COMPONENT_MAPPING;
                        srv_d.Format = kColorFormat;
                        srv_d.ViewDimension = D3D12_SRV_DIMENSION_TEXTURE2D;
                        srv_d.Texture2D.MipLevels = 1u;
                        s.device->CreateShaderResourceView(tex.image.Get(), &srv_d, srv_cpu(s, tex.srv_index));
                        for (Dx12Batch &b : s.batches)
                            if (b.bound_srv_index == old_srv) b.bound_srv_index = new_srv;
                        clear_texture_lookup_cache(s);
                        s.pending_texture_keys.push_back(s.d76_prompt_atlas_key);
                    }
                }
            }
        }
    }
    record_pending_texture_uploads(s, frame);]=]
        dx12_src "${dx12_src}")
    string(REPLACE "${bp_reset_anchor}"
        "    s.d76_prompt_atlas_key = 0u;\n    s.d76_prompt_atlas_gen = 0u;\n    s.d76_prompt_orig_rgba.clear();\n${bp_reset_anchor}"
        dx12_src "${dx12_src}")

    set(adapted_dx12 "${CMAKE_BINARY_DIR}/driver76_ge_gpu_backend_dx12.cpp")
    file(CONFIGURE OUTPUT "${adapted_dx12}" CONTENT "${dx12_src}" @ONLY)
    set_source_files_properties("${adapted_dx12}" PROPERTIES OBJECT_DEPENDS
        "${d76_src_dir}/button_prompts.hpp;${d76_src_dir}/keybindings.hpp;${d76_src_dir}/gamepad_bindings.hpp")
    list(REMOVE_ITEM sources "${orig_dx12}")
    list(APPEND sources "${adapted_dx12}")

    # 3b. Replace audio_output.cpp with Driver '76's async waveOut writer so
    #     blocking WinMM driver calls (20-65 ms waveOutWrite/waveOutReset stalls)
    #     run on a dedicated background thread and never freeze the game thread,
    #     while preserving future-scheduled channel safety and Alt+Tab mute/flush.
    set(orig_audio "${host_dir}/audio_output.cpp")
    if(orig_audio IN_LIST sources)
        set(d76_audio_src "${CMAKE_CURRENT_FUNCTION_LIST_DIR}/../src/audio_output.cpp")
        list(REMOVE_ITEM sources "${orig_audio}")
        list(APPEND sources "${d76_audio_src}")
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
                    "${d76_ov_src_dir}/controls_overlay.inl" "${d76_ov_src_dir}/keybindings.hpp" "${d76_ov_src_dir}/gamepad_bindings.hpp")
                file(READ "${d76_ov_src_dir}/controls_overlay.inl" d76_ov_inl)
                string(REPLACE "#include \"vcs_config.hpp\""
                    "#include \"vcs_config.hpp\"\n#include \"${d76_ov_src_dir}/keybindings.hpp\"\n#include \"${d76_ov_src_dir}/gamepad_bindings.hpp\"\n${d76_ov_inl}"
                    tu_src "${tu_src}")
                string(REPLACE "std::uint32_t g_last_observed_target{};"
                    "std::uint32_t g_last_observed_target{0xFFFFFFFFu};"
                    tu_src "${tu_src}")
                string(REPLACE "g_last_observed_target = 0u;"
                    "g_last_observed_target = 0xFFFFFFFFu;"
                    tu_src "${tu_src}")
                string(REPLACE "[[nodiscard]] bool enabled() noexcept {\n    const VcsConfiguration &config = vcs_configuration();\n    return config.initialized && config.display.show_fps;\n}"
                    "[[nodiscard]] bool enabled() noexcept {\n    return d76_fps_overlay_visible();\n}"
                    tu_src "${tu_src}")
                string(REPLACE "    if (!enabled() || draw.clear_mode || vertex_weight == 0u) return;\n    const std::uint32_t target = draw.framebuffer_address & 0x001FFFF0u;\n    if (target == 0u) return;"
                    "    if ((!enabled() && !d76_controls_overlay_visible() && !d76_achievement_toast_active()) || draw.clear_mode || vertex_weight == 0u) return;\n    const std::uint32_t target = draw.framebuffer_address & 0x001FFFF0u;"
                    tu_src "${tu_src}")
                string(REPLACE "    if (!enabled() || !ge_gpu_backend_graphics_ready()) {\n        clear_targets();\n        return;\n    }\n\n    const std::uint32_t target = selected_framebuffer & 0x001FFFF0u;\n    TargetCandidate *found = target != 0u ? find_target(target) : nullptr;"
                    "    const bool show_fps_now = enabled();\n    const bool show_ctrl_now = d76_controls_overlay_visible();\n    const bool show_ach_now = d76_achievement_toast_active();\n    if ((!show_fps_now && !show_ctrl_now && !show_ach_now) || !ge_gpu_backend_graphics_ready()) {\n        clear_targets();\n        return;\n    }\n\n    const std::uint32_t target = selected_framebuffer & 0x001FFFF0u;\n    TargetCandidate *found = find_target(target);"
                    tu_src "${tu_src}")
                string(REPLACE "    GeGpuDrawDescriptor draw = found->draw;\n    clear_targets();"
                    "    GeGpuDrawDescriptor draw = found->draw;\n    clear_targets();\n    if (show_ctrl_now) d76_render_controls_overlay(draw);\n    if (show_ach_now) d76_render_achievement_toast(draw);\n    if (show_fps_now) d76_render_perf_overlay(draw);\n    else d76_reset_perf_overlay();\n    return;"
                    tu_src "${tu_src}")
                string(REPLACE "    emit_text(vertices, label, 9.0f, 9.0f, 1.5f, 0xFF000000u);\n    emit_text(vertices, label, 8.0f, 8.0f, 1.5f, 0xFFE8F8FFu);"
                    "    emit_text(vertices, label, 5.6f, 5.6f, 0.85f, 0xFF000000u);\n    emit_text(vertices, label, 5.0f, 5.0f, 0.85f, 0xFFE8F8FFu);"
                    tu_src "${tu_src}")
                string(REPLACE "std::clamp(g_fps, 0.0, 999.9)"
                    "std::clamp(g_fps, 0.0, 9999.9)"
                    tu_src "${tu_src}")
                string(REPLACE "    draw.depth_write_enabled = false;"
                    "    draw.depth_write_enabled = false;\n    draw.stencil_test_enabled = false;"
                    tu_src "${tu_src}")
            endif()
            set(adapted_tu "${CMAKE_BINARY_DIR}/driver76_${tu}")
            file(CONFIGURE OUTPUT "${adapted_tu}" CONTENT "${tu_src}" @ONLY)
            if(tu STREQUAL "vcs_fps_overlay.cpp")
                set_source_files_properties("${adapted_tu}" PROPERTIES OBJECT_DEPENDS
                    "${d76_ov_src_dir}/controls_overlay.inl;${d76_ov_src_dir}/keybindings.hpp;${d76_ov_src_dir}/gamepad_bindings.hpp")
            endif()
            list(REMOVE_ITEM sources "${orig_tu}")
            list(APPEND sources "${adapted_tu}")
        endif()
    endforeach()

    # Ensure adapted files in CMAKE_BINARY_DIR still find original host/ headers.
    target_include_directories(PSPNative PRIVATE "${CMAKE_BINARY_DIR}" "${host_dir}")
    set(${sources_var} "${sources}" PARENT_SCOPE)
endfunction()
