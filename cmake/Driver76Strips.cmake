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

    # Roughly 2,500 visibility tests per city frame. Only clip coordinates
    # matter for these vertices. Retain the checked decoder for complex layouts.
    set(bbox [=[if (!decode_vertex(memory, vertex_address + index * layout.stride, layout,
                           commands, transform, vertex, error)) return false;]=])
    driver76_replace(${code} "${bbox}" [=[const auto address = vertex_address + index * layout.stride;
        if (!layout.through && layout.morph_count == 1u && layout.weight_type == 0u &&
            memory.contains(address, layout.stride)) {
            const auto model = read_vector3(memory, address + layout.position_offset, layout.position_type);
            const auto world = transform_4x3(transform.world, model);
            const auto view = transform_4x3(transform.view, world);
            const auto clip = transform_4x4(transform.projection, view);
            vertex.x = clip.x;
            vertex.y = clip.y;
            vertex.z = clip.z;
            vertex.w = clip.w;
        } else if (!decode_vertex(memory, address, layout, commands, transform, vertex, error)) {
            return false;
        }]=])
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
                for (GeGpuVertex &vertex : decoded_vertices)
                    vertex = finalize_vertex(vertex);
            }]=])

    # Reuse the renderer's exact byte rounding helper for vertex lighting.
    driver76_replace(${code}
        "return static_cast<std::uint8_t>(std::clamp(std::lround(value * 255.0f), 0l, 255l));"
        "return round_clamp_to_byte(value * 255.0f);")
    set(${code} "${${code}}" PARENT_SCOPE)
endfunction()
