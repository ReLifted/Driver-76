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
    if (!city_vertices || !cpu_lighting_effective || !city_fast_dir_lighting) return false;
    if (layout.type != 0x121u && layout.type != 0x0A1u) return false;
    const bool pos16 = layout.position_type == 2u;
    const std::size_t stride = layout.stride;
    const std::size_t norm_off = layout.normal_offset;
    const std::size_t pos_off = layout.position_offset;
    const float *const w = transform.world.data();
    const std::uint8_t *raw = contiguous_raw;
    GeGpuVertex *out = decoded_vertices.data();
    const float br = city_base_color.r;
    const float bg = city_base_color.g;
    const float bb = city_base_color.b;
    const std::uint32_t ba = city_base_alpha_byte;
    for (std::size_t i = 0u; i < decode_count; ++i, raw += stride, ++out) {
        const auto *pos = raw + pos_off;
        float px, py, pz;
        if (pos16) {
            std::int16_t sx, sy, sz;
            std::memcpy(&sx, pos, 2u);
            std::memcpy(&sy, pos + 2u, 2u);
            std::memcpy(&sz, pos + 4u, 2u);
            px = static_cast<float>(sx) * (1.0f / 32768.0f);
            py = static_cast<float>(sy) * (1.0f / 32768.0f);
            pz = static_cast<float>(sz) * (1.0f / 32768.0f);
        } else {
            px = static_cast<float>(static_cast<std::int8_t>(pos[0])) * (1.0f / 128.0f);
            py = static_cast<float>(static_cast<std::int8_t>(pos[1])) * (1.0f / 128.0f);
            pz = static_cast<float>(static_cast<std::int8_t>(pos[2])) * (1.0f / 128.0f);
        }
        out->x = w[0] * px + w[3] * py + w[6] * pz + w[9];
        out->y = w[1] * px + w[4] * py + w[7] * pz + w[10];
        out->z = w[2] * px + w[5] * py + w[8] * pz + w[11];
        out->w = out->q = out->fog_factor = 1.0f;
        out->u = static_cast<float>(raw[0]) * (1.0f / 128.0f);
        out->v = static_cast<float>(raw[1]) * (1.0f / 128.0f);

        const auto *np = raw + norm_off;
        const float rnx = static_cast<float>(static_cast<std::int8_t>(np[0])) * (1.0f / 128.0f);
        const float rny = static_cast<float>(static_cast<std::int8_t>(np[1])) * (1.0f / 128.0f);
        const float rnz = static_cast<float>(static_cast<std::int8_t>(np[2])) * (1.0f / 128.0f);
        float nx = city_wn[0] * rnx + city_wn[3] * rny + city_wn[6] * rnz;
        float ny = city_wn[1] * rnx + city_wn[4] * rny + city_wn[7] * rnz;
        float nz = city_wn[2] * rnx + city_wn[5] * rny + city_wn[8] * rnz;
        const float l2 = nx * nx + ny * ny + nz * nz;
        if (l2 > 1.0e-30f && std::isfinite(l2)) {
            const float inv = 1.0f / std::sqrt(l2);
            nx *= inv; ny *= inv; nz *= inv;
        } else {
            nx = 0.0f; ny = 0.0f; nz = 1.0f;
        }

        float r = br, g = bg, b = bb;
        for (std::uint32_t li = 0u; li < city_dir_count; ++li) {
            const auto &dl = city_dir_lights[li];
            const float ndotl = dl.lx * nx + dl.ly * ny + dl.lz * nz;
            if (ndotl > 0.0f) {
                r += dl.dr * ndotl;
                g += dl.dg * ndotl;
                b += dl.db * ndotl;
            }
            if (city_any_spec && dl.has_spec && ndotl >= 0.0f) {
                const float hdotn = dl.hx * nx + dl.hy * ny + dl.hz * nz;
                const float sf = city_fast_pow(hdotn);
                if (sf > 0.0f) {
                    r += dl.sr * sf;
                    g += dl.sg * sf;
                    b += dl.sb * sf;
                }
            }
        }
        out->rgba = static_cast<std::uint32_t>(round_clamp_to_byte(r * 255.0f)) |
                    (static_cast<std::uint32_t>(round_clamp_to_byte(g * 255.0f)) << 8u) |
                    (static_cast<std::uint32_t>(round_clamp_to_byte(b * 255.0f)) << 16u) |
                    ba;
    }
    return true;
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
