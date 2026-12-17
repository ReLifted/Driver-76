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
        CONTENT "#include \"${strip_header}\"\nnamespace vcs { void d76_bump_clut_cache_generation(bool allow_cache) noexcept; }\n${decl}" @ONLY)

    # Include SSE2 intrinsics on x86/x64 for 4-wide SIMD vertex decode + rsqrt in ge_city_vertices.inl
    driver76_replace(${code} "#include <cmath>"
        "#include <cmath>\n#if defined(__SSE2__) || defined(_M_X64) || (defined(_M_IX86_FP) && _M_IX86_FP >= 2)\n#include <emmintrin.h>\n#elif defined(__SSE__) || defined(_M_IX86)\n#include <xmmintrin.h>\n#endif")

    # Admit morphed meshes (e.g. Driver '76 0x000400B1) onto the DX12 hardware
    # transform path by blending morph target normals in decode_model_vertex_for_gpu.
    driver76_replace(${code}
        "    if (model_normal_needed && layout.normal_type != 0u)\n        model_normal = read_vector3(memory, address + layout.normal_offset,\n                                    layout.normal_type);"
        "    if (model_normal_needed && layout.normal_type != 0u) {\n        if (layout.morph_count == 1u) {\n            model_normal = read_vector3(memory, address + layout.normal_offset,\n                                        layout.normal_type);\n        } else {\n            model_normal = {};\n            for (std::uint32_t morph = 0u; morph < layout.morph_count; ++morph) {\n                model_normal += read_vector3(\n                    memory, address + morph * layout.one_size + layout.normal_offset,\n                    layout.normal_type) * transform.morph_weights[morph];\n            }\n        }\n    }")
    driver76_replace(${code}
        "    const bool hw_lighting_on_cpu = lighting_on && hw_lit_enabled &&\n        layout.morph_count == 1u;"
        "    const bool hw_lighting_on_cpu = lighting_on && hw_lit_enabled;")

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
                const std::uint32_t clut_addr = gpu_draw.clut_address + offset_bytes;
                struct D76ClutEntry {
                    std::uint64_t gen{};
                    std::uint32_t addr{};
                    std::uint32_t bytes{};
                    std::uint32_t checksum{};
                };
                static thread_local std::array<D76ClutEntry, 128u> d76_clut_cache{};
                const std::uint64_t cur_gen = d76_clut_cache_gen_value();
                const std::size_t slot_idx = ((clut_addr >> 4u) ^ (clut_addr >> 11u) ^ clut_bytes) & 127u;
                D76ClutEntry &slot = d76_clut_cache[slot_idx];
                if (cur_gen != 0u && slot.gen == cur_gen && slot.addr == clut_addr && slot.bytes == clut_bytes) {
                    gpu_draw.clut_checksum = slot.checksum;
                } else if (const std::uint8_t *clut = memory.raw_pointer(clut_addr, clut_bytes)) {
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
                    if (cur_gen != 0u) {
                        slot.gen = cur_gen;
                        slot.addr = clut_addr;
                        slot.bytes = clut_bytes;
                        slot.checksum = checksum;
                    }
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

    driver76_replace(${code} "namespace vcs {"
        "namespace vcs {\nnamespace {\nstd::atomic<std::uint64_t> g_d76_clut_cache_gen{0u};\ninline std::uint64_t d76_clut_cache_gen_value() noexcept { return g_d76_clut_cache_gen.load(std::memory_order_relaxed); }\n} // namespace\nvoid d76_bump_clut_cache_generation(bool allow_cache) noexcept {\n    if (!allow_cache) { g_d76_clut_cache_gen.store(0u, std::memory_order_relaxed); return; }\n    std::uint64_t next = g_d76_clut_cache_gen.load(std::memory_order_relaxed) + 1u;\n    if (next == 0u) next = 1u;\n    g_d76_clut_cache_gen.store(next, std::memory_order_relaxed);\n}")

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
    set(anchor "        const std::size_t triangle_count = primitive == 3u ? count / 3u\n            : (count > 2u ? count - 2u : 0u);\n        triangle_indices.reserve(triangle_count * 3u);\n        if (flat_shading) submitted_vertices.reserve(triangle_count * 3u);\n        if (primitive == 3u) {\n            for (std::size_t i = 0u; i + 2u < count; i += 3u)\n                emit_triangle(occurrence_index(i), occurrence_index(i + 1u),\n                              occurrence_index(i + 2u));\n        } else if (primitive == 4u) {\n            for (std::size_t i = 0u; i + 2u < count; ++i) {\n                if ((i & 1u) == 0u)\n                    emit_triangle(occurrence_index(i), occurrence_index(i + 1u),\n                                  occurrence_index(i + 2u));\n                else\n                    emit_triangle(occurrence_index(i + 1u), occurrence_index(i),\n                                  occurrence_index(i + 2u));\n            }\n        } else {\n            for (std::size_t i = 1u; i + 1u < count; ++i)\n                emit_triangle(occurrence_index(0u), occurrence_index(i),\n                              occurrence_index(i + 1u));\n        }")
    driver76_replace(${code} "${anchor}" [=[        if (!flat_shading && strips.merged) {
            const std::size_t tri_n = strips.triangle_count();
            triangle_indices.resize(tri_n * 3u);
            strips.write_triangles(triangle_indices.data());
            if (collect_diagnostic_stats) stats.triangles += tri_n;
        } else if (!flat_shading && !indexed && primitive == 4u && count > 2u) {
            const std::size_t tri_n = count - 2u;
            triangle_indices.resize(tri_n * 3u);
            std::uint32_t *dst = triangle_indices.data();
            for (std::uint32_t i = 0u; i < static_cast<std::uint32_t>(tri_n); ++i) {
                dst[0] = i + (i & 1u);
                dst[1] = i + 1u - (i & 1u);
                dst[2] = i + 2u;
                dst += 3;
            }
            if (collect_diagnostic_stats) stats.triangles += tri_n;
        } else {
        const std::size_t triangle_count = primitive == 3u ? count / 3u
            : (count > 2u ? count - 2u : 0u);
        triangle_indices.reserve(triangle_count * 3u);
        if (flat_shading) submitted_vertices.reserve(triangle_count * 3u);
        if (primitive == 3u) {
            for (std::size_t i = 0u; i + 2u < count; i += 3u)
                emit_triangle(occurrence_index(i), occurrence_index(i + 1u),
                              occurrence_index(i + 2u));
        } else if (strips.merged) {
            strips.triangles(emit_triangle);
        } else if (primitive == 4u) {
            for (std::size_t i = 0u; i + 2u < count; ++i) {
                if ((i & 1u) == 0u)
                    emit_triangle(occurrence_index(i), occurrence_index(i + 1u),
                                  occurrence_index(i + 2u));
                else
                    emit_triangle(occurrence_index(i + 1u), occurrence_index(i),
                                  occurrence_index(i + 2u));
            }
        } else {
            for (std::size_t i = 1u; i + 1u < count; ++i)
                emit_triangle(occurrence_index(0u), occurrence_index(i),
                              occurrence_index(i + 1u));
        }
        }]=])

    set(city "${CMAKE_CURRENT_FUNCTION_LIST_DIR}/../src/ge_city_vertices.inl")
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${city}")
    file(READ "${city}" decode)
    set(anchor "const auto decode_one = [&](std::size_t i, std::string &decode_error) -> bool {")
    driver76_replace(${code} "${anchor}"
        "${decode}\n        ${anchor}\n            if (city_vertices) { decode_city_vertex(i); return true; }")

    # Roughly 2,500 visibility tests per city frame. Pre-multiply MVP with SSE2,
    # test all clip planes via a 6-bit mask, and early-exit as soon as visibility
    # is proven (outside_mask == 0).
    set(bbox_loop_anchor [=[    const IndexStreamReader bbox_indices =
        make_index_reader(memory, index_address, layout.index_type, count);
    for (std::uint32_t element = 0u; element < count; ++element) {
        const std::uint32_t index = bbox_indices(element);
        Vertex vertex{};
        if (!decode_vertex(memory, vertex_address + index * layout.stride, layout,
                           commands, transform, vertex, error)) return false;]=])
    driver76_replace(${code} "${bbox_loop_anchor}" [=[    const bool bbox_fast = !layout.through && layout.morph_count == 1u && layout.weight_type == 0u && layout.position_type != 0u;
    const std::uint8_t *bbox_raw = (bbox_fast && layout.index_type == 0u)
        ? memory.raw_pointer(vertex_address, static_cast<std::size_t>(count) * layout.stride)
        : nullptr;
    if (bbox_raw != nullptr) {
        static thread_local std::array<float, 12> d76_bbox_cached_view{};
        static thread_local std::array<float, 16> d76_bbox_cached_proj{};
        static thread_local std::array<float, 16> d76_bbox_cached_vp{};
        static thread_local bool d76_bbox_vp_valid = false;
        if (!d76_bbox_vp_valid ||
            std::memcmp(d76_bbox_cached_view.data(), transform.view.data(), sizeof(d76_bbox_cached_view)) != 0 ||
            std::memcmp(d76_bbox_cached_proj.data(), transform.projection.data(), sizeof(d76_bbox_cached_proj)) != 0) {
            d76_bbox_cached_view = transform.view;
            d76_bbox_cached_proj = transform.projection;
            d76_bbox_cached_vp = multiply_mat4(transform.projection, affine_4x3_to_mat4(transform.view));
            d76_bbox_vp_valid = true;
        }
        const float *const vp = d76_bbox_cached_vp.data();
        const float *const w = transform.world.data();
        const float pos_scale = layout.position_type == 2u ? (1.0f / 32768.0f)
            : (layout.position_type == 1u ? (1.0f / 128.0f) : 1.0f);
        std::uint32_t outside_mask = depth_clip_enabled ? 0x3Fu : 0x0Fu;
#if defined(_M_X64) || defined(__SSE2__)
        const __m128 vp0 = _mm_loadu_ps(vp + 0);
        const __m128 vp1 = _mm_loadu_ps(vp + 4);
        const __m128 vp2 = _mm_loadu_ps(vp + 8);
        const __m128 vp3 = _mm_loadu_ps(vp + 12);
        const __m128 c0 = _mm_add_ps(_mm_add_ps(
            _mm_mul_ps(vp0, _mm_set1_ps(w[0] * pos_scale)),
            _mm_mul_ps(vp1, _mm_set1_ps(w[1] * pos_scale))),
            _mm_mul_ps(vp2, _mm_set1_ps(w[2] * pos_scale)));
        const __m128 c1 = _mm_add_ps(_mm_add_ps(
            _mm_mul_ps(vp0, _mm_set1_ps(w[3] * pos_scale)),
            _mm_mul_ps(vp1, _mm_set1_ps(w[4] * pos_scale))),
            _mm_mul_ps(vp2, _mm_set1_ps(w[5] * pos_scale)));
        const __m128 c2 = _mm_add_ps(_mm_add_ps(
            _mm_mul_ps(vp0, _mm_set1_ps(w[6] * pos_scale)),
            _mm_mul_ps(vp1, _mm_set1_ps(w[7] * pos_scale))),
            _mm_mul_ps(vp2, _mm_set1_ps(w[8] * pos_scale)));
        const __m128 c3 = _mm_add_ps(_mm_add_ps(
            _mm_mul_ps(vp0, _mm_set1_ps(w[9])),
            _mm_mul_ps(vp1, _mm_set1_ps(w[10]))),
            _mm_add_ps(_mm_mul_ps(vp2, _mm_set1_ps(w[11])), vp3));
        const std::uint8_t *p = bbox_raw + layout.position_offset;
        const std::size_t stride = layout.stride;
        for (std::uint32_t element = 0u; element < count; ++element, p += stride) {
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
            const __m128 clip = _mm_add_ps(_mm_add_ps(
                _mm_mul_ps(c0, _mm_set1_ps(mx)),
                _mm_mul_ps(c1, _mm_set1_ps(my))),
                _mm_add_ps(_mm_mul_ps(c2, _mm_set1_ps(mz)), c3));
            alignas(16) float cv[4];
            _mm_store_ps(cv, clip);
            const float cx = cv[0], cy = cv[1], cz = cv[2], cw = cv[3];
            std::uint32_t out = 0u;
            if (!(cx + cw >= 0.0f)) out |= 1u;
            if (!(cw - cx >= 0.0f)) out |= 2u;
            if (!(cy + cw >= 0.0f)) out |= 4u;
            if (!(cw - cy >= 0.0f)) out |= 8u;
            if (depth_clip_enabled) {
                if (!(cz + cw >= 0.0f)) out |= 16u;
                if (!(cw - cz >= 0.0f)) out |= 32u;
            }
            outside_mask &= out;
            if (outside_mask == 0u) {
                result.visible = true;
                return true;
            }
        }
#else
        std::array<float, 16> bbox_mvp{};
        for (int c = 0; c < 3; ++c) {
            const float wx = w[c * 3 + 0] * pos_scale;
            const float wy = w[c * 3 + 1] * pos_scale;
            const float wz = w[c * 3 + 2] * pos_scale;
            bbox_mvp[c * 4 + 0] = vp[0] * wx + vp[4] * wy + vp[8] * wz;
            bbox_mvp[c * 4 + 1] = vp[1] * wx + vp[5] * wy + vp[9] * wz;
            bbox_mvp[c * 4 + 2] = vp[2] * wx + vp[6] * wy + vp[10] * wz;
            bbox_mvp[c * 4 + 3] = vp[3] * wx + vp[7] * wy + vp[11] * wz;
        }
        const float tx = w[9], ty = w[10], tz = w[11];
        bbox_mvp[12] = vp[0] * tx + vp[4] * ty + vp[8] * tz + vp[12];
        bbox_mvp[13] = vp[1] * tx + vp[5] * ty + vp[9] * tz + vp[13];
        bbox_mvp[14] = vp[2] * tx + vp[6] * ty + vp[10] * tz + vp[14];
        bbox_mvp[15] = vp[3] * tx + vp[7] * ty + vp[11] * tz + vp[15];
        const std::uint8_t *p = bbox_raw + layout.position_offset;
        const std::size_t stride = layout.stride;
        for (std::uint32_t element = 0u; element < count; ++element, p += stride) {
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
            const float cx = bbox_mvp[0] * mx + bbox_mvp[4] * my + bbox_mvp[8] * mz + bbox_mvp[12];
            const float cy = bbox_mvp[1] * mx + bbox_mvp[5] * my + bbox_mvp[9] * mz + bbox_mvp[13];
            const float cz = bbox_mvp[2] * mx + bbox_mvp[6] * my + bbox_mvp[10] * mz + bbox_mvp[14];
            const float cw = bbox_mvp[3] * mx + bbox_mvp[7] * my + bbox_mvp[11] * mz + bbox_mvp[15];
            std::uint32_t out = 0u;
            if (!(cx + cw >= 0.0f)) out |= 1u;
            if (!(cw - cx >= 0.0f)) out |= 2u;
            if (!(cy + cw >= 0.0f)) out |= 4u;
            if (!(cw - cy >= 0.0f)) out |= 8u;
            if (depth_clip_enabled) {
                if (!(cz + cw >= 0.0f)) out |= 16u;
                if (!(cw - cz >= 0.0f)) out |= 32u;
            }
            outside_mask &= out;
            if (outside_mask == 0u) {
                result.visible = true;
                return true;
            }
        }
#endif
        result.visible = (outside_mask == 0u);
        return true;
    }
    const IndexStreamReader bbox_indices =
        make_index_reader(memory, index_address, layout.index_type, count);
    for (std::uint32_t element = 0u; element < count; ++element) {
        const std::uint32_t index = bbox_indices(element);
        Vertex vertex{};
        if (bbox_fast && memory.contains(vertex_address + index * layout.stride, layout.stride)) {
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
