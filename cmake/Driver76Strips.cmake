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
        std::uint32_t element = 0u;
        // Phase 2: 4-wide SSE2 BBOX culling (2 iterations for an 8-corner PSP BBOX).
        if (count >= 4u) {
            __m128 r0 = c0, r1 = c1, r2 = c2, r3 = c3;
            _MM_TRANSPOSE4_PS(r0, r1, r2, r3);
            const __m128 m00 = _mm_shuffle_ps(r0, r0, _MM_SHUFFLE(0, 0, 0, 0));
            const __m128 m01 = _mm_shuffle_ps(r0, r0, _MM_SHUFFLE(1, 1, 1, 1));
            const __m128 m02 = _mm_shuffle_ps(r0, r0, _MM_SHUFFLE(2, 2, 2, 2));
            const __m128 m03 = _mm_shuffle_ps(r0, r0, _MM_SHUFFLE(3, 3, 3, 3));
            const __m128 m10 = _mm_shuffle_ps(r1, r1, _MM_SHUFFLE(0, 0, 0, 0));
            const __m128 m11 = _mm_shuffle_ps(r1, r1, _MM_SHUFFLE(1, 1, 1, 1));
            const __m128 m12 = _mm_shuffle_ps(r1, r1, _MM_SHUFFLE(2, 2, 2, 2));
            const __m128 m13 = _mm_shuffle_ps(r1, r1, _MM_SHUFFLE(3, 3, 3, 3));
            const __m128 m20 = _mm_shuffle_ps(r2, r2, _MM_SHUFFLE(0, 0, 0, 0));
            const __m128 m21 = _mm_shuffle_ps(r2, r2, _MM_SHUFFLE(1, 1, 1, 1));
            const __m128 m22 = _mm_shuffle_ps(r2, r2, _MM_SHUFFLE(2, 2, 2, 2));
            const __m128 m23 = _mm_shuffle_ps(r2, r2, _MM_SHUFFLE(3, 3, 3, 3));
            const __m128 m30 = _mm_shuffle_ps(r3, r3, _MM_SHUFFLE(0, 0, 0, 0));
            const __m128 m31 = _mm_shuffle_ps(r3, r3, _MM_SHUFFLE(1, 1, 1, 1));
            const __m128 m32 = _mm_shuffle_ps(r3, r3, _MM_SHUFFLE(2, 2, 2, 2));
            const __m128 m33 = _mm_shuffle_ps(r3, r3, _MM_SHUFFLE(3, 3, 3, 3));
            const __m128 vzero = _mm_setzero_ps();
            for (; element + 4u <= count; element += 4u, p += stride * 4u) {
                const std::uint8_t *q0 = p, *q1 = p + stride, *q2 = p + stride * 2u, *q3 = p + stride * 3u;
                __m128 vx, vy, vz;
                if (layout.position_type == 2u) {
                    std::int16_t a0[3], a1[3], a2[3], a3[3];
                    std::memcpy(a0, q0, 6u); std::memcpy(a1, q1, 6u);
                    std::memcpy(a2, q2, 6u); std::memcpy(a3, q3, 6u);
                    vx = _mm_cvtepi32_ps(_mm_set_epi32(a3[0], a2[0], a1[0], a0[0]));
                    vy = _mm_cvtepi32_ps(_mm_set_epi32(a3[1], a2[1], a1[1], a0[1]));
                    vz = _mm_cvtepi32_ps(_mm_set_epi32(a3[2], a2[2], a1[2], a0[2]));
                } else if (layout.position_type == 1u) {
                    vx = _mm_cvtepi32_ps(_mm_set_epi32(static_cast<std::int8_t>(q3[0]), static_cast<std::int8_t>(q2[0]),
                                                       static_cast<std::int8_t>(q1[0]), static_cast<std::int8_t>(q0[0])));
                    vy = _mm_cvtepi32_ps(_mm_set_epi32(static_cast<std::int8_t>(q3[1]), static_cast<std::int8_t>(q2[1]),
                                                       static_cast<std::int8_t>(q1[1]), static_cast<std::int8_t>(q0[1])));
                    vz = _mm_cvtepi32_ps(_mm_set_epi32(static_cast<std::int8_t>(q3[2]), static_cast<std::int8_t>(q2[2]),
                                                       static_cast<std::int8_t>(q1[2]), static_cast<std::int8_t>(q0[2])));
                } else {
                    float a0[3], a1[3], a2[3], a3[3];
                    std::memcpy(a0, q0, 12u); std::memcpy(a1, q1, 12u);
                    std::memcpy(a2, q2, 12u); std::memcpy(a3, q3, 12u);
                    vx = _mm_set_ps(a3[0], a2[0], a1[0], a0[0]);
                    vy = _mm_set_ps(a3[1], a2[1], a1[1], a0[1]);
                    vz = _mm_set_ps(a3[2], a2[2], a1[2], a0[2]);
                }
                const __m128 cx = _mm_add_ps(_mm_add_ps(_mm_mul_ps(m00, vx), _mm_mul_ps(m01, vy)), _mm_add_ps(_mm_mul_ps(m02, vz), m03));
                const __m128 cy = _mm_add_ps(_mm_add_ps(_mm_mul_ps(m10, vx), _mm_mul_ps(m11, vy)), _mm_add_ps(_mm_mul_ps(m12, vz), m13));
                const __m128 cz = _mm_add_ps(_mm_add_ps(_mm_mul_ps(m20, vx), _mm_mul_ps(m21, vy)), _mm_add_ps(_mm_mul_ps(m22, vz), m23));
                const __m128 cw = _mm_add_ps(_mm_add_ps(_mm_mul_ps(m30, vx), _mm_mul_ps(m31, vy)), _mm_add_ps(_mm_mul_ps(m32, vz), m33));
                // Plane i is still "all outside" iff all 4 corners fail (dist >= 0) -> movemask(cmpge) == 0.
                if (_mm_movemask_ps(_mm_cmpge_ps(_mm_add_ps(cx, cw), vzero)) != 0) outside_mask &= ~1u;
                if (_mm_movemask_ps(_mm_cmpge_ps(_mm_sub_ps(cw, cx), vzero)) != 0) outside_mask &= ~2u;
                if (_mm_movemask_ps(_mm_cmpge_ps(_mm_add_ps(cy, cw), vzero)) != 0) outside_mask &= ~4u;
                if (_mm_movemask_ps(_mm_cmpge_ps(_mm_sub_ps(cw, cy), vzero)) != 0) outside_mask &= ~8u;
                if (depth_clip_enabled) {
                    if (_mm_movemask_ps(_mm_cmpge_ps(_mm_add_ps(cz, cw), vzero)) != 0) outside_mask &= ~16u;
                    if (_mm_movemask_ps(_mm_cmpge_ps(_mm_sub_ps(cw, cz), vzero)) != 0) outside_mask &= ~32u;
                }
                if (outside_mask == 0u) {
                    result.visible = true;
                    return true;
                }
            }
        }
        for (; element < count; ++element, p += stride) {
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
        std::uint32_t element = 0u;
        // Phase 2: 4-wide SSE2 BBOX culling (2 iterations for an 8-corner PSP BBOX).
        if (count >= 4u) {
            __m128 r0 = c0, r1 = c1, r2 = c2, r3 = c3;
            _MM_TRANSPOSE4_PS(r0, r1, r2, r3);
            const __m128 m00 = _mm_shuffle_ps(r0, r0, _MM_SHUFFLE(0, 0, 0, 0));
            const __m128 m01 = _mm_shuffle_ps(r0, r0, _MM_SHUFFLE(1, 1, 1, 1));
            const __m128 m02 = _mm_shuffle_ps(r0, r0, _MM_SHUFFLE(2, 2, 2, 2));
            const __m128 m03 = _mm_shuffle_ps(r0, r0, _MM_SHUFFLE(3, 3, 3, 3));
            const __m128 m10 = _mm_shuffle_ps(r1, r1, _MM_SHUFFLE(0, 0, 0, 0));
            const __m128 m11 = _mm_shuffle_ps(r1, r1, _MM_SHUFFLE(1, 1, 1, 1));
            const __m128 m12 = _mm_shuffle_ps(r1, r1, _MM_SHUFFLE(2, 2, 2, 2));
            const __m128 m13 = _mm_shuffle_ps(r1, r1, _MM_SHUFFLE(3, 3, 3, 3));
            const __m128 m20 = _mm_shuffle_ps(r2, r2, _MM_SHUFFLE(0, 0, 0, 0));
            const __m128 m21 = _mm_shuffle_ps(r2, r2, _MM_SHUFFLE(1, 1, 1, 1));
            const __m128 m22 = _mm_shuffle_ps(r2, r2, _MM_SHUFFLE(2, 2, 2, 2));
            const __m128 m23 = _mm_shuffle_ps(r2, r2, _MM_SHUFFLE(3, 3, 3, 3));
            const __m128 m30 = _mm_shuffle_ps(r3, r3, _MM_SHUFFLE(0, 0, 0, 0));
            const __m128 m31 = _mm_shuffle_ps(r3, r3, _MM_SHUFFLE(1, 1, 1, 1));
            const __m128 m32 = _mm_shuffle_ps(r3, r3, _MM_SHUFFLE(2, 2, 2, 2));
            const __m128 m33 = _mm_shuffle_ps(r3, r3, _MM_SHUFFLE(3, 3, 3, 3));
            const __m128 vzero = _mm_setzero_ps();
            for (; element + 4u <= count; element += 4u, p += stride * 4u) {
                const std::uint8_t *q0 = p, *q1 = p + stride, *q2 = p + stride * 2u, *q3 = p + stride * 3u;
                __m128 vx, vy, vz;
                if (layout.position_type == 2u) {
                    std::int16_t a0[3], a1[3], a2[3], a3[3];
                    std::memcpy(a0, q0, 6u); std::memcpy(a1, q1, 6u);
                    std::memcpy(a2, q2, 6u); std::memcpy(a3, q3, 6u);
                    vx = _mm_cvtepi32_ps(_mm_set_epi32(a3[0], a2[0], a1[0], a0[0]));
                    vy = _mm_cvtepi32_ps(_mm_set_epi32(a3[1], a2[1], a1[1], a0[1]));
                    vz = _mm_cvtepi32_ps(_mm_set_epi32(a3[2], a2[2], a1[2], a0[2]));
                } else if (layout.position_type == 1u) {
                    vx = _mm_cvtepi32_ps(_mm_set_epi32(static_cast<std::int8_t>(q3[0]), static_cast<std::int8_t>(q2[0]),
                                                       static_cast<std::int8_t>(q1[0]), static_cast<std::int8_t>(q0[0])));
                    vy = _mm_cvtepi32_ps(_mm_set_epi32(static_cast<std::int8_t>(q3[1]), static_cast<std::int8_t>(q2[1]),
                                                       static_cast<std::int8_t>(q1[1]), static_cast<std::int8_t>(q0[1])));
                    vz = _mm_cvtepi32_ps(_mm_set_epi32(static_cast<std::int8_t>(q3[2]), static_cast<std::int8_t>(q2[2]),
                                                       static_cast<std::int8_t>(q1[2]), static_cast<std::int8_t>(q0[2])));
                } else {
                    float a0[3], a1[3], a2[3], a3[3];
                    std::memcpy(a0, q0, 12u); std::memcpy(a1, q1, 12u);
                    std::memcpy(a2, q2, 12u); std::memcpy(a3, q3, 12u);
                    vx = _mm_set_ps(a3[0], a2[0], a1[0], a0[0]);
                    vy = _mm_set_ps(a3[1], a2[1], a1[1], a0[1]);
                    vz = _mm_set_ps(a3[2], a2[2], a1[2], a0[2]);
                }
                const __m128 cx = _mm_add_ps(_mm_add_ps(_mm_mul_ps(m00, vx), _mm_mul_ps(m01, vy)), _mm_add_ps(_mm_mul_ps(m02, vz), m03));
                const __m128 cy = _mm_add_ps(_mm_add_ps(_mm_mul_ps(m10, vx), _mm_mul_ps(m11, vy)), _mm_add_ps(_mm_mul_ps(m12, vz), m13));
                const __m128 cz = _mm_add_ps(_mm_add_ps(_mm_mul_ps(m20, vx), _mm_mul_ps(m21, vy)), _mm_add_ps(_mm_mul_ps(m22, vz), m23));
                const __m128 cw = _mm_add_ps(_mm_add_ps(_mm_mul_ps(m30, vx), _mm_mul_ps(m31, vy)), _mm_add_ps(_mm_mul_ps(m32, vz), m33));
                // Plane i is still "all outside" iff all 4 corners fail (dist >= 0) -> movemask(cmpge) == 0.
                if (_mm_movemask_ps(_mm_cmpge_ps(_mm_add_ps(cx, cw), vzero)) != 0) outside_mask &= ~1u;
                if (_mm_movemask_ps(_mm_cmpge_ps(_mm_sub_ps(cw, cx), vzero)) != 0) outside_mask &= ~2u;
                if (_mm_movemask_ps(_mm_cmpge_ps(_mm_add_ps(cy, cw), vzero)) != 0) outside_mask &= ~4u;
                if (_mm_movemask_ps(_mm_cmpge_ps(_mm_sub_ps(cw, cy), vzero)) != 0) outside_mask &= ~8u;
                if (depth_clip_enabled) {
                    if (_mm_movemask_ps(_mm_cmpge_ps(_mm_add_ps(cz, cw), vzero)) != 0) outside_mask &= ~16u;
                    if (_mm_movemask_ps(_mm_cmpge_ps(_mm_sub_ps(cw, cz), vzero)) != 0) outside_mask &= ~32u;
                }
                if (outside_mask == 0u) {
                    result.visible = true;
                    return true;
                }
            }
        }
        for (; element < count; ++element, p += stride) {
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

    # Phase 1 GE optimizations:
    # 1. Cache projection*view and viewport/fog/UV constants in build_gpu_hardware_transform()
    #    (eliminates ~1,500 redundant 4x4 matrix multiplies & ~10,000 decode_float24() per frame).
    set(bht_anchor [=[GeGpuHardwareTransform build_gpu_hardware_transform(
    const std::array<std::uint32_t, 256> &commands,
    const GeTransformState &transform,
    // Hybrid path for lit geometry: the CPU has already applied the world
    // matrix (lighting needs world-space position and normal, and porting the
    // whole PSP T&L into the vertex shader is a much larger and riskier change).
    // The vertices then arrive in world space, so the matrix the shader applies
    // must skip the world stage. Everything downstream -- view, projection,
    // viewport, clipping -- still runs on the GPU, which is where the 90.5% of
    // vertices rejected by the lighting gate were losing it.
    bool vertices_already_in_world_space = false,
    bool texture_coordinates_already_generated = false) noexcept {
    GeGpuHardwareTransform hw{};
    const auto world = vertices_already_in_world_space
        ? std::array<float, 16>{1.0f, 0.0f, 0.0f, 0.0f,
                                0.0f, 1.0f, 0.0f, 0.0f,
                                0.0f, 0.0f, 1.0f, 0.0f,
                                0.0f, 0.0f, 0.0f, 1.0f}
        : affine_4x3_to_mat4(transform.world);
    const auto view = affine_4x3_to_mat4(transform.view);
    const auto model_to_view = multiply_mat4(view, world);
    // No widescreen correction on this matrix: transform.projection was already
    // built by the guest with the configured aspect instead of 16/9, so the
    // frustum arrives widened. See the comment in decode_vertex().
    hw.model_to_clip = multiply_mat4(transform.projection, model_to_view);
    hw.model_to_view_z = {model_to_view[2], model_to_view[6],
                          model_to_view[10], model_to_view[14]};
    hw.viewport_scale_x = decode_float24(data24(commands[0x42u]));
    hw.viewport_scale_y = decode_float24(data24(commands[0x43u]));
    hw.viewport_scale_z = decode_float24(data24(commands[0x44u]));
    hw.viewport_center_x = decode_float24(data24(commands[0x45u]));
    hw.viewport_center_y = decode_float24(data24(commands[0x46u]));
    hw.viewport_center_z = decode_float24(data24(commands[0x47u]));
    hw.viewport_offset_x = static_cast<float>(data24(commands[0x4Cu]) & 0xFFFFu) / 16.0f;
    hw.viewport_offset_y = static_cast<float>(data24(commands[0x4Du]) & 0xFFFFu) / 16.0f;]=])
    driver76_replace(${code} "${bht_anchor}" [=[GeGpuHardwareTransform build_gpu_hardware_transform(
    const std::array<std::uint32_t, 256> &commands,
    const GeTransformState &transform,
    bool vertices_already_in_world_space = false,
    bool texture_coordinates_already_generated = false) noexcept {
    GeGpuHardwareTransform hw{};
    struct CachedCameraTransform {
        bool valid{};
        std::array<float, 12> view{};
        std::array<float, 16> projection{};
        std::array<float, 16> view_mat4{};
        std::array<float, 16> view_proj{};
        std::array<float, 4> view_z{};
        std::uint32_t vp_regs[8]{};
        float vp_scale_x{}, vp_scale_y{}, vp_scale_z{};
        float vp_center_x{}, vp_center_y{}, vp_center_z{};
        float vp_offset_x{}, vp_offset_y{};
    };
    static thread_local CachedCameraTransform cam_cache{};
    if (!cam_cache.valid ||
        std::memcmp(cam_cache.view.data(), transform.view.data(), sizeof(cam_cache.view)) != 0 ||
        std::memcmp(cam_cache.projection.data(), transform.projection.data(), sizeof(cam_cache.projection)) != 0) {
        cam_cache.view = transform.view;
        cam_cache.projection = transform.projection;
        cam_cache.view_mat4 = affine_4x3_to_mat4(transform.view);
        cam_cache.view_proj = multiply_mat4(transform.projection, cam_cache.view_mat4);
        cam_cache.view_z = {cam_cache.view_mat4[2], cam_cache.view_mat4[6],
                            cam_cache.view_mat4[10], cam_cache.view_mat4[14]};
        cam_cache.vp_regs[0] = ~commands[0x42u];
        cam_cache.valid = true;
    }
    if (vertices_already_in_world_space) {
        hw.model_to_clip = cam_cache.view_proj;
        hw.model_to_view_z = cam_cache.view_z;
    } else {
        const auto world = affine_4x3_to_mat4(transform.world);
        hw.model_to_clip = multiply_mat4(cam_cache.view_proj, world);
        const float vz0 = cam_cache.view_z[0], vz1 = cam_cache.view_z[1],
                    vz2 = cam_cache.view_z[2], vz3 = cam_cache.view_z[3];
        hw.model_to_view_z = {
            vz0 * world[0]  + vz1 * world[1]  + vz2 * world[2],
            vz0 * world[4]  + vz1 * world[5]  + vz2 * world[6],
            vz0 * world[8]  + vz1 * world[9]  + vz2 * world[10],
            vz0 * world[12] + vz1 * world[13] + vz2 * world[14] + vz3};
    }
    if (cam_cache.vp_regs[0] != commands[0x42u] || cam_cache.vp_regs[1] != commands[0x43u] ||
        cam_cache.vp_regs[2] != commands[0x44u] || cam_cache.vp_regs[3] != commands[0x45u] ||
        cam_cache.vp_regs[4] != commands[0x46u] || cam_cache.vp_regs[5] != commands[0x47u] ||
        cam_cache.vp_regs[6] != commands[0x4Cu] || cam_cache.vp_regs[7] != commands[0x4Du]) {
        cam_cache.vp_regs[0] = commands[0x42u]; cam_cache.vp_regs[1] = commands[0x43u];
        cam_cache.vp_regs[2] = commands[0x44u]; cam_cache.vp_regs[3] = commands[0x45u];
        cam_cache.vp_regs[4] = commands[0x46u]; cam_cache.vp_regs[5] = commands[0x47u];
        cam_cache.vp_regs[6] = commands[0x4Cu]; cam_cache.vp_regs[7] = commands[0x4Du];
        cam_cache.vp_scale_x = decode_float24(data24(commands[0x42u]));
        cam_cache.vp_scale_y = decode_float24(data24(commands[0x43u]));
        cam_cache.vp_scale_z = decode_float24(data24(commands[0x44u]));
        cam_cache.vp_center_x = decode_float24(data24(commands[0x45u]));
        cam_cache.vp_center_y = decode_float24(data24(commands[0x46u]));
        cam_cache.vp_center_z = decode_float24(data24(commands[0x47u]));
        cam_cache.vp_offset_x = static_cast<float>(data24(commands[0x4Cu]) & 0xFFFFu) / 16.0f;
        cam_cache.vp_offset_y = static_cast<float>(data24(commands[0x4Du]) & 0xFFFFu) / 16.0f;
    }
    hw.viewport_scale_x = cam_cache.vp_scale_x;
    hw.viewport_scale_y = cam_cache.vp_scale_y;
    hw.viewport_scale_z = cam_cache.vp_scale_z;
    hw.viewport_center_x = cam_cache.vp_center_x;
    hw.viewport_center_y = cam_cache.vp_center_y;
    hw.viewport_center_z = cam_cache.vp_center_z;
    hw.viewport_offset_x = cam_cache.vp_offset_x;
    hw.viewport_offset_y = cam_cache.vp_offset_y;]=])

    # 2. Fast T8 (format 5) & RGBA8888 (format 3) texture decoders + hoist swizzle row math in T4.
    set(t4_anchor [=[    std::array<Color, 16> t4_palette{};
    std::array<std::uint32_t, 16> t4_palette_rgba{};
    const bool fast_t4 = texture.format == 4u && texture.pixels != nullptr;
    if (fast_t4) {
        for (std::uint32_t i = 0; i < t4_palette.size(); ++i) {
            t4_palette[i] = read_clut_fast(memory, texture, i);
            const Color c = t4_palette[i];
            std::uint32_t packed = static_cast<std::uint32_t>(c.r) |
                (static_cast<std::uint32_t>(c.g) << 8u) |
                (static_cast<std::uint32_t>(c.b) << 16u) |
                (static_cast<std::uint32_t>(c.a) << 24u);
            if constexpr (std::endian::native == std::endian::big)
                packed = ((packed & 0x000000FFu) << 24u) | ((packed & 0x0000FF00u) << 8u) |
                         ((packed & 0x00FF0000u) >> 8u) | ((packed & 0xFF000000u) >> 24u);
            t4_palette_rgba[i] = packed;
        }
    }

    auto decode_rows = [&](std::uint32_t first_row, std::uint32_t last_row) {
        if (fast_t4) {
            const std::uint32_t row_bytes = (texture.buffer_width + 1u) >> 1u;
            const std::uint32_t blocks_per_row = (row_bytes + 15u) >> 4u;
            for (std::uint32_t y = first_row; y <= last_row; ++y) {
                std::byte *dst = rgba8.data() +
                    static_cast<std::size_t>(y) * texture.width * 4u;
                const auto source_offset = [&](std::uint32_t byte_x) noexcept {
                    if (!texture.swizzled)
                        return static_cast<std::size_t>(y) * row_bytes + byte_x;
                    return static_cast<std::size_t>(
                        (((y >> 3u) * blocks_per_row + (byte_x >> 4u)) << 7u) +
                        ((y & 7u) << 4u) + (byte_x & 15u));
                };
                for (std::uint32_t x = 0u; x < texture.width; x += 2u) {
                    const std::uint8_t packed = texture.pixels[source_offset(x >> 1u)];
                    const std::uint32_t lo = t4_palette_rgba[packed & 0x0Fu];
                    std::memcpy(dst, &lo, sizeof(lo));
                    dst += 4;
                    if (x + 1u < texture.width) {
                        const std::uint32_t hi = t4_palette_rgba[packed >> 4u];
                        std::memcpy(dst, &hi, sizeof(hi));
                        dst += 4;
                    }
                }
            }
            return;
        }]=])
    driver76_replace(${code} "${t4_anchor}" [=[    std::array<std::uint32_t, 16> t4_palette_rgba{};
    std::array<std::uint32_t, 256> t8_palette_rgba{};
    const bool fast_t4 = texture.format == 4u && texture.pixels != nullptr;
    const bool fast_t8 = texture.format == 5u && texture.pixels != nullptr;
    const bool fast_rgba32 = texture.format == 3u && texture.pixels != nullptr;
    const auto pack_le_rgba = [](const Color &c) noexcept -> std::uint32_t {
        std::uint32_t packed = static_cast<std::uint32_t>(c.r) |
            (static_cast<std::uint32_t>(c.g) << 8u) |
            (static_cast<std::uint32_t>(c.b) << 16u) |
            (static_cast<std::uint32_t>(c.a) << 24u);
        if constexpr (std::endian::native == std::endian::big)
            packed = ((packed & 0x000000FFu) << 24u) | ((packed & 0x0000FF00u) << 8u) |
                     ((packed & 0x00FF0000u) >> 8u) | ((packed & 0xFF000000u) >> 24u);
        return packed;
    };
    if (fast_t4) {
        for (std::uint32_t i = 0u; i < 16u; ++i)
            t4_palette_rgba[i] = pack_le_rgba(read_clut_fast(memory, texture, i));
    } else if (fast_t8) {
        for (std::uint32_t i = 0u; i < 256u; ++i)
            t8_palette_rgba[i] = pack_le_rgba(read_clut_fast(memory, texture, i));
    }

    auto decode_rows = [&](std::uint32_t first_row, std::uint32_t last_row) {
        if (fast_t4) {
            const std::uint32_t row_bytes = (texture.buffer_width + 1u) >> 1u;
            const std::uint32_t blocks_per_row = (row_bytes + 15u) >> 4u;
            const std::uint32_t w_bytes = texture.width >> 1u;
            const bool odd_w = (texture.width & 1u) != 0u;
            for (std::uint32_t y = first_row; y <= last_row; ++y) {
                std::byte *dst = rgba8.data() + static_cast<std::size_t>(y) * texture.width * 4u;
                if (!texture.swizzled) {
                    const std::uint8_t *src = texture.pixels + static_cast<std::size_t>(y) * row_bytes;
                    for (std::uint32_t bx = 0u; bx < w_bytes; ++bx) {
                        const std::uint8_t packed = src[bx];
                        const std::uint32_t lo = t4_palette_rgba[packed & 0x0Fu];
                        const std::uint32_t hi = t4_palette_rgba[packed >> 4u];
                        std::memcpy(dst, &lo, 4u);
                        std::memcpy(dst + 4, &hi, 4u);
                        dst += 8;
                    }
                    if (odd_w) {
                        const std::uint32_t lo = t4_palette_rgba[src[w_bytes] & 0x0Fu];
                        std::memcpy(dst, &lo, 4u);
                    }
                } else {
                    const std::size_t row_block_base = (static_cast<std::size_t>(y >> 3u) * blocks_per_row) << 7u;
                    const std::size_t in_block_y = static_cast<std::size_t>(y & 7u) << 4u;
                    std::uint32_t bx = 0u;
                    while (bx < w_bytes) {
                        const std::uint32_t chunk = std::min<std::uint32_t>(16u - (bx & 15u), w_bytes - bx);
                        const std::uint8_t *src = texture.pixels + row_block_base +
                            (static_cast<std::size_t>(bx >> 4u) << 7u) + in_block_y + (bx & 15u);
                        for (std::uint32_t k = 0u; k < chunk; ++k) {
                            const std::uint8_t packed = src[k];
                            const std::uint32_t lo = t4_palette_rgba[packed & 0x0Fu];
                            const std::uint32_t hi = t4_palette_rgba[packed >> 4u];
                            std::memcpy(dst, &lo, 4u);
                            std::memcpy(dst + 4, &hi, 4u);
                            dst += 8;
                        }
                        bx += chunk;
                    }
                    if (odd_w) {
                        const std::size_t off = row_block_base + (static_cast<std::size_t>(w_bytes >> 4u) << 7u) +
                            in_block_y + (w_bytes & 15u);
                        const std::uint32_t lo = t4_palette_rgba[texture.pixels[off] & 0x0Fu];
                        std::memcpy(dst, &lo, 4u);
                    }
                }
            }
            return;
        }
        if (fast_t8) {
            const std::uint32_t row_bytes = texture.buffer_width;
            const std::uint32_t blocks_per_row = (row_bytes + 15u) >> 4u;
            for (std::uint32_t y = first_row; y <= last_row; ++y) {
                std::byte *dst = rgba8.data() + static_cast<std::size_t>(y) * texture.width * 4u;
                if (!texture.swizzled) {
                    const std::uint8_t *src = texture.pixels + static_cast<std::size_t>(y) * row_bytes;
                    for (std::uint32_t x = 0u; x < texture.width; ++x) {
                        const std::uint32_t px = t8_palette_rgba[src[x]];
                        std::memcpy(dst, &px, 4u);
                        dst += 4;
                    }
                } else {
                    const std::size_t row_block_base = (static_cast<std::size_t>(y >> 3u) * blocks_per_row) << 7u;
                    const std::size_t in_block_y = static_cast<std::size_t>(y & 7u) << 4u;
                    std::uint32_t x = 0u;
                    while (x < texture.width) {
                        const std::uint32_t chunk = std::min<std::uint32_t>(16u - (x & 15u), texture.width - x);
                        const std::uint8_t *src = texture.pixels + row_block_base +
                            (static_cast<std::size_t>(x >> 4u) << 7u) + in_block_y + (x & 15u);
                        for (std::uint32_t k = 0u; k < chunk; ++k) {
                            const std::uint32_t px = t8_palette_rgba[src[k]];
                            std::memcpy(dst, &px, 4u);
                            dst += 4;
                        }
                        x += chunk;
                    }
                }
            }
            return;
        }
        if (fast_rgba32) {
            const std::uint32_t row_bytes = texture.buffer_width * 4u;
            const std::uint32_t blocks_per_row = (row_bytes + 15u) >> 4u;
            const std::uint32_t copy_bytes = texture.width * 4u;
            for (std::uint32_t y = first_row; y <= last_row; ++y) {
                std::byte *dst = rgba8.data() + static_cast<std::size_t>(y) * copy_bytes;
                if (!texture.swizzled) {
                    std::memcpy(dst, texture.pixels + static_cast<std::size_t>(y) * row_bytes, copy_bytes);
                } else {
                    const std::size_t row_block_base = (static_cast<std::size_t>(y >> 3u) * blocks_per_row) << 7u;
                    const std::size_t in_block_y = static_cast<std::size_t>(y & 7u) << 4u;
                    std::uint32_t bx = 0u;
                    while (bx < copy_bytes) {
                        const std::uint32_t chunk = std::min<std::uint32_t>(16u - (bx & 15u), copy_bytes - bx);
                        const std::uint8_t *src = texture.pixels + row_block_base +
                            (static_cast<std::size_t>(bx >> 4u) << 7u) + in_block_y + (bx & 15u);
                        std::memcpy(dst + bx, src, chunk);
                        bx += chunk;
                    }
                }
            }
            return;
        }]=])

    # 3. Decode only active mip levels (1 when mipmapping is disabled) instead of all 8 every draw state change.
    set(mip8_anchor "            gpu_draw.texture_selected_level=selected_texture_level(commands);\n            for(std::uint32_t level=0;level<8;++level){gpu_draw.texture_level_addresses[level]=texture_address(commands,level);gpu_draw.texture_level_buffer_widths[level]=std::max<std::uint32_t>(1u,data24(commands[0xA8u+level])&0x7FFu);const auto sz=data24(commands[0xB8u+level]);gpu_draw.texture_level_widths[level]=1u<<(sz&0xFu);gpu_draw.texture_level_heights[level]=1u<<((sz>>8u)&0xFu);}\n            gpu_draw.texture_address=gpu_draw.texture_level_addresses[0];gpu_draw.texture_buffer_width=gpu_draw.texture_level_buffer_widths[0];gpu_draw.texture_width=gpu_draw.texture_level_widths[0];gpu_draw.texture_height=gpu_draw.texture_level_heights[0];")
    driver76_replace(${code} "${mip8_anchor}" [=[            gpu_draw.texture_selected_level = selected_texture_level(commands);
            const std::uint32_t d76_tex_mode_pre = data24(commands[0xC2u]);
            const std::uint32_t d76_tex_filt_pre = data24(commands[0xC6u]);
            const std::uint32_t d76_mip_count = (d76_tex_filt_pre & 4u) != 0u
                ? std::min<std::uint32_t>(8u, ((d76_tex_mode_pre >> 16u) & 7u) + 1u) : 1u;
            for (std::uint32_t level = 0u; level < d76_mip_count; ++level) {
                gpu_draw.texture_level_addresses[level] = texture_address(commands, level);
                gpu_draw.texture_level_buffer_widths[level] = std::max<std::uint32_t>(1u, data24(commands[0xA8u + level]) & 0x7FFu);
                const auto sz = data24(commands[0xB8u + level]);
                gpu_draw.texture_level_widths[level] = 1u << (sz & 0xFu);
                gpu_draw.texture_level_heights[level] = 1u << ((sz >> 8u) & 0xFu);
            }
            gpu_draw.texture_address = gpu_draw.texture_level_addresses[0];
            gpu_draw.texture_buffer_width = gpu_draw.texture_level_buffer_widths[0];
            gpu_draw.texture_width = gpu_draw.texture_level_widths[0];
            gpu_draw.texture_height = gpu_draw.texture_level_heights[0];]=])

    # 4. Skip GTA VCS Project2DFX per-draw camera observation (unused in Driver '76).
    driver76_replace(${code}
        "        if (!gpu_draw.through && !gpu_draw.clear_mode &&\n            primitive >= 3u && primitive <= 5u &&\n            !project2dfx_observe_camera_hot(gpu_draw, count, camera_state_revision)) {"
        "        if (false && !gpu_draw.through && !gpu_draw.clear_mode &&\n            primitive >= 3u && primitive <= 5u &&\n            !project2dfx_observe_camera_hot(gpu_draw, count, camera_state_revision)) {")

    # Phase 2: Direct GPU packed vertex submission for Driver '76's dominant 0x0121 (73.6%)
    # and 0x00A1 (11.9%) formats (85.5% of all NYC vertices!). Uploads raw 12B / 8B guest
    # bytes via single memcpy and computes world transform + directional lighting in the VS.
    set(d76_packed_anchor "        // Fallback for lit/skinned/morphed/sparse/debug draws and for any backend")
    driver76_replace(${code} "${d76_packed_anchor}" [=[        // Phase 2: Direct GPU packed vertex path for Driver '76's dominant 0x0121 (12B)
        // and 0x00A1 (8B) formats (unlit or 1 directional light with uniform-scaled orthogonal
        // world matrix). Overridable via DRIVER76_PACKED_GPU=0 for A/B verification.
        static const bool d76_packed_gpu_enabled = []() {
            const char *v = std::getenv("DRIVER76_PACKED_GPU");
            return v == nullptr || (*v != '\0' && std::strcmp(v, "0") != 0);
        }();
        const std::uint32_t d76_packed_mode =
            (layout.type == 0x000121u && layout.stride == 12u) ? 1u
            : ((layout.type == 0x0000A1u && layout.stride == 8u) ? 2u : 0u);
        if (d76_packed_gpu_enabled && d76_packed_mode != 0u &&
            contiguous_raw != nullptr && !flat_shading && uv_generation == 0u &&
            layout.morph_count == 1u && layout.weight_type == 0u &&
            !gpu_force_white_vertex_colors_enabled() && !gpu_geometry_debug_colors_enabled() &&
            (!effective_draw.texture_enabled || sampled_texture_ready)) {
            bool d76_gpu_ok = !cpu_lighting_effective;
            std::array<float, 4> d76_mul{0.0f, 0.0f, 0.0f, 0.0f};
            std::array<float, 4> d76_add{};
            if (!cpu_lighting_effective) {
                const Color mat = material_ambient_color(commands);
                d76_add = {static_cast<float>(mat.r) * (1.0f / 255.0f),
                           static_cast<float>(mat.g) * (1.0f / 255.0f),
                           static_cast<float>(mat.b) * (1.0f / 255.0f),
                           static_cast<float>(mat.a) * (1.0f / 255.0f)};
            } else if (prepared_lighting.enabled && prepared_lighting.material_update == 0u) {
                // Support up to 2 directional lights (no specular) + uniform-scaled orthogonal world 3x3.
                const PreparedLight *dir_lights[2]{nullptr, nullptr};
                std::uint32_t dir_count = 0u;
                bool light_ok = true;
                FloatColor base = prepared_lighting.emissive;
                const FloatColor base_amb = multiply(prepared_lighting.material_ambient, prepared_lighting.global_ambient);
                add_rgb(base, base_amb);
                const float base_a = static_cast<float>(round_clamp_to_byte(base_amb.a * 255.0f)) * (1.0f / 255.0f);
                for (const PreparedLight &light : prepared_lighting.lights) {
                    if (!light.enabled) continue;
                    if (light.type != 0u || light.computation > 1u) { light_ok = false; break; }
                    if (light.computation == 1u) {
                        const FloatColor sp = multiply(light.specular, prepared_lighting.material_specular, 1.0f);
                        if (sp.r != 0.0f || sp.g != 0.0f || sp.b != 0.0f) { light_ok = false; break; }
                    }
                    if (dir_count >= 2u) { light_ok = false; break; }
                    dir_lights[dir_count++] = &light;
                    add_rgb(base, multiply(light.ambient, prepared_lighting.material_ambient, 1.0f));
                }
                if (light_ok) {
                    const float nsign = (commands[0x51u] & 1u) != 0u ? -1.0f : 1.0f;
                    const float *w = transform.world.data();
                    const float c0x = w[0] * nsign, c0y = w[1] * nsign, c0z = w[2] * nsign;
                    const float c1x = w[3] * nsign, c1y = w[4] * nsign, c1z = w[5] * nsign;
                    const float c2x = w[6] * nsign, c2y = w[7] * nsign, c2z = w[8] * nsign;
                    const float l0 = c0x * c0x + c0y * c0y + c0z * c0z;
                    const float l1 = c1x * c1x + c1y * c1y + c1z * c1z;
                    const float l2 = c2x * c2x + c2y * c2y + c2z * c2z;
                    const float tol = l0 * 1.0e-3f;
                    const float d01 = c0x * c1x + c0y * c1y + c0z * c1z;
                    const float d02 = c0x * c2x + c0y * c2y + c0z * c2z;
                    const float d12 = c1x * c2x + c1y * c2y + c1z * c2z;
                    if (l0 > 1.0e-12f &&
                        std::fabs(l0 - l1) <= tol && std::fabs(l0 - l2) <= tol &&
                        std::fabs(d01) <= tol && std::fabs(d02) <= tol && std::fabs(d12) <= tol) {
                        const float inv_s = 1.0f / std::sqrt(l0);
                        float l0x = 0.0f, l0y = 0.0f, l0z = 0.0f;
                        float l1x = 0.0f, l1y = 0.0f, l1z = 0.0f;
                        FloatColor diff0{}, diff1{};
                        if (dir_count >= 1u) {
                            const float lx = dir_lights[0]->vector.x, ly = dir_lights[0]->vector.y, lz = dir_lights[0]->vector.z;
                            l0x = (c0x * lx + c0y * ly + c0z * lz) * inv_s;
                            l0y = (c1x * lx + c1y * ly + c1z * lz) * inv_s;
                            l0z = (c2x * lx + c2y * ly + c2z * lz) * inv_s;
                            diff0 = multiply(dir_lights[0]->diffuse, prepared_lighting.material_diffuse, 1.0f);
                        }
                        if (dir_count >= 2u) {
                            const float lx = dir_lights[1]->vector.x, ly = dir_lights[1]->vector.y, lz = dir_lights[1]->vector.z;
                            l1x = (c0x * lx + c0y * ly + c0z * lz) * inv_s;
                            l1y = (c1x * lx + c1y * ly + c1z * lz) * inv_s;
                            l1z = (c2x * lx + c2y * ly + c2z * lz) * inv_s;
                            diff1 = multiply(dir_lights[1]->diffuse, prepared_lighting.material_diffuse, 1.0f);
                        }
                        const auto f32_to_f16 = [](float v) noexcept -> std::uint16_t {
                            const std::uint32_t bits = std::bit_cast<std::uint32_t>(v);
                            const std::uint16_t sign = static_cast<std::uint16_t>((bits >> 16u) & 0x8000u);
                            const std::uint32_t abs_bits = bits & 0x7FFFFFFFu;
                            if (abs_bits < 0x38800000u) return sign;
                            if (abs_bits >= 0x477FE000u) return static_cast<std::uint16_t>(sign | 0x7BFFu);
                            const std::uint32_t exp = ((abs_bits >> 23u) - 112u) << 10u;
                            const std::uint32_t mant = (abs_bits >> 13u) & 0x3FFu;
                            return static_cast<std::uint16_t>(sign | exp | mant);
                        };
                        const std::uint32_t a0 = static_cast<std::uint32_t>(f32_to_f16(base.r)) |
                            (static_cast<std::uint32_t>(f32_to_f16(base.g)) << 16u);
                        const std::uint32_t a1 = static_cast<std::uint32_t>(f32_to_f16(base.b)) |
                            (static_cast<std::uint32_t>(f32_to_f16(base_a)) << 16u);
                        const std::uint32_t a2 = static_cast<std::uint32_t>(f32_to_f16(diff0.r)) |
                            (static_cast<std::uint32_t>(f32_to_f16(diff0.g)) << 16u);
                        const std::uint32_t a3 = static_cast<std::uint32_t>(f32_to_f16(diff0.b)) |
                            (static_cast<std::uint32_t>(f32_to_f16(diff1.r)) << 16u);
                        const std::uint32_t m0 = static_cast<std::uint32_t>(f32_to_f16(l0x)) |
                            (static_cast<std::uint32_t>(f32_to_f16(l0y)) << 16u);
                        const std::uint32_t m1 = static_cast<std::uint32_t>(f32_to_f16(l0z)) |
                            (static_cast<std::uint32_t>(f32_to_f16(diff1.g)) << 16u);
                        const std::uint32_t m2 = static_cast<std::uint32_t>(f32_to_f16(l1x)) |
                            (static_cast<std::uint32_t>(f32_to_f16(l1y)) << 16u);
                        const std::uint32_t m3 = static_cast<std::uint32_t>(f32_to_f16(l1z)) |
                            (static_cast<std::uint32_t>(f32_to_f16(diff1.b)) << 16u);
                        d76_add = {std::bit_cast<float>(a0), std::bit_cast<float>(a1),
                                   std::bit_cast<float>(a2), std::bit_cast<float>(a3)};
                        d76_mul = {std::bit_cast<float>(m0), std::bit_cast<float>(m1),
                                   std::bit_cast<float>(m2), std::bit_cast<float>(m3)};
                        d76_gpu_ok = true;
                    }
                }
            }
            if (d76_gpu_ok) {
                GeGpuHardwareTransform packed_hw = cpu_lighting_effective
                    ? build_gpu_hardware_transform(commands, transform, false, false)
                    : hw;
                packed_hw.vertex_color_affine = cpu_lighting_effective;
                packed_hw.vertex_color_mul = d76_mul;
                packed_hw.vertex_color_add = d76_add;
                packed_hw.logical_prim_batches = std::max<std::uint32_t>(1u, logical_primitive_count);
                packed_hw.unique_vertices_decoded = static_cast<std::uint32_t>(decode_count);
                packed_hw.index_reuses = count > decode_count ? count - static_cast<std::uint32_t>(decode_count) : 0u;

                std::size_t packed_tris = 0u;
                if (strips.merged) {
                    packed_hw.primitive = 3u;
                    packed_tris = strips.triangle_count();
                    triangle_indices.resize(packed_tris * 3u);
                    strips.write_triangles(triangle_indices.data());
                } else if (!indexed && primitive == 4u && count > 2u) {
                    packed_hw.primitive = 4u;
                    packed_tris = count - 2u;
                } else if (!indexed && primitive == 3u && (count % 3u) == 0u) {
                    packed_hw.primitive = 3u;
                    packed_tris = count / 3u;
                } else {
                    const auto occ_idx = [&](std::size_t i) -> std::uint32_t {
                        if (!indexed) return static_cast<std::uint32_t>(i);
                        if (contiguous_decode) return occurrence_indices[i] - contiguous_first;
                        return occurrence_remap[i];
                    };
                    packed_hw.primitive = 3u;
                    if (primitive == 3u) {
                        packed_tris = count / 3u;
                        triangle_indices.reserve(packed_tris * 3u);
                        for (std::size_t i = 0u; i + 2u < count; i += 3u) {
                            triangle_indices.push_back(occ_idx(i));
                            triangle_indices.push_back(occ_idx(i + 1u));
                            triangle_indices.push_back(occ_idx(i + 2u));
                        }
                    } else if (primitive == 4u && count > 2u) {
                        packed_tris = count - 2u;
                        triangle_indices.reserve(packed_tris * 3u);
                        for (std::size_t i = 0u; i + 2u < count; ++i) {
                            if ((i & 1u) == 0u) {
                                triangle_indices.push_back(occ_idx(i));
                                triangle_indices.push_back(occ_idx(i + 1u));
                                triangle_indices.push_back(occ_idx(i + 2u));
                            } else {
                                triangle_indices.push_back(occ_idx(i + 1u));
                                triangle_indices.push_back(occ_idx(i));
                                triangle_indices.push_back(occ_idx(i + 2u));
                            }
                        }
                    } else if (primitive == 5u && count > 2u) {
                        packed_tris = count - 2u;
                        triangle_indices.reserve(packed_tris * 3u);
                        for (std::size_t i = 1u; i + 1u < count; ++i) {
                            triangle_indices.push_back(occ_idx(0u));
                            triangle_indices.push_back(occ_idx(i));
                            triangle_indices.push_back(occ_idx(i + 1u));
                        }
                    }
                }
                bool accepted = false;
                if (packed_tris > 0u) {
                    PhaseTimer accumulate_timer(g_ge_gpu_accumulate_ns);
                    accepted = ge_gpu_backend_accumulate_hardware_packed_d76(
                        effective_draw, packed_hw, d76_packed_mode,
                        std::span<const std::byte>(
                            reinterpret_cast<const std::byte *>(contiguous_raw), contiguous_raw_bytes),
                        static_cast<std::uint32_t>(decode_count), triangle_indices);
                }
                if (accepted) {
                    if (collect_diagnostic_stats) {
                        stats.decoded_vertices += decode_count;
                        stats.triangles += packed_tris;
                    }
                    advance_stream();
                    return true;
                }
                triangle_indices.clear();
            }
        }

        // Fallback for lit/skinned/morphed/sparse/debug draws and for any backend]=])

    set(${code} "${${code}}" PARENT_SCOPE)
endfunction()
