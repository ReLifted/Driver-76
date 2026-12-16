# Apply the same signature change to the pinned renderer and its declaration.
function(driver76_replace code anchor replacement)
    string(FIND "${${code}}" "${anchor}" pos)
    if(pos EQUAL -1)
        message(FATAL_ERROR "Cannot find GE hook: ${anchor}")
    endif()
    string(REPLACE "${anchor}" "${replacement}" result "${${code}}")
    set(${code} "${result}" PARENT_SCOPE)
endfunction()

function(driver76_batch_commands code)
    set(src "${CMAKE_CURRENT_FUNCTION_LIST_DIR}/../src")
    foreach(part IN ITEMS ge_batch ge_batch_commit)
        set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${src}/${part}.inl")
        file(READ "${src}/${part}.inl" ${part})
    endforeach()
    set(anchor "GeRenderStats render_stats{};")
    driver76_replace(${code} "${anchor}" "${ge_batch}\n            ${anchor}")
    driver76_replace(${code} "render_data, render_stats, render_error,"
        "render_data, strips, render_stats, render_error,")
    set(anchor "ge_state.vertex_address = render_stats.next_vertex_address;")
    driver76_replace(${code} "${anchor}" "${ge_batch_commit}\n            ${anchor}")
    set(${code} "${${code}}" PARENT_SCOPE)
endfunction()

function(driver76_batch_renderer code)
    set(header "${CMAKE_SOURCE_DIR}/host/ge_renderer.hpp")
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${header}")
    file(READ "${header}" decl)
    foreach(unit IN ITEMS decl ${code})
        set(anchor "std::uint32_t primitive_data,\n                         GeRenderStats &stats,")
        driver76_replace(${unit} "${anchor}"
            "std::uint32_t primitive_data, Driver76Strips &strips,\n                         GeRenderStats &stats,")
    endforeach()
    set(strip_header "${CMAKE_CURRENT_FUNCTION_LIST_DIR}/../src/ge_strips.hpp")
    file(CONFIGURE OUTPUT "${CMAKE_BINARY_DIR}/ge_renderer.hpp"
        CONTENT "#include \"${strip_header}\"\n${decl}" @ONLY)

    driver76_replace(${code} "const std::uint32_t count = primitive_data & 0xFFFFu;"
        "std::uint32_t count = primitive_data & 0xFFFFu;")

    # Fast-skip degenerate PRIMs (e.g. count < 3 for triangle lists/strips/fans)
    # before draw-descriptor / texture / GPU setup work.
    driver76_replace(${code}
        "    VertexLayout layout;\n    if (!build_vertex_layout_cached(data24(commands[0x12u]), layout, error)) return false;"
        "    VertexLayout layout;\n    if (!build_vertex_layout_cached(data24(commands[0x12u]), layout, error)) return false;\n    if (!collect_diagnostic_stats && strips.size <= 1u &&\n        ((primitive >= 3u && primitive <= 5u && count < 3u) ||\n         ((primitive == 1u || primitive == 2u) && count < 2u))) {\n        const std::uint32_t d76_isize = index_size(layout.index_type);\n        if (d76_isize == 0u) stats.next_vertex_address = vertex_address + count * layout.stride;\n        else stats.next_index_address = index_address + count * d76_isize;\n        return true;\n    }")

    # Cache CLUT checksum + texture keys inside cached_draw_state across PRIMs
    # sharing the same draw_state_revision (execute_ge_list bumps the revision
    # on every CLOAD 0xC4 and on every list entry).
    set(clut_cache_anchor [=[            gpu_draw.texture_content_signature = 0u;
            gpu_draw.clut_checksum = 0u;
            if (draw_state_revision != 0u) {
                cached_draw_state = gpu_draw;
                cached_draw_revision = draw_state_revision;
            }
        }
        gpu_draw.primitive = primitive;
        gpu_draw.vertex_count = count;

        // CLUT bytes can be rewritten by guest code between lists without a GE
        // register change, so preserve conservative per-draw palette validation.
        gpu_draw.clut_checksum = 0u;
        if (gpu_draw.texture_format >= 4u && gpu_draw.texture_format <= 7u &&
            gpu_draw.clut_address != 0u) {
            // Only the window this draw can index: index = ((raw >> shift) &
            // mask) + start. Hashing all 256 entries folded in palette slots the
            // texture never reads, so an unrelated recolour elsewhere in the CLUT
            // minted a new cache key -- 35491 shared images and 850 MB decoded in
            // one session, against 587 and 75 MB.
            const std::uint32_t entry_bytes = gpu_draw.clut_format == 3u ? 4u : 2u;
            const std::uint32_t first = std::min(gpu_draw.clut_start, 255u);
            const std::uint32_t last = std::min(first + gpu_draw.clut_mask, 255u);
            const std::uint32_t offset_bytes = first * entry_bytes;
            const std::uint32_t clut_bytes = (last - first + 1u) * entry_bytes;
            if (const std::uint8_t *clut = memory.raw_pointer(
                    gpu_draw.clut_address + offset_bytes, clut_bytes)) {
                std::uint32_t checksum = 2166136261u;
                std::uint32_t offset = 0u;
                for (; offset + 4u <= clut_bytes; offset += 4u) {
                    const std::uint32_t word = static_cast<std::uint32_t>(clut[offset]) |
                        (static_cast<std::uint32_t>(clut[offset + 1u]) << 8u) |
                        (static_cast<std::uint32_t>(clut[offset + 2u]) << 16u) |
                        (static_cast<std::uint32_t>(clut[offset + 3u]) << 24u);
                    checksum ^= word;
                    checksum *= 16777619u;
                }
                if (offset < clut_bytes) {
                    std::uint32_t tail = clut[offset];
                    if (offset + 1u < clut_bytes) tail |= static_cast<std::uint32_t>(clut[offset + 1u]) << 8u;
                    checksum ^= tail;
                    checksum *= 16777619u;
                }
                gpu_draw.clut_checksum = checksum;
            }
        }
        // All texture identity fields, including the mutable CLUT checksum, are
        // final now. Hash them once; the backend will reuse these derived keys
        // throughout signature/cache/upload/accumulation for this PRIM.
        ge_gpu_backend_prepare_texture_keys(gpu_draw);]=])
    driver76_replace(${code} "${clut_cache_anchor}" [=[            gpu_draw.texture_content_signature = 0u;
            gpu_draw.clut_checksum = 0u;
            if (gpu_draw.texture_format >= 4u && gpu_draw.texture_format <= 7u &&
                gpu_draw.clut_address != 0u) {
                const std::uint32_t entry_bytes = gpu_draw.clut_format == 3u ? 4u : 2u;
                const std::uint32_t first = std::min(gpu_draw.clut_start, 255u);
                const std::uint32_t last = std::min(first + gpu_draw.clut_mask, 255u);
                const std::uint32_t offset_bytes = first * entry_bytes;
                const std::uint32_t clut_bytes = (last - first + 1u) * entry_bytes;
                if (const std::uint8_t *clut = memory.raw_pointer(
                        gpu_draw.clut_address + offset_bytes, clut_bytes)) {
                    std::uint32_t checksum = 2166136261u;
                    std::uint32_t offset = 0u;
                    for (; offset + 4u <= clut_bytes; offset += 4u) {
                        std::uint32_t word{};
                        std::memcpy(&word, clut + offset, 4u);
                        checksum ^= word;
                        checksum *= 16777619u;
                    }
                    if (offset < clut_bytes) {
                        std::uint32_t tail = clut[offset];
                        if (offset + 1u < clut_bytes) tail |= static_cast<std::uint32_t>(clut[offset + 1u]) << 8u;
                        checksum ^= tail;
                        checksum *= 16777619u;
                    }
                    gpu_draw.clut_checksum = checksum;
                }
            }
            ge_gpu_backend_prepare_texture_keys(gpu_draw);
            if (draw_state_revision != 0u) {
                cached_draw_state = gpu_draw;
                cached_draw_revision = draw_state_revision;
            }
        }
        gpu_draw.primitive = primitive;
        gpu_draw.vertex_count = count;]=])

    # Skip GTA VCS CloudWorks per-draw camera probe (reads VCS-only RAM 0x08BC87E0
    # and hardcodes VCS framebuffer 0x00088000 on every 3D PRIM).
    set(cloud_obs_anchor [=[        if (!gpu_draw.through && !gpu_draw.clear_mode &&
            primitive >= 3u && primitive <= 5u) {
            const std::array<float, 6> cloud_viewport{
                decode_float24(data24(commands[0x42u])),
                decode_float24(data24(commands[0x43u])),
                decode_float24(data24(commands[0x45u])),
                decode_float24(data24(commands[0x46u])),
                static_cast<float>(data24(commands[0x4Cu]) & 0xFFFFu) / 16.0f,
                static_cast<float>(data24(commands[0x4Du]) & 0xFFFFu) / 16.0f};
            // VCS' authoritative camera origin. The affine GE view used by
            // individual passes is not guaranteed to encode this position as
            // a rigid inverse (reflections and camera-relative passes do not),
            // which made a world-space cloud slab orbit while only turning.
            constexpr std::uint32_t kVcsCameraPosition = 0x08BC87E0u;
            std::array<float, 3> cloud_camera_position{};
            if (memory.contains(kVcsCameraPosition, 12u)) {
                cloud_camera_position = {
                    std::bit_cast<float>(memory.load32(kVcsCameraPosition + 0u)),
                    std::bit_cast<float>(memory.load32(kVcsCameraPosition + 4u)),
                    std::bit_cast<float>(memory.load32(kVcsCameraPosition + 8u))};
            }
            ge_gpu_backend_observe_camera(transform.view, transform.projection,
                                          cloud_viewport, cloud_camera_position,
                                          gpu_draw, count);
        }]=])
    driver76_replace(${code} "${cloud_obs_anchor}" "        // CloudWorks VCS camera probe disabled for Driver '76.")

    # Avoid locking stride_mutex on every PRIM when framebuffer target and stride
    # are unchanged and no aliased targets have been seen.
    set(stride_lock_anchor [=[            const std::uint32_t target = gpu_draw.framebuffer_address & 0x001FFFF0u;
            std::lock_guard lock(stride_mutex);]=])
    driver76_replace(${code} "${stride_lock_anchor}" [=[            static const bool d76_stride_seq_diag = std::getenv("PSPRECOMP_GE_STRIDE_SEQ") != nullptr;
            static std::atomic<std::uint32_t> d76_fast_target{~0u};
            static std::atomic<std::uint32_t> d76_fast_stride{~0u};
            static std::atomic<bool> d76_any_aliased{false};
            const std::uint32_t target = gpu_draw.framebuffer_address & 0x001FFFF0u;
            if (!d76_stride_seq_diag && !d76_any_aliased.load(std::memory_order_relaxed) &&
                target == d76_fast_target.load(std::memory_order_relaxed) &&
                gpu_draw.framebuffer_stride == d76_fast_stride.load(std::memory_order_relaxed)) {
                // Fast path: unchanged target/stride and no aliased surfaces.
            } else {
            std::lock_guard lock(stride_mutex);]=])
    driver76_replace(${code}
        "                if (!inserted && slot->second != gpu_draw.framebuffer_stride && aliased.insert(target).second)\n                    std::cerr << \"[ge] target 0x\" << std::hex << target << std::dec\n                              << \" drawn with several strides: the GPU path skips passes that sample it\" << '\\n';\n            }"
        "                if (!inserted && slot->second != gpu_draw.framebuffer_stride && aliased.insert(target).second) {\n                    d76_any_aliased.store(true, std::memory_order_relaxed);\n                    std::cerr << \"[ge] target 0x\" << std::hex << target << std::dec\n                              << \" drawn with several strides: the GPU path skips passes that sample it\" << '\\n';\n                }\n                d76_fast_target.store(target, std::memory_order_relaxed);\n                d76_fast_stride.store(gpu_draw.framebuffer_stride, std::memory_order_relaxed);\n            }")
    driver76_replace(${code}
        "                return true;\n        }\n        if (!skip_vramtex.empty()"
        "                return true;\n            }\n        }\n        if (!skip_vramtex.empty()")
    set(anchor "if (hw_transform_eligible) {")
    driver76_replace(${code} "${anchor}" [=[if (hw_transform_eligible) {
        // The packed 0115 path uses native strips. Feedback needs a separate
        // snapshot per draw. Keep both paths and every software fallback intact.
        if (strips.size > 1u && layout.type != 0x0115u &&
            !ge_gpu_backend_is_framebuffer_feedback_texture(gpu_draw)) {
            if (ge_phase_diag_enabled()) g_ge_vertex_count += strips.vertices - count;
            count = strips.vertices;
            gpu_draw.vertex_count = count;
            logical_primitive_count = strips.size;
            strips.merged = true;
        }]=])
    set(anchor "        } else if (primitive == 4u) {\n            for (std::size_t i = 0u; i + 2u < count; ++i) {")
    driver76_replace(${code} "${anchor}"
        "        } else if (strips.merged) {\n            strips.triangles(emit_triangle);\n${anchor}")

    set(city "${CMAKE_CURRENT_FUNCTION_LIST_DIR}/../src/ge_city_vertices.inl")
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${city}")
    file(READ "${city}" decode)
    set(anchor "const auto decode_one = [&](std::size_t i, std::string &decode_error) -> bool {")
    driver76_replace(${code} "${anchor}"
        "${decode}\n        ${anchor}\n            if (city_vertices) { decode_city_vertex(i); return true; }")

    # Roughly 2,500 visibility tests per city frame. Pre-multiply MVP once per
    # BBOX and read positions directly from raw guest RAM when contiguous.
    set(bbox_loop_anchor [=[    const IndexStreamReader bbox_indices =
        make_index_reader(memory, index_address, layout.index_type, count);
    for (std::uint32_t element = 0u; element < count; ++element) {
        const std::uint32_t index = bbox_indices(element);
        Vertex vertex{};
        if (!decode_vertex(memory, vertex_address + index * layout.stride, layout,
                           commands, transform, vertex, error)) return false;]=])
    driver76_replace(${code} "${bbox_loop_anchor}" [=[    const IndexStreamReader bbox_indices =
        make_index_reader(memory, index_address, layout.index_type, count);
    const bool bbox_fast = !layout.through && layout.morph_count == 1u && layout.weight_type == 0u && layout.position_type != 0u;
    const std::uint8_t *bbox_raw = (bbox_fast && layout.index_type == 0u)
        ? memory.raw_pointer(vertex_address, static_cast<std::size_t>(count) * layout.stride)
        : nullptr;
    std::array<float, 16> bbox_mvp{};
    if (bbox_fast) {
        const auto m_wv = multiply_mat4(affine_4x3_to_mat4(transform.view),
                                        affine_4x3_to_mat4(transform.world));
        bbox_mvp = multiply_mat4(transform.projection, m_wv);
        const float pos_scale = layout.position_type == 2u ? (1.0f / 32768.0f)
            : (layout.position_type == 1u ? (1.0f / 128.0f) : 1.0f);
        if (pos_scale != 1.0f) {
            for (std::size_t k = 0u; k < 12u; ++k) bbox_mvp[k] *= pos_scale;
        }
    }
    for (std::uint32_t element = 0u; element < count; ++element) {
        const std::uint32_t index = bbox_indices(element);
        Vertex vertex{};
        if (bbox_raw != nullptr) {
            const std::uint8_t *p = bbox_raw + static_cast<std::size_t>(element) * layout.stride + layout.position_offset;
            float mx = 0.0f, my = 0.0f, mz = 0.0f;
            if (layout.position_type == 2u) {
                std::int16_t sx, sy, sz;
                std::memcpy(&sx, p, 2u); std::memcpy(&sy, p + 2u, 2u); std::memcpy(&sz, p + 4u, 2u);
                mx = static_cast<float>(sx); my = static_cast<float>(sy); mz = static_cast<float>(sz);
            } else if (layout.position_type == 1u) {
                mx = static_cast<float>(static_cast<std::int8_t>(p[0]));
                my = static_cast<float>(static_cast<std::int8_t>(p[1]));
                mz = static_cast<float>(static_cast<std::int8_t>(p[2]));
            } else {
                std::memcpy(&mx, p, 4u); std::memcpy(&my, p + 4u, 4u); std::memcpy(&mz, p + 8u, 4u);
            }
            vertex.x = bbox_mvp[0] * mx + bbox_mvp[4] * my + bbox_mvp[8] * mz + bbox_mvp[12];
            vertex.y = bbox_mvp[1] * mx + bbox_mvp[5] * my + bbox_mvp[9] * mz + bbox_mvp[13];
            vertex.z = bbox_mvp[2] * mx + bbox_mvp[6] * my + bbox_mvp[10] * mz + bbox_mvp[14];
            vertex.w = bbox_mvp[3] * mx + bbox_mvp[7] * my + bbox_mvp[11] * mz + bbox_mvp[15];
        } else if (bbox_fast && memory.contains(vertex_address + index * layout.stride, layout.stride)) {
            const auto model = read_vector3(memory, vertex_address + index * layout.stride + layout.position_offset, layout.position_type);
            const auto world = transform_4x3(transform.world, model);
            const auto view = transform_4x3(transform.view, world);
            const auto clip = transform_4x4(transform.projection, view);
            vertex.x = clip.x; vertex.y = clip.y; vertex.z = clip.z; vertex.w = clip.w;
        } else if (!decode_vertex(memory, vertex_address + index * layout.stride, layout,
                                  commands, transform, vertex, error)) {
            return false;
        }]=])

    # Keep decoded_vertices grown-only to avoid zero-initializing 60 bytes per
    # vertex on every draw call (~4.7 MB/frame of dead memset).
    driver76_replace(${code} "        decoded_vertices.clear();\n        submitted_vertices.clear();"
        "        submitted_vertices.clear();")
    driver76_replace(${code} "        decoded_vertices.resize(decode_count);"
        "        if (decoded_vertices.size() < decode_count) decoded_vertices.resize(decode_count);")
    driver76_replace(${code} "        if (collect_diagnostic_stats) stats.decoded_vertices += decoded_vertices.size();"
        "        if (collect_diagnostic_stats) stats.decoded_vertices += decode_count;")
    driver76_replace(${code} "                decoded_vertices.size() == count) {\n                if (collect_diagnostic_stats) stats.triangles += count / 3u;\n                {\n                    PhaseTimer accumulate_timer(g_ge_gpu_accumulate_ns);\n                    ge_gpu_backend_accumulate_hardware_triangles(\n                        effective_draw, hw, decoded_vertices, {});"
        "                decode_count == count) {\n                if (collect_diagnostic_stats) stats.triangles += count / 3u;\n                {\n                    PhaseTimer accumulate_timer(g_ge_gpu_accumulate_ns);\n                    ge_gpu_backend_accumulate_hardware_triangles(\n                        effective_draw, hw, std::span<const GeGpuVertex>(decoded_vertices.data(), decode_count), {});")
    driver76_replace(${code} "                : std::span<const GeGpuVertex>(decoded_vertices);"
        "                : std::span<const GeGpuVertex>(decoded_vertices.data(), decode_count);")
    set(anchor "        } else {\n            for (std::size_t i = 0u; i < decode_count; ++i) {\n                if (!decode_one(i, error)) return false;\n            }\n        }")
    driver76_replace(${code} "${anchor}" [=[        } else if (!decode_city_batch_fast()) {
            for (std::size_t i = 0u; i < decode_count; ++i) {
                if (!decode_one(i, error)) return false;
            }
        }]=])

    # Skip the per-vertex finalize_vertex copy/unpack/repack pass on the normal
    # DX12 path (make_upload_vertex only consumes position, rgba, uv, fog, q).
    set(fin_anchor "        if (!flat_shading) {\n            for (GeGpuVertex &vertex : decoded_vertices)\n                vertex = finalize_vertex(vertex);")
    driver76_replace(${code} "${fin_anchor}" [=[        if (!flat_shading) {
            if (gpu_force_white_vertex_colors_enabled() ||
                gpu_geometry_debug_colors_enabled() ||
                (effective_draw.texture_enabled && !sampled_texture_ready)) {
                for (std::size_t di = 0u; di < decode_count; ++di)
                    decoded_vertices[di] = finalize_vertex(decoded_vertices[di]);
            }]=])

    # Reuse the renderer's exact byte rounding helper for vertex lighting.
    driver76_replace(${code}
        "return static_cast<std::uint8_t>(std::clamp(std::lround(value * 255.0f), 0l, 255l));"
        "return round_clamp_to_byte(value * 255.0f);")
    set(${code} "${${code}}" PARENT_SCOPE)
endfunction()
