// Fast direct-from-raw batch decoders for Driver '76's 3D geometry:
//   - Buildings & world (0x121 / 0x0A1 — SSE2 4-wide SIMD lit transform & shade!)
//   - Vehicles & roads (0x1A2 float32 pos + s8 normal, 0x19E float32 pos + RGBA8888,
//     plus environment-mapped chrome/body reflections uv_generation == 2)
//   - Colored world/vehicles (0x0B1 / 0x131 RGB565, both unlit and lit mu=0/mu=7)
//   - Skinned characters in cutscenes, drivers & peds (0x42A1 2-bone, 0xC2A1 4-bone)
//   - 2-target morphed meshes (0x000400B1 vehicle damage, foliage & chrome reflections,
//     both unlit and lit mu=0/mu=7)
// The renderer already validated the full contiguous byte span once, eliminating
// ~10 GuestMemory calls per vertex while preserving exact lighting, skinning,
// morphing, reflection UVs, and quantization order.
const bool d76_env_map = uv_generation == 2u;
const bool d76_uv_supported = uv_generation == 0u || d76_env_map;
const bool city_vertices = contiguous_raw != nullptr && d76_uv_supported &&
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

// Precompute environment-map light vectors ONCE per draw call instead of
// running 6x decode_float24 + 2x sqrt per vertex on reflective vehicles.
float d76_env_sx = 0.0f, d76_env_sy = 0.0f, d76_env_sz = 1.0f;
float d76_env_tx = 0.0f, d76_env_ty = 0.0f, d76_env_tz = 1.0f;
if (d76_env_map) {
    const std::uint32_t shade = data24(commands[0xC1u]);
    const std::uint32_t light_s = shade & 3u;
    const std::uint32_t light_t = (shade >> 8u) & 3u;
    const auto read_env_vec = [&](std::uint32_t light) noexcept -> Vec3 {
        return normalized_or_001(Vec3{
            decode_float24(data24(commands[0x63u + light * 3u])),
            decode_float24(data24(commands[0x64u + light * 3u])),
            decode_float24(data24(commands[0x65u + light * 3u])),
        });
    };
    const Vec3 es = read_env_vec(light_s);
    const Vec3 et = read_env_vec(light_t);
    d76_env_sx = es.x; d76_env_sy = es.y; d76_env_sz = es.z;
    d76_env_tx = et.x; d76_env_ty = et.y; d76_env_tz = et.z;
}

const auto d76_fast_rsqrt = [](float x) noexcept -> float {
#if defined(__SSE__) || defined(_M_X64) || defined(_M_IX86)
    const float y = _mm_cvtss_f32(_mm_rsqrt_ss(_mm_set_ss(x)));
    return y * (1.5f - 0.5f * x * y * y);
#else
    return 1.0f / std::sqrt(x);
#endif
};

const auto d76_round_byte = [](float v) noexcept -> std::uint32_t {
    if (!(v > 0.0f)) return 0u;
    if (v >= 254.5f) return 255u;
    return static_cast<std::uint32_t>(v + 0.5f);
};

const auto d76_unpack_rgb565_rgba = [](const std::uint8_t *p) noexcept -> std::uint32_t {
    std::uint16_t px{};
    std::memcpy(&px, p, 2u);
    const std::uint32_t r5 = px & 0x1Fu;
    const std::uint32_t g6 = (px >> 5u) & 0x3Fu;
    const std::uint32_t b5 = (px >> 11u) & 0x1Fu;
    const std::uint32_t r = (r5 << 3u) | (r5 >> 2u);
    const std::uint32_t g = (g6 << 2u) | (g6 >> 4u);
    const std::uint32_t b = (b5 << 3u) | (b5 >> 2u);
    return r | (g << 8u) | (b << 16u) | 0xFF000000u;
};

struct CityDirLight {
    float lx, ly, lz;
    float dr255, dg255, db255; // for mu=0 (scaled by material_diffuse * 255)
    float ldr, ldg, ldb;       // for mu=7 (raw light.diffuse)
    float hx, hy, hz;
    float sr255, sg255, sb255; // for mu=0 (scaled by material_specular * 255)
    float lsr, lsg, lsb;       // for mu=7 (raw light.specular)
    bool has_spec;
};
CityDirLight city_dir_lights[4]{};
std::uint32_t city_dir_count = 0u;
FloatColor city_base_color{};
std::uint32_t city_base_alpha_byte = 0u;
float d76_mu7_amb_r = 0.0f, d76_mu7_amb_g = 0.0f, d76_mu7_amb_b = 0.0f, d76_mu7_amb_a = 1.0f;
float d76_mu7_em_r255 = 0.0f, d76_mu7_em_g255 = 0.0f, d76_mu7_em_b255 = 0.0f;
bool city_fast_dir_lighting = false;    // mu == 0u directional lighting
bool city_fast_dir_mu7 = false;         // mu == 7u directional lighting (vertex color drives amb+diff+spec)
bool city_any_spec = false;
std::uint32_t city_spec_int_exp = 0u;
if (contiguous_raw != nullptr && d76_uv_supported && cpu_lighting_effective &&
    prepared_lighting.enabled &&
    (prepared_lighting.material_update == 0u || prepared_lighting.material_update == 7u)) {
    const bool is_mu7 = prepared_lighting.material_update == 7u;
    bool all_dir = true;
    const float exp = prepared_lighting.specular_exponent;
    if (exp > 0.0f && exp <= 64.0f && exp == std::floor(exp))
        city_spec_int_exp = static_cast<std::uint32_t>(exp);
    if (!is_mu7) {
        const FloatColor base_ambient = multiply(prepared_lighting.material_ambient, prepared_lighting.global_ambient);
        city_base_color = prepared_lighting.emissive;
        add_rgb(city_base_color, base_ambient);
        city_base_alpha_byte = static_cast<std::uint32_t>(round_clamp_to_byte(base_ambient.a * 255.0f)) << 24u;
    } else {
        d76_mu7_amb_r = prepared_lighting.global_ambient.r;
        d76_mu7_amb_g = prepared_lighting.global_ambient.g;
        d76_mu7_amb_b = prepared_lighting.global_ambient.b;
        d76_mu7_amb_a = prepared_lighting.global_ambient.a;
        d76_mu7_em_r255 = prepared_lighting.emissive.r * 255.0f;
        d76_mu7_em_g255 = prepared_lighting.emissive.g * 255.0f;
        d76_mu7_em_b255 = prepared_lighting.emissive.b * 255.0f;
    }
    for (const PreparedLight &light : prepared_lighting.lights) {
        if (!light.enabled) continue;
        if (light.type != 0u || light.computation > 1u) {
            all_dir = false;
            break;
        }
        if (!is_mu7) {
            add_rgb(city_base_color, multiply(light.ambient, prepared_lighting.material_ambient, 1.0f));
        } else {
            d76_mu7_amb_r += light.ambient.r;
            d76_mu7_amb_g += light.ambient.g;
            d76_mu7_amb_b += light.ambient.b;
        }
        const FloatColor d = multiply(light.diffuse, prepared_lighting.material_diffuse, 1.0f);
        FloatColor sp{};
        Vec3 hv{};
        bool has_spec = false;
        if (light.computation == 1u) {
            sp = multiply(light.specular, prepared_lighting.material_specular, 1.0f);
            const bool active_spec = is_mu7
                ? (light.specular.r != 0.0f || light.specular.g != 0.0f || light.specular.b != 0.0f)
                : (sp.r != 0.0f || sp.g != 0.0f || sp.b != 0.0f);
            if (active_spec) {
                hv = normalized_or_001(light.vector + Vec3{0.0f, 0.0f, 1.0f});
                has_spec = true;
                city_any_spec = true;
            }
        }
        city_dir_lights[city_dir_count++] = {
            light.vector.x, light.vector.y, light.vector.z,
            d.r * 255.0f, d.g * 255.0f, d.b * 255.0f,
            light.diffuse.r, light.diffuse.g, light.diffuse.b,
            hv.x, hv.y, hv.z,
            sp.r * 255.0f, sp.g * 255.0f, sp.b * 255.0f,
            light.specular.r, light.specular.g, light.specular.b,
            has_spec
        };
    }
    if (all_dir) {
        if (is_mu7) city_fast_dir_mu7 = true;
        else city_fast_dir_lighting = true;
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

const auto d76_shade_dir_normal = [&](float nx, float ny, float nz,
                                      float br255, float bg255, float bb255,
                                      std::uint32_t ba) noexcept -> std::uint32_t {
    float r = br255, g = bg255, b = bb255;
    if (city_dir_count == 1u && !city_any_spec) {
        const auto &dl = city_dir_lights[0];
        const float ndotl = dl.lx * nx + dl.ly * ny + dl.lz * nz;
        if (ndotl > 0.0f) {
            r += dl.dr255 * ndotl;
            g += dl.dg255 * ndotl;
            b += dl.db255 * ndotl;
        }
    } else {
        for (std::uint32_t li = 0u; li < city_dir_count; ++li) {
            const auto &dl = city_dir_lights[li];
            const float ndotl = dl.lx * nx + dl.ly * ny + dl.lz * nz;
            if (ndotl > 0.0f) {
                r += dl.dr255 * ndotl;
                g += dl.dg255 * ndotl;
                b += dl.db255 * ndotl;
            }
            if (city_any_spec && dl.has_spec && ndotl >= 0.0f) {
                const float hdotn = dl.hx * nx + dl.hy * ny + dl.hz * nz;
                const float sf = city_fast_pow(hdotn);
                if (sf > 0.0f) {
                    r += dl.sr255 * sf;
                    g += dl.sg255 * sf;
                    b += dl.sb255 * sf;
                }
            }
        }
    }
    return d76_round_byte(r) |
           (d76_round_byte(g) << 8u) |
           (d76_round_byte(b) << 16u) |
           ba;
};

const auto d76_shade_dir_mu7 = [&](float nx, float ny, float nz,
                                   float vr255, float vg255, float vb255, float va255) noexcept -> std::uint32_t {
    float ir = d76_mu7_amb_r, ig = d76_mu7_amb_g, ib = d76_mu7_amb_b;
    for (std::uint32_t li = 0u; li < city_dir_count; ++li) {
        const auto &dl = city_dir_lights[li];
        const float ndotl = dl.lx * nx + dl.ly * ny + dl.lz * nz;
        if (ndotl > 0.0f) {
            ir += dl.ldr * ndotl;
            ig += dl.ldg * ndotl;
            ib += dl.ldb * ndotl;
        }
        if (city_any_spec && dl.has_spec && ndotl >= 0.0f) {
            const float hdotn = dl.hx * nx + dl.hy * ny + dl.hz * nz;
            const float sf = city_fast_pow(hdotn);
            if (sf > 0.0f) {
                ir += dl.lsr * sf;
                ig += dl.lsg * sf;
                ib += dl.lsb * sf;
            }
        }
    }
    return d76_round_byte(d76_mu7_em_r255 + vr255 * ir) |
           (d76_round_byte(d76_mu7_em_g255 + vg255 * ig) << 8u) |
           (d76_round_byte(d76_mu7_em_b255 + vb255 * ib) << 16u) |
           (d76_round_byte(va255 * d76_mu7_amb_a) << 24u);
};

const auto decode_city_batch_fast = [&]() -> bool {
    if (contiguous_raw == nullptr || !d76_uv_supported) return false;
    const std::size_t stride = layout.stride;
    const std::size_t pos_off = layout.position_offset;
    const std::uint8_t *raw = contiguous_raw;
    GeGpuVertex *out = decoded_vertices.data();

    // Fast path 1: Lit directional unskinned meshes with signed 8-bit normals,
    // 8/16/32-bit positions, 0/8/16-bit UVs or env-map reflections, and either
    // mu=0 (ignoring vertex color: buildings 0x121/0x0A1, vehicles 0x1A2, vehicle
    // reflections 0x00B1 uv=2) or mu=7 with RGB565/RGBA8888 (0x00B1 / 0x0131).
    if (city_vertices && cpu_lighting_effective &&
        (city_fast_dir_lighting ||
         (city_fast_dir_mu7 && (layout.color_type == 4u || layout.color_type == 7u))) &&
        layout.normal_type == 1u &&
        layout.position_type >= 1u && layout.position_type <= 3u &&
        (d76_env_map || layout.tc_type <= 2u)) {
        const std::uint32_t pos_type = layout.position_type;
        const std::uint32_t tc_type = layout.tc_type;
        const std::uint32_t col_type = layout.color_type;
        const std::size_t tc_off = layout.tc_offset;
        const std::size_t col_off = layout.color_offset;
        const std::size_t norm_off = layout.normal_offset;
        const float pos_scale = pos_type == 2u ? (1.0f / 32768.0f)
            : (pos_type == 1u ? (1.0f / 128.0f) : 1.0f);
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

        // Dominant 77% hot path (0x0121 / 0x00A1, 1 directional light, no spec):
        // SSE2 4-wide vectorized world transform + normal transform + rsqrt + lighting!
        if (city_fast_dir_lighting && !d76_env_map && city_dir_count == 1u && !city_any_spec &&
            (pos_type == 1u || pos_type == 2u) && (tc_type == 1u || tc_type == 2u)) {
            const bool pos16 = pos_type == 2u;
            const bool tc16 = tc_type == 2u;
            const float lx = city_dir_lights[0].lx;
            const float ly = city_dir_lights[0].ly;
            const float lz = city_dir_lights[0].lz;
            const float dr255 = city_dir_lights[0].dr255;
            const float dg255 = city_dir_lights[0].dg255;
            const float db255 = city_dir_lights[0].db255;
            std::size_t i = 0u;
#if defined(__SSE2__) || defined(_M_X64) || (defined(_M_IX86_FP) && _M_IX86_FP >= 2)
            const __m128 vw0 = _mm_set1_ps(w0), vw1 = _mm_set1_ps(w1), vw2 = _mm_set1_ps(w2);
            const __m128 vw3 = _mm_set1_ps(w3), vw4 = _mm_set1_ps(w4), vw5 = _mm_set1_ps(w5);
            const __m128 vw6 = _mm_set1_ps(w6), vw7 = _mm_set1_ps(w7), vw8 = _mm_set1_ps(w8);
            const __m128 vw9 = _mm_set1_ps(w9), vw10 = _mm_set1_ps(w10), vw11 = _mm_set1_ps(w11);
            const __m128 vn0 = _mm_set1_ps(n0), vn1 = _mm_set1_ps(n1), vn2 = _mm_set1_ps(n2);
            const __m128 vn3 = _mm_set1_ps(n3), vn4 = _mm_set1_ps(n4), vn5 = _mm_set1_ps(n5);
            const __m128 vn6 = _mm_set1_ps(n6), vn7 = _mm_set1_ps(n7), vn8 = _mm_set1_ps(n8);
            const __m128 vlx = _mm_set1_ps(lx), vly = _mm_set1_ps(ly), vlz = _mm_set1_ps(lz);
            const __m128 vbr = _mm_set1_ps(br255), vbg = _mm_set1_ps(bg255), vbb = _mm_set1_ps(bb255);
            const __m128 vdr = _mm_set1_ps(dr255), vdg = _mm_set1_ps(dg255), vdb = _mm_set1_ps(db255);
            const __m128 vzero = _mm_setzero_ps();
            const __m128 vhalf = _mm_set1_ps(0.5f);
            const __m128 v1p5 = _mm_set1_ps(1.5f);
            const __m128 v255 = _mm_set1_ps(255.0f);
            const __m128 veps = _mm_set1_ps(1.0e-30f);
            const __m128 vtc_scale = _mm_set1_ps(tc16 ? (1.0f / 32768.0f) : (1.0f / 128.0f));
            for (; i + 4u <= decode_count; i += 4u, raw += stride * 4u, out += 4u) {
                const std::uint8_t *r0 = raw;
                const std::uint8_t *r1 = raw + stride;
                const std::uint8_t *r2 = raw + stride * 2u;
                const std::uint8_t *r3 = raw + stride * 3u;
                __m128 vpx, vpy, vpz;
                if (pos16) {
                    std::int16_t p0[3], p1[3], p2[3], p3[3];
                    std::memcpy(p0, r0 + pos_off, 6u);
                    std::memcpy(p1, r1 + pos_off, 6u);
                    std::memcpy(p2, r2 + pos_off, 6u);
                    std::memcpy(p3, r3 + pos_off, 6u);
                    vpx = _mm_cvtepi32_ps(_mm_set_epi32(p3[0], p2[0], p1[0], p0[0]));
                    vpy = _mm_cvtepi32_ps(_mm_set_epi32(p3[1], p2[1], p1[1], p0[1]));
                    vpz = _mm_cvtepi32_ps(_mm_set_epi32(p3[2], p2[2], p1[2], p0[2]));
                } else {
                    const auto *p0 = r0 + pos_off, *p1 = r1 + pos_off, *p2 = r2 + pos_off, *p3 = r3 + pos_off;
                    vpx = _mm_cvtepi32_ps(_mm_set_epi32(static_cast<std::int8_t>(p3[0]), static_cast<std::int8_t>(p2[0]),
                                                        static_cast<std::int8_t>(p1[0]), static_cast<std::int8_t>(p0[0])));
                    vpy = _mm_cvtepi32_ps(_mm_set_epi32(static_cast<std::int8_t>(p3[1]), static_cast<std::int8_t>(p2[1]),
                                                        static_cast<std::int8_t>(p1[1]), static_cast<std::int8_t>(p0[1])));
                    vpz = _mm_cvtepi32_ps(_mm_set_epi32(static_cast<std::int8_t>(p3[2]), static_cast<std::int8_t>(p2[2]),
                                                        static_cast<std::int8_t>(p1[2]), static_cast<std::int8_t>(p0[2])));
                }
                const __m128 ox = _mm_add_ps(_mm_add_ps(_mm_mul_ps(vw0, vpx), _mm_mul_ps(vw3, vpy)), _mm_add_ps(_mm_mul_ps(vw6, vpz), vw9));
                const __m128 oy = _mm_add_ps(_mm_add_ps(_mm_mul_ps(vw1, vpx), _mm_mul_ps(vw4, vpy)), _mm_add_ps(_mm_mul_ps(vw7, vpz), vw10));
                const __m128 oz = _mm_add_ps(_mm_add_ps(_mm_mul_ps(vw2, vpx), _mm_mul_ps(vw5, vpy)), _mm_add_ps(_mm_mul_ps(vw8, vpz), vw11));

                __m128 vu, vv;
                if (tc16) {
                    std::uint16_t t0[2], t1[2], t2[2], t3[2];
                    std::memcpy(t0, r0 + tc_off, 4u); std::memcpy(t1, r1 + tc_off, 4u);
                    std::memcpy(t2, r2 + tc_off, 4u); std::memcpy(t3, r3 + tc_off, 4u);
                    vu = _mm_mul_ps(_mm_cvtepi32_ps(_mm_set_epi32(t3[0], t2[0], t1[0], t0[0])), vtc_scale);
                    vv = _mm_mul_ps(_mm_cvtepi32_ps(_mm_set_epi32(t3[1], t2[1], t1[1], t0[1])), vtc_scale);
                } else {
                    vu = _mm_mul_ps(_mm_cvtepi32_ps(_mm_set_epi32(r3[tc_off], r2[tc_off], r1[tc_off], r0[tc_off])), vtc_scale);
                    vv = _mm_mul_ps(_mm_cvtepi32_ps(_mm_set_epi32(r3[tc_off + 1u], r2[tc_off + 1u], r1[tc_off + 1u], r0[tc_off + 1u])), vtc_scale);
                }

                const auto *np0 = r0 + norm_off, *np1 = r1 + norm_off, *np2 = r2 + norm_off, *np3 = r3 + norm_off;
                const __m128 rnx = _mm_cvtepi32_ps(_mm_set_epi32(static_cast<std::int8_t>(np3[0]), static_cast<std::int8_t>(np2[0]),
                                                                 static_cast<std::int8_t>(np1[0]), static_cast<std::int8_t>(np0[0])));
                const __m128 rny = _mm_cvtepi32_ps(_mm_set_epi32(static_cast<std::int8_t>(np3[1]), static_cast<std::int8_t>(np2[1]),
                                                                 static_cast<std::int8_t>(np1[1]), static_cast<std::int8_t>(np0[1])));
                const __m128 rnz = _mm_cvtepi32_ps(_mm_set_epi32(static_cast<std::int8_t>(np3[2]), static_cast<std::int8_t>(np2[2]),
                                                                 static_cast<std::int8_t>(np1[2]), static_cast<std::int8_t>(np0[2])));
                const __m128 nx = _mm_add_ps(_mm_add_ps(_mm_mul_ps(vn0, rnx), _mm_mul_ps(vn3, rny)), _mm_mul_ps(vn6, rnz));
                const __m128 ny = _mm_add_ps(_mm_add_ps(_mm_mul_ps(vn1, rnx), _mm_mul_ps(vn4, rny)), _mm_mul_ps(vn7, rnz));
                const __m128 nz = _mm_add_ps(_mm_add_ps(_mm_mul_ps(vn2, rnx), _mm_mul_ps(vn5, rny)), _mm_mul_ps(vn8, rnz));
                const __m128 l2 = _mm_add_ps(_mm_add_ps(_mm_mul_ps(nx, nx), _mm_mul_ps(ny, ny)), _mm_mul_ps(nz, nz));
                const __m128 valid = _mm_cmpgt_ps(l2, veps);
                const __m128 safe_l2 = _mm_or_ps(_mm_and_ps(valid, l2), _mm_andnot_ps(valid, _mm_set1_ps(1.0f)));
                const __m128 y0 = _mm_rsqrt_ps(safe_l2);
                const __m128 inv = _mm_mul_ps(y0, _mm_sub_ps(v1p5, _mm_mul_ps(_mm_mul_ps(vhalf, safe_l2), _mm_mul_ps(y0, y0))));
                const __m128 dot_raw = _mm_mul_ps(_mm_add_ps(_mm_add_ps(_mm_mul_ps(vlx, nx), _mm_mul_ps(vly, ny)), _mm_mul_ps(vlz, nz)), inv);
                const __m128 ndotl = _mm_max_ps(vzero, _mm_or_ps(_mm_and_ps(valid, dot_raw), _mm_andnot_ps(valid, vlz)));

                const __m128 cr = _mm_min_ps(v255, _mm_max_ps(vzero, _mm_add_ps(vbr, _mm_mul_ps(vdr, ndotl))));
                const __m128 cg = _mm_min_ps(v255, _mm_max_ps(vzero, _mm_add_ps(vbg, _mm_mul_ps(vdg, ndotl))));
                const __m128 cb = _mm_min_ps(v255, _mm_max_ps(vzero, _mm_add_ps(vbb, _mm_mul_ps(vdb, ndotl))));
                const __m128i ir = _mm_cvttps_epi32(_mm_add_ps(cr, vhalf));
                const __m128i ig = _mm_cvttps_epi32(_mm_add_ps(cg, vhalf));
                const __m128i ib = _mm_cvttps_epi32(_mm_add_ps(cb, vhalf));
                const __m128i packed = _mm_or_si128(_mm_or_si128(ir, _mm_slli_epi32(ig, 8)),
                                                    _mm_or_si128(_mm_slli_epi32(ib, 16), _mm_set1_epi32(static_cast<int>(ba))));

                alignas(16) float ax[4], ay[4], az[4], au[4], av[4];
                alignas(16) std::uint32_t ac[4];
                _mm_store_ps(ax, ox); _mm_store_ps(ay, oy); _mm_store_ps(az, oz);
                _mm_store_ps(au, vu); _mm_store_ps(av, vv);
                _mm_store_si128(reinterpret_cast<__m128i *>(ac), packed);
                for (int k = 0; k < 4; ++k) {
                    out[k].x = ax[k]; out[k].y = ay[k]; out[k].z = az[k];
                    out[k].w = out[k].q = out[k].fog_factor = 1.0f;
                    out[k].u = au[k]; out[k].v = av[k];
                    out[k].rgba = ac[k];
                }
            }
#endif
            for (; i < decode_count; ++i, raw += stride, ++out) {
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
                    std::memcpy(&tu, raw + tc_off, 2u);
                    std::memcpy(&tv, raw + tc_off + 2u, 2u);
                    out->u = static_cast<float>(tu) * (1.0f / 32768.0f);
                    out->v = static_cast<float>(tv) * (1.0f / 32768.0f);
                } else {
                    out->u = static_cast<float>(raw[tc_off]) * (1.0f / 128.0f);
                    out->v = static_cast<float>(raw[tc_off + 1u]) * (1.0f / 128.0f);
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
                    ? (lx * nx + ly * ny + lz * nz) * d76_fast_rsqrt(l2)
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

        const bool use_mu7 = city_fast_dir_mu7;
        for (std::size_t i = 0u; i < decode_count; ++i, raw += stride, ++out) {
            const auto *pos = raw + pos_off;
            float px, py, pz;
            if (pos_type == 3u) {
                std::memcpy(&px, pos, 4u);
                std::memcpy(&py, pos + 4u, 4u);
                std::memcpy(&pz, pos + 8u, 4u);
            } else if (pos_type == 2u) {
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

            const auto *np = raw + norm_off;
            const float rnx = static_cast<float>(static_cast<std::int8_t>(np[0]));
            const float rny = static_cast<float>(static_cast<std::int8_t>(np[1]));
            const float rnz = static_cast<float>(static_cast<std::int8_t>(np[2]));
            float nx = n0 * rnx + n3 * rny + n6 * rnz;
            float ny = n1 * rnx + n4 * rny + n7 * rnz;
            float nz = n2 * rnx + n5 * rny + n8 * rnz;
            const float l2 = nx * nx + ny * ny + nz * nz;
            if (l2 > 1.0e-30f && std::isfinite(l2)) {
                const float inv = d76_fast_rsqrt(l2);
                nx *= inv; ny *= inv; nz *= inv;
            } else {
                nx = 0.0f; ny = 0.0f; nz = 1.0f;
            }

            if (d76_env_map) {
                out->u = (d76_env_sx * nx + d76_env_sy * ny + d76_env_sz * nz + 1.0f) * 0.5f;
                out->v = (d76_env_tx * nx + d76_env_ty * ny + d76_env_tz * nz + 1.0f) * 0.5f;
            } else if (tc_type == 2u) {
                std::uint16_t tu, tv;
                std::memcpy(&tu, raw + tc_off, 2u);
                std::memcpy(&tv, raw + tc_off + 2u, 2u);
                out->u = static_cast<float>(tu) * (1.0f / 32768.0f);
                out->v = static_cast<float>(tv) * (1.0f / 32768.0f);
            } else if (tc_type == 1u) {
                out->u = static_cast<float>(raw[tc_off]) * (1.0f / 128.0f);
                out->v = static_cast<float>(raw[tc_off + 1u]) * (1.0f / 128.0f);
            } else {
                out->u = out->v = 0.0f;
            }
            if (use_mu7) {
                const std::uint32_t c = (col_type == 4u)
                    ? d76_unpack_rgb565_rgba(raw + col_off)
                    : [&]() noexcept { std::uint32_t v{}; std::memcpy(&v, raw + col_off, 4u); return v; }();
                out->rgba = d76_shade_dir_mu7(
                    nx, ny, nz,
                    static_cast<float>(c & 0xFFu),
                    static_cast<float>((c >> 8u) & 0xFFu),
                    static_cast<float>((c >> 16u) & 0xFFu),
                    static_cast<float>((c >> 24u) & 0xFFu));
            } else {
                out->rgba = d76_shade_dir_normal(nx, ny, nz, br255, bg255, bb255, ba);
            }
        }
        return true;
    }

    // Fast path 2: Unlit unskinned meshes (GPU transforms by world matrix) with
    // optional RGB565/RGBA8888 vertex color, 8/16/32-bit positions, 0/8/16-bit UVs
    // or env-map reflections. Covers 0x19E, 0x0B1, 0x131, unlit 0x121/0x0A1/0x1A2.
    if (city_vertices && !cpu_lighting_effective &&
        (layout.color_type == 0u || layout.color_type == 4u || layout.color_type == 7u) &&
        layout.position_type >= 1u && layout.position_type <= 3u &&
        (d76_env_map ? (layout.normal_type <= 1u) : (layout.tc_type <= 2u))) {
        const std::uint32_t pos_type = layout.position_type;
        const std::uint32_t col_type = layout.color_type;
        const std::size_t col_off = layout.color_offset;
        const std::uint32_t tc_type = layout.tc_type;
        const std::size_t tc_off = layout.tc_offset;
        const std::size_t norm_off = layout.normal_offset;
        const std::uint32_t norm_type = layout.normal_type;
        const std::uint32_t const_rgba = city_unlit_rgba;
        const float n0 = city_wn[0] * (1.0f / 128.0f), n1 = city_wn[1] * (1.0f / 128.0f), n2 = city_wn[2] * (1.0f / 128.0f);
        const float n3 = city_wn[3] * (1.0f / 128.0f), n4 = city_wn[4] * (1.0f / 128.0f), n5 = city_wn[5] * (1.0f / 128.0f);
        const float n6 = city_wn[6] * (1.0f / 128.0f), n7 = city_wn[7] * (1.0f / 128.0f), n8 = city_wn[8] * (1.0f / 128.0f);
        for (std::size_t i = 0u; i < decode_count; ++i, raw += stride, ++out) {
            const auto *pos = raw + pos_off;
            if (pos_type == 3u) {
                std::memcpy(&out->x, pos, 4u);
                std::memcpy(&out->y, pos + 4u, 4u);
                std::memcpy(&out->z, pos + 8u, 4u);
            } else if (pos_type == 2u) {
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
            if (d76_env_map) {
                float nx, ny, nz;
                if (norm_type == 1u) {
                    const auto *np = raw + norm_off;
                    const float rnx = static_cast<float>(static_cast<std::int8_t>(np[0]));
                    const float rny = static_cast<float>(static_cast<std::int8_t>(np[1]));
                    const float rnz = static_cast<float>(static_cast<std::int8_t>(np[2]));
                    nx = n0 * rnx + n3 * rny + n6 * rnz;
                    ny = n1 * rnx + n4 * rny + n7 * rnz;
                    nz = n2 * rnx + n5 * rny + n8 * rnz;
                } else {
                    nx = city_wn[6]; ny = city_wn[7]; nz = city_wn[8];
                }
                const float l2 = nx * nx + ny * ny + nz * nz;
                if (l2 > 1.0e-30f && std::isfinite(l2)) {
                    const float inv = d76_fast_rsqrt(l2);
                    nx *= inv; ny *= inv; nz *= inv;
                } else {
                    nx = 0.0f; ny = 0.0f; nz = 1.0f;
                }
                out->u = (d76_env_sx * nx + d76_env_sy * ny + d76_env_sz * nz + 1.0f) * 0.5f;
                out->v = (d76_env_tx * nx + d76_env_ty * ny + d76_env_tz * nz + 1.0f) * 0.5f;
            } else if (tc_type == 1u) {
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
            if (col_type == 7u) {
                std::memcpy(&out->rgba, raw + col_off, 4u);
            } else if (col_type == 4u) {
                out->rgba = d76_unpack_rgb565_rgba(raw + col_off);
            } else {
                out->rgba = const_rgba;
            }
        }
        return true;
    }

    // Fast path 3: Skinned animated meshes (cutscene characters, drivers, peds:
    // 0x42A1 2-bone & 0xC2A1 4-bone, up to 8 bones, u8 weights, s8 normals, s8/s16/f32 pos).
    // Pre-multiplies linear R_world * bone[b] once per draw and adds t_world once per
    // vertex -> algebraically exact even when sum(weights) != 1.0!
    if (layout.morph_count == 1u && layout.weight_type == 1u &&
        layout.weight_count >= 1u && layout.weight_count <= 8u &&
        layout.color_type == 0u && layout.normal_type == 1u &&
        layout.position_type >= 1u && layout.position_type <= 3u &&
        (d76_env_map || layout.tc_type <= 2u) &&
        (!cpu_lighting_effective || city_fast_dir_lighting)) {
        const std::uint32_t nbones = layout.weight_count;
        const std::uint32_t pos_type = layout.position_type;
        const std::uint32_t tc_type = layout.tc_type;
        const std::size_t wt_off = layout.weight_offset;
        const std::size_t tc_off = layout.tc_offset;
        const std::size_t norm_off = layout.normal_offset;
        const float pos_scale = pos_type == 2u ? (1.0f / 32768.0f)
            : (pos_type == 1u ? (1.0f / 128.0f) : 1.0f);
        const float w_scale = 1.0f / 128.0f;
        const float pw_scale = pos_scale * w_scale;
        const float nw_scale = (1.0f / 128.0f) * w_scale;

        float bp[8][12];
        float bn[8][9];
        const float *const w = transform.world.data();
        const float twx = cpu_lighting_effective ? w[9] : 0.0f;
        const float twy = cpu_lighting_effective ? w[10] : 0.0f;
        const float twz = cpu_lighting_effective ? w[11] : 0.0f;
        for (std::uint32_t b = 0u; b < nbones; ++b) {
            const float *const bm = transform.bones.data() + b * 12u;
            if (cpu_lighting_effective) {
                for (int c = 0; c < 3; ++c) {
                    const float bx = bm[c * 3 + 0], by = bm[c * 3 + 1], bz = bm[c * 3 + 2];
                    bp[b][c * 3 + 0] = (w[0] * bx + w[3] * by + w[6] * bz) * pw_scale;
                    bp[b][c * 3 + 1] = (w[1] * bx + w[4] * by + w[7] * bz) * pw_scale;
                    bp[b][c * 3 + 2] = (w[2] * bx + w[5] * by + w[8] * bz) * pw_scale;
                }
                const float tx = bm[9], ty = bm[10], tz = bm[11];
                bp[b][9]  = (w[0] * tx + w[3] * ty + w[6] * tz) * w_scale;
                bp[b][10] = (w[1] * tx + w[4] * ty + w[7] * tz) * w_scale;
                bp[b][11] = (w[2] * tx + w[5] * ty + w[8] * tz) * w_scale;
            } else {
                for (int k = 0; k < 9; ++k) bp[b][k] = bm[k] * pw_scale;
                bp[b][9]  = bm[9] * w_scale;
                bp[b][10] = bm[10] * w_scale;
                bp[b][11] = bm[11] * w_scale;
            }
            if (cpu_lighting_effective || d76_env_map) {
                for (int c = 0; c < 3; ++c) {
                    const float bx = bm[c * 3 + 0], by = bm[c * 3 + 1], bz = bm[c * 3 + 2];
                    bn[b][c * 3 + 0] = (city_wn[0] * bx + city_wn[3] * by + city_wn[6] * bz) * nw_scale;
                    bn[b][c * 3 + 1] = (city_wn[1] * bx + city_wn[4] * by + city_wn[7] * bz) * nw_scale;
                    bn[b][c * 3 + 2] = (city_wn[2] * bx + city_wn[5] * by + city_wn[8] * bz) * nw_scale;
                }
            }
        }
        const float br255 = city_base_color.r * 255.0f;
        const float bg255 = city_base_color.g * 255.0f;
        const float bb255 = city_base_color.b * 255.0f;
        const std::uint32_t ba = city_base_alpha_byte;
        const bool need_n = cpu_lighting_effective || d76_env_map;

        for (std::size_t i = 0u; i < decode_count; ++i, raw += stride, ++out) {
            const auto *pos = raw + pos_off;
            float px, py, pz;
            if (pos_type == 2u) {
                std::int16_t sx, sy, sz;
                std::memcpy(&sx, pos, 2u);
                std::memcpy(&sy, pos + 2u, 2u);
                std::memcpy(&sz, pos + 4u, 2u);
                px = static_cast<float>(sx);
                py = static_cast<float>(sy);
                pz = static_cast<float>(sz);
            } else if (pos_type == 1u) {
                px = static_cast<float>(static_cast<std::int8_t>(pos[0]));
                py = static_cast<float>(static_cast<std::int8_t>(pos[1]));
                pz = static_cast<float>(static_cast<std::int8_t>(pos[2]));
            } else {
                std::memcpy(&px, pos, 4u);
                std::memcpy(&py, pos + 4u, 4u);
                std::memcpy(&pz, pos + 8u, 4u);
            }
            float rnx = 0.0f, rny = 0.0f, rnz = 0.0f;
            if (need_n) {
                const auto *np = raw + norm_off;
                rnx = static_cast<float>(static_cast<std::int8_t>(np[0]));
                rny = static_cast<float>(static_cast<std::int8_t>(np[1]));
                rnz = static_cast<float>(static_cast<std::int8_t>(np[2]));
            }
            float ox = twx, oy = twy, oz = twz;
            float nx = 0.0f, ny = 0.0f, nz = 0.0f;
            const auto *wt = raw + wt_off;
            for (std::uint32_t b = 0u; b < nbones; ++b) {
                const std::uint8_t wb_byte = wt[b];
                if (wb_byte == 0u) continue;
                const float wb = static_cast<float>(wb_byte);
                const float *const m = bp[b];
                ox += wb * (m[0] * px + m[3] * py + m[6] * pz + m[9]);
                oy += wb * (m[1] * px + m[4] * py + m[7] * pz + m[10]);
                oz += wb * (m[2] * px + m[5] * py + m[8] * pz + m[11]);
                if (need_n) {
                    const float *const mn = bn[b];
                    nx += wb * (mn[0] * rnx + mn[3] * rny + mn[6] * rnz);
                    ny += wb * (mn[1] * rnx + mn[4] * rny + mn[7] * rnz);
                    nz += wb * (mn[2] * rnx + mn[5] * rny + mn[8] * rnz);
                }
            }
            out->x = ox; out->y = oy; out->z = oz;
            out->w = out->q = out->fog_factor = 1.0f;

            if (need_n) {
                const float l2 = nx * nx + ny * ny + nz * nz;
                if (l2 > 1.0e-30f && std::isfinite(l2)) {
                    const float inv = d76_fast_rsqrt(l2);
                    nx *= inv; ny *= inv; nz *= inv;
                } else {
                    nx = 0.0f; ny = 0.0f; nz = 1.0f;
                }
            }
            if (d76_env_map) {
                out->u = (d76_env_sx * nx + d76_env_sy * ny + d76_env_sz * nz + 1.0f) * 0.5f;
                out->v = (d76_env_tx * nx + d76_env_ty * ny + d76_env_tz * nz + 1.0f) * 0.5f;
            } else if (tc_type == 1u) {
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
            out->rgba = cpu_lighting_effective
                ? d76_shade_dir_normal(nx, ny, nz, br255, bg255, bb255, ba)
                : city_unlit_rgba;
        }
        return true;
    }

    // Fast path 4: 2-target morphed meshes (0x000400B1: u8 TC, RGB565/none color,
    // s8 normal, s8/s16 pos) — vehicle deformation, vehicle chrome reflections
    // (uv=2), foliage & animated props (both unlit and lit mu=0/mu=7!).
    if (layout.morph_count == 2u && layout.weight_type == 0u &&
        (d76_env_map || layout.tc_type == 1u) &&
        (layout.color_type == 0u || layout.color_type == 4u) &&
        layout.normal_type <= 1u &&
        (layout.position_type == 1u || layout.position_type == 2u) &&
        (!cpu_lighting_effective || city_fast_dir_lighting ||
         (city_fast_dir_mu7 && layout.color_type == 4u))) {
        const std::size_t one = layout.one_size;
        const float mw0 = transform.morph_weights[0];
        const float mw1 = transform.morph_weights[1];
        const bool pos16 = layout.position_type == 2u;
        const float pos_scale = pos16 ? (1.0f / 32768.0f) : (1.0f / 128.0f);
        const float tc_scale = 1.0f / 128.0f;
        const std::size_t tc_off = layout.tc_offset;
        const std::size_t col_off = layout.color_offset;
        const std::size_t norm_off = layout.normal_offset;
        const bool has_rgb565 = layout.color_type == 4u;
        const bool use_mu7 = cpu_lighting_effective && city_fast_dir_mu7;
        const float *const w = transform.world.data();
        const float n0 = city_wn[0] * (1.0f / 128.0f), n1 = city_wn[1] * (1.0f / 128.0f), n2 = city_wn[2] * (1.0f / 128.0f);
        const float n3 = city_wn[3] * (1.0f / 128.0f), n4 = city_wn[4] * (1.0f / 128.0f), n5 = city_wn[5] * (1.0f / 128.0f);
        const float n6 = city_wn[6] * (1.0f / 128.0f), n7 = city_wn[7] * (1.0f / 128.0f), n8 = city_wn[8] * (1.0f / 128.0f);
        const float br255 = city_base_color.r * 255.0f;
        const float bg255 = city_base_color.g * 255.0f;
        const float bb255 = city_base_color.b * 255.0f;
        const std::uint32_t ba = city_base_alpha_byte;
        const bool need_n = cpu_lighting_effective || d76_env_map;
        const float ca255 = 255.0f * (mw0 + mw1);
        for (std::size_t i = 0u; i < decode_count; ++i, raw += stride, ++out) {
            const auto *m0 = raw;
            const auto *m1 = raw + one;
            float px, py, pz;
            if (pos16) {
                std::int16_t a0, a1, a2, b0, b1, b2;
                std::memcpy(&a0, m0 + pos_off, 2u); std::memcpy(&a1, m0 + pos_off + 2u, 2u); std::memcpy(&a2, m0 + pos_off + 4u, 2u);
                std::memcpy(&b0, m1 + pos_off, 2u); std::memcpy(&b1, m1 + pos_off + 2u, 2u); std::memcpy(&b2, m1 + pos_off + 4u, 2u);
                px = (static_cast<float>(a0) * mw0 + static_cast<float>(b0) * mw1) * pos_scale;
                py = (static_cast<float>(a1) * mw0 + static_cast<float>(b1) * mw1) * pos_scale;
                pz = (static_cast<float>(a2) * mw0 + static_cast<float>(b2) * mw1) * pos_scale;
            } else {
                px = (static_cast<float>(static_cast<std::int8_t>(m0[pos_off])) * mw0 +
                      static_cast<float>(static_cast<std::int8_t>(m1[pos_off])) * mw1) * pos_scale;
                py = (static_cast<float>(static_cast<std::int8_t>(m0[pos_off + 1u])) * mw0 +
                      static_cast<float>(static_cast<std::int8_t>(m1[pos_off + 1u])) * mw1) * pos_scale;
                pz = (static_cast<float>(static_cast<std::int8_t>(m0[pos_off + 2u])) * mw0 +
                      static_cast<float>(static_cast<std::int8_t>(m1[pos_off + 2u])) * mw1) * pos_scale;
            }
            if (cpu_lighting_effective) {
                out->x = w[0] * px + w[3] * py + w[6] * pz + w[9];
                out->y = w[1] * px + w[4] * py + w[7] * pz + w[10];
                out->z = w[2] * px + w[5] * py + w[8] * pz + w[11];
            } else {
                out->x = px; out->y = py; out->z = pz;
            }
            out->w = out->q = out->fog_factor = 1.0f;

            float nx = 0.0f, ny = 0.0f, nz = 1.0f;
            if (need_n) {
                if (layout.normal_type == 1u) {
                    const float rnx = static_cast<float>(static_cast<std::int8_t>(m0[norm_off])) * mw0 +
                                      static_cast<float>(static_cast<std::int8_t>(m1[norm_off])) * mw1;
                    const float rny = static_cast<float>(static_cast<std::int8_t>(m0[norm_off + 1u])) * mw0 +
                                      static_cast<float>(static_cast<std::int8_t>(m1[norm_off + 1u])) * mw1;
                    const float rnz = static_cast<float>(static_cast<std::int8_t>(m0[norm_off + 2u])) * mw0 +
                                      static_cast<float>(static_cast<std::int8_t>(m1[norm_off + 2u])) * mw1;
                    nx = n0 * rnx + n3 * rny + n6 * rnz;
                    ny = n1 * rnx + n4 * rny + n7 * rnz;
                    nz = n2 * rnx + n5 * rny + n8 * rnz;
                } else {
                    nx = city_wn[6]; ny = city_wn[7]; nz = city_wn[8];
                }
                const float l2 = nx * nx + ny * ny + nz * nz;
                if (l2 > 1.0e-30f && std::isfinite(l2)) {
                    const float inv = d76_fast_rsqrt(l2);
                    nx *= inv; ny *= inv; nz *= inv;
                } else {
                    nx = 0.0f; ny = 0.0f; nz = 1.0f;
                }
            }

            if (d76_env_map) {
                out->u = (d76_env_sx * nx + d76_env_sy * ny + d76_env_sz * nz + 1.0f) * 0.5f;
                out->v = (d76_env_tx * nx + d76_env_ty * ny + d76_env_tz * nz + 1.0f) * 0.5f;
            } else {
                out->u = (static_cast<float>(m0[tc_off]) * mw0 + static_cast<float>(m1[tc_off]) * mw1) * tc_scale;
                out->v = (static_cast<float>(m0[tc_off + 1u]) * mw0 + static_cast<float>(m1[tc_off + 1u]) * mw1) * tc_scale;
            }

            if (use_mu7) {
                const std::uint32_t c0 = d76_unpack_rgb565_rgba(m0 + col_off);
                const std::uint32_t c1 = d76_unpack_rgb565_rgba(m1 + col_off);
                const float cr = static_cast<float>(c0 & 0xFFu) * mw0 + static_cast<float>(c1 & 0xFFu) * mw1;
                const float cg = static_cast<float>((c0 >> 8u) & 0xFFu) * mw0 + static_cast<float>((c1 >> 8u) & 0xFFu) * mw1;
                const float cb = static_cast<float>((c0 >> 16u) & 0xFFu) * mw0 + static_cast<float>((c1 >> 16u) & 0xFFu) * mw1;
                out->rgba = d76_shade_dir_mu7(
                    nx, ny, nz,
                    std::clamp(cr, 0.0f, 255.0f),
                    std::clamp(cg, 0.0f, 255.0f),
                    std::clamp(cb, 0.0f, 255.0f),
                    std::clamp(ca255, 0.0f, 255.0f));
            } else if (cpu_lighting_effective) {
                out->rgba = d76_shade_dir_normal(nx, ny, nz, br255, bg255, bb255, ba);
            } else if (has_rgb565) {
                const std::uint32_t c0 = d76_unpack_rgb565_rgba(m0 + col_off);
                const std::uint32_t c1 = d76_unpack_rgb565_rgba(m1 + col_off);
                const float cr = static_cast<float>(c0 & 0xFFu) * mw0 + static_cast<float>(c1 & 0xFFu) * mw1;
                const float cg = static_cast<float>((c0 >> 8u) & 0xFFu) * mw0 + static_cast<float>((c1 >> 8u) & 0xFFu) * mw1;
                const float cb = static_cast<float>((c0 >> 16u) & 0xFFu) * mw0 + static_cast<float>((c1 >> 16u) & 0xFFu) * mw1;
                out->rgba = d76_round_byte(cr) |
                            (d76_round_byte(cg) << 8u) |
                            (d76_round_byte(cb) << 16u) |
                            (d76_round_byte(ca255) << 24u);
            } else {
                out->rgba = city_unlit_rgba;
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
    if (!d76_env_map) {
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
    }

    Vec3 position = read_vec3_raw(raw + layout.position_offset, layout.position_type);
    std::uint32_t rgba = city_unlit_rgba;
    Color input_color = city_material;
    if (layout.color_type >= 4u) {
        input_color = read_color_raw(raw + layout.color_offset, layout.color_type - 4u);
        rgba = pack_gpu_color(input_color);
    }

    if (cpu_lighting_effective || d76_env_map) {
        const Vec3 raw_n = layout.normal_type != 0u
            ? read_vec3_raw(raw + layout.normal_offset, layout.normal_type)
            : Vec3{0.0f, 0.0f, 1.0f};
        Vec3 normal{
            city_wn[0] * raw_n.x + city_wn[3] * raw_n.y + city_wn[6] * raw_n.z,
            city_wn[1] * raw_n.x + city_wn[4] * raw_n.y + city_wn[7] * raw_n.z,
            city_wn[2] * raw_n.x + city_wn[5] * raw_n.y + city_wn[8] * raw_n.z,
        };
        const float l2 = normal.x * normal.x + normal.y * normal.y + normal.z * normal.z;
        if (l2 > 1.0e-30f && std::isfinite(l2)) {
            const float inv = d76_fast_rsqrt(l2);
            normal.x *= inv; normal.y *= inv; normal.z *= inv;
        } else {
            normal = {0.0f, 0.0f, 1.0f};
        }
        if (d76_env_map) {
            u = (d76_env_sx * normal.x + d76_env_sy * normal.y + d76_env_sz * normal.z + 1.0f) * 0.5f;
            v = (d76_env_tx * normal.x + d76_env_ty * normal.y + d76_env_tz * normal.z + 1.0f) * 0.5f;
        }
        if (cpu_lighting_effective) {
            position = transform_4x3(transform.world, position);
            if (city_fast_dir_lighting) {
                rgba = d76_shade_dir_normal(
                    normal.x, normal.y, normal.z,
                    city_base_color.r * 255.0f, city_base_color.g * 255.0f,
                    city_base_color.b * 255.0f, city_base_alpha_byte);
            } else if (city_fast_dir_mu7) {
                rgba = d76_shade_dir_mu7(
                    normal.x, normal.y, normal.z,
                    static_cast<float>(input_color.r), static_cast<float>(input_color.g),
                    static_cast<float>(input_color.b), static_cast<float>(input_color.a));
            } else {
                rgba = pack_gpu_color(apply_prepared_lighting(input_color, position, normal, prepared_lighting, true));
            }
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
