// Fast direct-from-raw decoder for all contiguous, unmorphed, unskinned 3D
// draws with direct UVs (covers buildings 0x121/0x0A1, vehicles 0x1A2, roads/
// effects 0x19E, colored meshes 0x0B1/0x131, etc.). The renderer already
// validated the full contiguous byte span once, eliminating ~10 GuestMemory
// calls per vertex while preserving exact lighting and quantization order.
const bool city_vertices = contiguous_raw != nullptr && uv_generation == 0u &&
    layout.morph_count == 1u && layout.weight_type == 0u;
const Color city_material = material_ambient_color(commands);
const std::uint32_t city_unlit_rgba = pack_gpu_color(city_material);
const bool city_flip_normal = (commands[0x51u] & 1u) != 0u;
const float city_nsign = city_flip_normal ? -1.0f : 1.0f;
const float city_wn[9] = {
    transform.world[0] * city_nsign, transform.world[1] * city_nsign, transform.world[2] * city_nsign,
    transform.world[3] * city_nsign, transform.world[4] * city_nsign, transform.world[5] * city_nsign,
    transform.world[6] * city_nsign, transform.world[7] * city_nsign, transform.world[8] * city_nsign,
};
struct CityDirLight {
    float lx, ly, lz;
    float dr, dg, db;
    float hx, hy, hz;
    float sr, sg, sb;
    bool has_spec;
};
CityDirLight city_dir_lights[4]{};
std::uint32_t city_dir_count = 0u;
FloatColor city_base_color{};
std::uint32_t city_base_alpha_byte = 0u;
bool city_fast_dir_lighting = false;
bool city_any_spec = false;
std::uint32_t city_spec_int_exp = 0u;
if (city_vertices && cpu_lighting_effective && prepared_lighting.enabled &&
    prepared_lighting.material_update == 0u) {
    city_fast_dir_lighting = true;
    const FloatColor base_ambient = multiply(prepared_lighting.material_ambient, prepared_lighting.global_ambient);
    city_base_color = prepared_lighting.emissive;
    add_rgb(city_base_color, base_ambient);
    city_base_alpha_byte = static_cast<std::uint32_t>(round_clamp_to_byte(base_ambient.a * 255.0f)) << 24u;
    const float exp = prepared_lighting.specular_exponent;
    if (exp > 0.0f && exp <= 64.0f && exp == std::floor(exp))
        city_spec_int_exp = static_cast<std::uint32_t>(exp);
    for (const PreparedLight &light : prepared_lighting.lights) {
        if (!light.enabled) continue;
        if (light.type != 0u || light.computation > 1u) {
            city_fast_dir_lighting = false;
            break;
        }
        add_rgb(city_base_color, multiply(light.ambient, prepared_lighting.material_ambient, 1.0f));
        const FloatColor d = multiply(light.diffuse, prepared_lighting.material_diffuse, 1.0f);
        FloatColor sp{};
        Vec3 hv{};
        bool has_spec = false;
        if (light.computation == 1u) {
            sp = multiply(light.specular, prepared_lighting.material_specular, 1.0f);
            if (sp.r != 0.0f || sp.g != 0.0f || sp.b != 0.0f) {
                hv = normalized_or_001(light.vector + Vec3{0.0f, 0.0f, 1.0f});
                has_spec = true;
                city_any_spec = true;
            }
        }
        city_dir_lights[city_dir_count++] = {
            light.vector.x, light.vector.y, light.vector.z,
            d.r, d.g, d.b,
            hv.x, hv.y, hv.z,
            sp.r, sp.g, sp.b,
            has_spec
        };
    }
}
const auto city_fast_pow = [&](float value) noexcept -> float {
    const float exp = prepared_lighting.specular_exponent;
    if (exp <= 0.0f) return 1.0f;
    if (value <= 0.0f) return 0.0f;
    if (city_spec_int_exp != 0u) {
        float res = 1.0f;
        float base = value;
        for (std::uint32_t e = city_spec_int_exp; e != 0u; e >>= 1u) {
            if (e & 1u) res *= base;
            base *= base;
        }
        return res;
    }
    return std::pow(value, exp);
};
const auto decode_city_batch_fast = [&]() -> bool {
    if (!city_vertices) return false;
    const std::size_t stride = layout.stride;
    const std::size_t pos_off = layout.position_offset;
    const std::uint8_t *raw = contiguous_raw;
    GeGpuVertex *out = decoded_vertices.data();

    // Fast path 1: Lit directional meshes with signed 8-bit normals, no vertex
    // color, and 8/16-bit positions & UVs (buildings 0x121/0x0A1, vehicles 0x1A2).
    if (cpu_lighting_effective && city_fast_dir_lighting &&
        layout.color_type == 0u && layout.normal_type == 1u &&
        (layout.position_type == 1u || layout.position_type == 2u) &&
        (layout.tc_type == 1u || layout.tc_type == 2u)) {
        const bool pos16 = layout.position_type == 2u;
        const bool tc16 = layout.tc_type == 2u;
        const std::size_t norm_off = layout.normal_offset;
        const float pos_scale = pos16 ? (1.0f / 32768.0f) : (1.0f / 128.0f);
        const float *const w = transform.world.data();
        const float w0 = w[0] * pos_scale, w1 = w[1] * pos_scale, w2 = w[2] * pos_scale;
        const float w3 = w[3] * pos_scale, w4 = w[4] * pos_scale, w5 = w[5] * pos_scale;
        const float w6 = w[6] * pos_scale, w7 = w[7] * pos_scale, w8 = w[8] * pos_scale;
        const float w9 = w[9], w10 = w[10], w11 = w[11];
        const float n0 = city_wn[0] * (1.0f / 128.0f), n1 = city_wn[1] * (1.0f / 128.0f), n2 = city_wn[2] * (1.0f / 128.0f);
        const float n3 = city_wn[3] * (1.0f / 128.0f), n4 = city_wn[4] * (1.0f / 128.0f), n5 = city_wn[5] * (1.0f / 128.0f);
        const float n6 = city_wn[6] * (1.0f / 128.0f), n7 = city_wn[7] * (1.0f / 128.0f), n8 = city_wn[8] * (1.0f / 128.0f);
        const float br255 = city_base_color.r * 255.0f;
        const float bg255 = city_base_color.g * 255.0f;
        const float bb255 = city_base_color.b * 255.0f;
        const std::uint32_t ba = city_base_alpha_byte;

        const auto d76_round_byte = [](float v) noexcept -> std::uint32_t {
            if (!(v > 0.0f)) return 0u;
            if (v >= 254.5f) return 255u;
            return static_cast<std::uint32_t>(v + 0.5f);
        };
        if (city_dir_count == 1u && !city_any_spec) {
            const float lx = city_dir_lights[0].lx;
            const float ly = city_dir_lights[0].ly;
            const float lz = city_dir_lights[0].lz;
            const float dr255 = city_dir_lights[0].dr * 255.0f;
            const float dg255 = city_dir_lights[0].dg * 255.0f;
            const float db255 = city_dir_lights[0].db * 255.0f;
            for (std::size_t i = 0u; i < decode_count; ++i, raw += stride, ++out) {
                const auto *pos = raw + pos_off;
                float px, py, pz;
                if (pos16) {
                    std::int16_t sx, sy, sz;
                    std::memcpy(&sx, pos, 2u);
                    std::memcpy(&sy, pos + 2u, 2u);
                    std::memcpy(&sz, pos + 4u, 2u);
                    px = static_cast<float>(sx);
                    py = static_cast<float>(sy);
                    pz = static_cast<float>(sz);
                } else {
                    px = static_cast<float>(static_cast<std::int8_t>(pos[0]));
                    py = static_cast<float>(static_cast<std::int8_t>(pos[1]));
                    pz = static_cast<float>(static_cast<std::int8_t>(pos[2]));
                }
                out->x = w0 * px + w3 * py + w6 * pz + w9;
                out->y = w1 * px + w4 * py + w7 * pz + w10;
                out->z = w2 * px + w5 * py + w8 * pz + w11;
                out->w = out->q = out->fog_factor = 1.0f;
                if (tc16) {
                    std::uint16_t tu, tv;
                    std::memcpy(&tu, raw, 2u);
                    std::memcpy(&tv, raw + 2u, 2u);
                    out->u = static_cast<float>(tu) * (1.0f / 32768.0f);
                    out->v = static_cast<float>(tv) * (1.0f / 32768.0f);
                } else {
                    out->u = static_cast<float>(raw[0]) * (1.0f / 128.0f);
                    out->v = static_cast<float>(raw[1]) * (1.0f / 128.0f);
                }

                const auto *np = raw + norm_off;
                const float rnx = static_cast<float>(static_cast<std::int8_t>(np[0]));
                const float rny = static_cast<float>(static_cast<std::int8_t>(np[1]));
                const float rnz = static_cast<float>(static_cast<std::int8_t>(np[2]));
                const float nx = n0 * rnx + n3 * rny + n6 * rnz;
                const float ny = n1 * rnx + n4 * rny + n7 * rnz;
                const float nz = n2 * rnx + n5 * rny + n8 * rnz;
                const float l2 = nx * nx + ny * ny + nz * nz;
                const float ndotl = (l2 > 1.0e-30f && std::isfinite(l2))
                    ? (lx * nx + ly * ny + lz * nz) / std::sqrt(l2)
                    : lz;
                float r = br255, g = bg255, b = bb255;
                if (ndotl > 0.0f) {
                    r += dr255 * ndotl;
                    g += dg255 * ndotl;
                    b += db255 * ndotl;
                }
                out->rgba = d76_round_byte(r) |
                            (d76_round_byte(g) << 8u) |
                            (d76_round_byte(b) << 16u) |
                            ba;
            }
            return true;
        }

        for (std::size_t i = 0u; i < decode_count; ++i, raw += stride, ++out) {
            const auto *pos = raw + pos_off;
            float px, py, pz;
            if (pos16) {
                std::int16_t sx, sy, sz;
                std::memcpy(&sx, pos, 2u);
                std::memcpy(&sy, pos + 2u, 2u);
                std::memcpy(&sz, pos + 4u, 2u);
                px = static_cast<float>(sx);
                py = static_cast<float>(sy);
                pz = static_cast<float>(sz);
            } else {
                px = static_cast<float>(static_cast<std::int8_t>(pos[0]));
                py = static_cast<float>(static_cast<std::int8_t>(pos[1]));
                pz = static_cast<float>(static_cast<std::int8_t>(pos[2]));
            }
            out->x = w0 * px + w3 * py + w6 * pz + w9;
            out->y = w1 * px + w4 * py + w7 * pz + w10;
            out->z = w2 * px + w5 * py + w8 * pz + w11;
            out->w = out->q = out->fog_factor = 1.0f;
            if (tc16) {
                std::uint16_t tu, tv;
                std::memcpy(&tu, raw, 2u);
                std::memcpy(&tv, raw + 2u, 2u);
                out->u = static_cast<float>(tu) * (1.0f / 32768.0f);
                out->v = static_cast<float>(tv) * (1.0f / 32768.0f);
            } else {
                out->u = static_cast<float>(raw[0]) * (1.0f / 128.0f);
                out->v = static_cast<float>(raw[1]) * (1.0f / 128.0f);
            }

            const auto *np = raw + norm_off;
            const float rnx = static_cast<float>(static_cast<std::int8_t>(np[0]));
            const float rny = static_cast<float>(static_cast<std::int8_t>(np[1]));
            const float rnz = static_cast<float>(static_cast<std::int8_t>(np[2]));
            float nx = n0 * rnx + n3 * rny + n6 * rnz;
            float ny = n1 * rnx + n4 * rny + n7 * rnz;
            float nz = n2 * rnx + n5 * rny + n8 * rnz;
            const float l2 = nx * nx + ny * ny + nz * nz;
            if (l2 > 1.0e-30f && std::isfinite(l2)) {
                const float inv = 1.0f / std::sqrt(l2);
                nx *= inv; ny *= inv; nz *= inv;
            } else {
                nx = 0.0f; ny = 0.0f; nz = 1.0f;
            }

            float r = br255, g = bg255, b = bb255;
            for (std::uint32_t li = 0u; li < city_dir_count; ++li) {
                const auto &dl = city_dir_lights[li];
                const float ndotl = dl.lx * nx + dl.ly * ny + dl.lz * nz;
                if (ndotl > 0.0f) {
                    r += (dl.dr * 255.0f) * ndotl;
                    g += (dl.dg * 255.0f) * ndotl;
                    b += (dl.db * 255.0f) * ndotl;
                }
                if (city_any_spec && dl.has_spec && ndotl >= 0.0f) {
                    const float hdotn = dl.hx * nx + dl.hy * ny + dl.hz * nz;
                    const float sf = city_fast_pow(hdotn);
                    if (sf > 0.0f) {
                        r += (dl.sr * 255.0f) * sf;
                        g += (dl.sg * 255.0f) * sf;
                        b += (dl.sb * 255.0f) * sf;
                    }
                }
            }
            out->rgba = d76_round_byte(r) |
                        (d76_round_byte(g) << 8u) |
                        (d76_round_byte(b) << 16u) |
                        ba;
        }
        return true;
    }

    // Fast path 2: Unlit meshes (GPU transforms by world matrix) with optional
    // RGBA8888 color and 0/8/16-bit UVs (0x0B1, 0x131, unlit 0x121/0x0A1/0x1A2).
    if (!cpu_lighting_effective &&
        (layout.color_type == 0u || layout.color_type == 7u) &&
        (layout.position_type == 1u || layout.position_type == 2u) &&
        (layout.tc_type <= 2u)) {
        const bool pos16 = layout.position_type == 2u;
        const bool has_col8888 = layout.color_type == 7u;
        const std::size_t col_off = layout.color_offset;
        const std::uint32_t tc_type = layout.tc_type;
        const std::size_t tc_off = layout.tc_offset;
        const std::uint32_t const_rgba = city_unlit_rgba;
        for (std::size_t i = 0u; i < decode_count; ++i, raw += stride, ++out) {
            const auto *pos = raw + pos_off;
            if (pos16) {
                std::int16_t sx, sy, sz;
                std::memcpy(&sx, pos, 2u);
                std::memcpy(&sy, pos + 2u, 2u);
                std::memcpy(&sz, pos + 4u, 2u);
                out->x = static_cast<float>(sx) * (1.0f / 32768.0f);
                out->y = static_cast<float>(sy) * (1.0f / 32768.0f);
                out->z = static_cast<float>(sz) * (1.0f / 32768.0f);
            } else {
                out->x = static_cast<float>(static_cast<std::int8_t>(pos[0])) * (1.0f / 128.0f);
                out->y = static_cast<float>(static_cast<std::int8_t>(pos[1])) * (1.0f / 128.0f);
                out->z = static_cast<float>(static_cast<std::int8_t>(pos[2])) * (1.0f / 128.0f);
            }
            out->w = out->q = out->fog_factor = 1.0f;
            if (tc_type == 1u) {
                out->u = static_cast<float>(raw[tc_off]) * (1.0f / 128.0f);
                out->v = static_cast<float>(raw[tc_off + 1u]) * (1.0f / 128.0f);
            } else if (tc_type == 2u) {
                std::uint16_t tu, tv;
                std::memcpy(&tu, raw + tc_off, 2u);
                std::memcpy(&tv, raw + tc_off + 2u, 2u);
                out->u = static_cast<float>(tu) * (1.0f / 32768.0f);
                out->v = static_cast<float>(tv) * (1.0f / 32768.0f);
            } else {
                out->u = out->v = 0.0f;
            }
            if (has_col8888) {
                std::memcpy(&out->rgba, raw + col_off, 4u);
            } else {
                out->rgba = const_rgba;
            }
        }
        return true;
    }

    return false;
};
const auto decode_city_vertex = [&](std::size_t i) {
    const auto *raw = contiguous_raw + i * layout.stride;
    const auto read_u16_raw = [](const std::uint8_t *p) noexcept -> std::uint16_t {
        std::uint16_t v;
        std::memcpy(&v, p, 2u);
        return v;
    };
    const auto read_f32_raw = [](const std::uint8_t *p) noexcept -> float {
        float v;
        std::memcpy(&v, p, 4u);
        return v;
    };
    const auto read_vec3_raw = [&](const std::uint8_t *p, std::uint32_t fmt) noexcept -> Vec3 {
        if (fmt == 2u) {
            return {signed_normalized16(read_u16_raw(p)),
                    signed_normalized16(read_u16_raw(p + 2u)),
                    signed_normalized16(read_u16_raw(p + 4u))};
        }
        if (fmt == 1u) {
            return {signed_normalized8(p[0]), signed_normalized8(p[1]), signed_normalized8(p[2])};
        }
        if (fmt == 3u) {
            return {read_f32_raw(p), read_f32_raw(p + 4u), read_f32_raw(p + 8u)};
        }
        return {};
    };

    float u = 0.0f, v = 0.0f;
    if (layout.tc_type == 1u) {
        u = static_cast<float>(raw[layout.tc_offset]) * (1.0f / 128.0f);
        v = static_cast<float>(raw[layout.tc_offset + 1u]) * (1.0f / 128.0f);
    } else if (layout.tc_type == 2u) {
        u = static_cast<float>(read_u16_raw(raw + layout.tc_offset)) * (1.0f / 32768.0f);
        v = static_cast<float>(read_u16_raw(raw + layout.tc_offset + 2u)) * (1.0f / 32768.0f);
    } else if (layout.tc_type == 3u) {
        u = read_f32_raw(raw + layout.tc_offset);
        v = read_f32_raw(raw + layout.tc_offset + 4u);
    }

    Vec3 position = read_vec3_raw(raw + layout.position_offset, layout.position_type);
    std::uint32_t rgba = city_unlit_rgba;
    Color input_color = city_material;
    if (layout.color_type >= 4u) {
        input_color = read_color_raw(raw + layout.color_offset, layout.color_type - 4u);
        rgba = pack_gpu_color(input_color);
    }

    if (cpu_lighting_effective) {
        position = transform_4x3(transform.world, position);
        const Vec3 raw_n = layout.normal_type != 0u
            ? read_vec3_raw(raw + layout.normal_offset, layout.normal_type)
            : Vec3{0.0f, 0.0f, 1.0f};
        Vec3 normal{
            city_wn[0] * raw_n.x + city_wn[3] * raw_n.y + city_wn[6] * raw_n.z,
            city_wn[1] * raw_n.x + city_wn[4] * raw_n.y + city_wn[7] * raw_n.z,
            city_wn[2] * raw_n.x + city_wn[5] * raw_n.y + city_wn[8] * raw_n.z,
        };
        normal = normalized_or_001(normal);
        if (city_fast_dir_lighting) {
            float r = city_base_color.r;
            float g = city_base_color.g;
            float b = city_base_color.b;
            for (std::uint32_t li = 0u; li < city_dir_count; ++li) {
                const auto &dl = city_dir_lights[li];
                const float ndotl = dl.lx * normal.x + dl.ly * normal.y + dl.lz * normal.z;
                if (ndotl > 0.0f) {
                    r += dl.dr * ndotl;
                    g += dl.dg * ndotl;
                    b += dl.db * ndotl;
                }
                if (dl.has_spec && ndotl >= 0.0f) {
                    const float hdotn = dl.hx * normal.x + dl.hy * normal.y + dl.hz * normal.z;
                    const float sf = city_fast_pow(hdotn);
                    if (sf > 0.0f) {
                        r += dl.sr * sf;
                        g += dl.sg * sf;
                        b += dl.sb * sf;
                    }
                }
            }
            rgba = static_cast<std::uint32_t>(round_clamp_to_byte(r * 255.0f)) |
                   (static_cast<std::uint32_t>(round_clamp_to_byte(g * 255.0f)) << 8u) |
                   (static_cast<std::uint32_t>(round_clamp_to_byte(b * 255.0f)) << 16u) |
                   city_base_alpha_byte;
        } else {
            rgba = pack_gpu_color(apply_prepared_lighting(input_color, position, normal, prepared_lighting, true));
        }
    }
    auto &vertex = decoded_vertices[i];
    vertex.x = position.x;
    vertex.y = position.y;
    vertex.z = position.z;
    vertex.w = vertex.q = vertex.fog_factor = 1.0f;
    vertex.u = u;
    vertex.v = v;
    vertex.rgba = rgba;
};
