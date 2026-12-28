import unittest
import tempfile
from pathlib import Path

import driver76 as port


class BootTests(unittest.TestCase):
    def test_register_aliases_keep_reads_and_writes_on_live_context(self):
        source = (b"namespace psprecomp {\n"
                  b"    std::uint32_t jump_target = 0u;\n"
                  b"    ctx.gpr[4] = ctx.gpr[3];\n    call(ctx);\n"
                  b"    ctx.fpr[0] = std::bit_cast<float>(ctx.gpr[4]);\n"
                  b"    ctx.gpr[5] = std::bit_cast<std::uint32_t>(ctx.fpr[0]);\n"
                  b"    if (ctx.fpu_condition()) return;\n")
        result = port.optimize_register_access(source)
        self.assertIn(b"d76_gpr = ctx.gpr.data();", result)
        self.assertIn(b"d76_fpr = ctx.fpr.data();", result)
        self.assertIn(b"d76_gpr[4] = d76_gpr[3];\n    call(ctx);\n"
                      b"    d76_fpr[0] = __builtin_bit_cast(float, d76_gpr[4]);\n"
                      b"    d76_gpr[5] = __builtin_bit_cast(std::uint32_t, d76_fpr[0]);\n"
                      b"    if (((ctx.fcr31 & 0x800000u) != 0u)) return;", result)
        self.assertEqual(port.optimize_register_access(result), result)
        for invalid in (b"", source + source):
            with self.assertRaises(ValueError):
                port.optimize_register_access(invalid)

    def test_vfpu_load_store_and_vtfm_rewrites_are_idempotent(self):
        source = (
            b"namespace psprecomp {\n"
            b"    std::uint32_t jump_target = 0u;\n"
            b"    { const std::uint32_t vfpu_address = ctx.gpr[29] + static_cast<std::uint32_t>(80);\n"
            b"      float vfpu_value[4]{\n"
            b"        std::bit_cast<float>(aot_mem.aot_load32(vfpu_address + 0u)),\n"
            b"        std::bit_cast<float>(aot_mem.aot_load32(vfpu_address + 4u)),\n"
            b"        std::bit_cast<float>(aot_mem.aot_load32(vfpu_address + 8u)),\n"
            b"        std::bit_cast<float>(aot_mem.aot_load32(vfpu_address + 12u))};\n"
            b"      ctx.write_vfpu_vector_ct<18u, 4u>(vfpu_value); }\n"
            b"    { float vfpu_value[4]{}; ctx.read_vfpu_vector_ct<15u, 4u>(vfpu_value);\n"
            b"      const std::uint32_t vfpu_address = ctx.gpr[29] + static_cast<std::uint32_t>(1264);\n"
            b"      aot_mem.aot_store32(vfpu_address + 0u, std::bit_cast<std::uint32_t>(vfpu_value[0]));\n"
            b"      aot_mem.aot_store32(vfpu_address + 4u, std::bit_cast<std::uint32_t>(vfpu_value[1]));\n"
            b"      aot_mem.aot_store32(vfpu_address + 8u, std::bit_cast<std::uint32_t>(vfpu_value[2]));\n"
            b"      aot_mem.aot_store32(vfpu_address + 12u, std::bit_cast<std::uint32_t>(vfpu_value[3])); }\n"
            b"    { float vfpu_matrix[16]{}, vfpu_target_raw[4]{}, vfpu_target[4]{}, vfpu_result[4]{};\n"
            b"      ctx.read_vfpu_matrix(vfpu_matrix, 32u, 3u);\n"
            b"      ctx.read_vfpu_vector_ct<18u, 3u>(vfpu_target_raw);\n"
            b"      constexpr std::uint32_t vfpu_side = 3u;\n"
            b"      constexpr std::uint32_t vfpu_input_length = 3u;\n"
            b"      for (std::uint32_t i = 0; i < 4u; ++i) vfpu_target[i] = i < vfpu_input_length ? vfpu_target_raw[i] : 0.0f;\n"
            b"      if (vfpu_side - 1u >= vfpu_input_length) vfpu_target[vfpu_side - 1u] = 1.0f;\n"
            b"      for (std::uint32_t row = 0; row + 1u < vfpu_side; ++row) {\n"
            b"        float sum = 0.0f;\n"
            b"        for (std::uint32_t column = 0; column < vfpu_side; ++column) sum += vfpu_matrix[row * 4u + column] * vfpu_target[column];\n"
            b"        vfpu_result[row] = sum;\n"
            b"      }\n"
            b"      float vfpu_final_row[4]{vfpu_matrix[(vfpu_side - 1u) * 4u + 0u], vfpu_matrix[(vfpu_side - 1u) * 4u + 1u],\n"
            b"                              vfpu_matrix[(vfpu_side - 1u) * 4u + 2u], vfpu_matrix[(vfpu_side - 1u) * 4u + 3u]};\n"
            b"      ctx.apply_vfpu_source_prefix_ct<4u, 0u>(vfpu_final_row);\n"
            b"      ctx.apply_vfpu_source_prefix_ct<4u, 1u>(vfpu_target);\n"
            b"      for (std::uint32_t column = 0; column < 4u; ++column) vfpu_result[vfpu_side - 1u] += vfpu_final_row[column] * vfpu_target[column];\n"
            b"      const std::uint32_t vfpu_destination_prefix = ctx.vfpu_ctrl[2];\n"
            b"      const std::uint32_t vfpu_last_lane = vfpu_side - 1u;\n"
            b"      ctx.vfpu_ctrl[2] = ((vfpu_destination_prefix & (1u << 8u)) << vfpu_last_lane) |\n"
            b"                         ((vfpu_destination_prefix & 3u) << (vfpu_last_lane * 2u));\n"
            b"      ctx.write_vfpu_vector_with_destination_prefix(vfpu_result, 15u, vfpu_side); }\n"
        )
        result = port.optimize_register_access(source)
        self.assertIn(b"aot_mem.aot_load128(vfpu_address, vfpu_value);", result)
        self.assertIn(b"aot_mem.aot_store128(vfpu_address, vfpu_value);", result)
        self.assertIn(b"ctx.execute_vfpu_vtfm_ct<15u, 32u, 18u, 3u, 3u>();", result)
        self.assertIn(b"{ const std::uint32_t vfpu_address = d76_gpr[29] + static_cast<std::uint32_t>(80);", result)
        self.assertEqual(port.optimize_register_access(result), result)

    def test_runtime_diagnostic_must_be_explicit(self):
        good = "Functions: 42\nRuntime stopped: VBlank diagnostic stop at 120\n"
        self.assertTrue(port.reached_vblank(good, 4, 120))
        self.assertFalse(port.reached_vblank(good, 4, 12))
        self.assertFalse(port.reached_vblank(good, 1, 120))
        self.assertFalse(port.reached_vblank(good.replace("42", "0"), 4, 120))
        self.assertFalse(port.reached_vblank("Runtime stopped: Missing HLE import", 4, 120))

    def test_require_distinct_complete_frames_and_video_decode(self):
        prefix = b"P6\n480 272\n255\n"
        log = "[mpeg] decoded frame=30 destination=0\n"
        a = prefix + bytes(range(6)) * (480 * 272 // 2)
        b = prefix + bytes(reversed(range(6))) * (480 * 272 // 2)
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp)
            (path / "gpu_1.ppm").write_bytes(a)
            for other in (prefix + bytes(480 * 272 * 3), a, b[:-1]):
                (path / "gpu_2.ppm").write_bytes(other)
                with self.assertRaises(ValueError):
                    port.check_frames(path, log)
            (path / "gpu_2.ppm").write_bytes(b)
            with self.assertRaises(ValueError):
                port.check_frames(path, "")
            self.assertEqual(port.check_frames(path, log), 2)

    def test_profile_requires_the_entered_name_and_complete_file(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp)
            for disc_id in ("ULES00740", "ULUS10235"):
                save = path / f"SAVEDATA/{disc_id}001/00000000.000"
                save.parent.mkdir(parents=True)
                name = "Álex"
                save.write_bytes(name.encode("utf-16le"))
                with self.assertRaises(ValueError):
                    port.check_profile(path, name, disc_id)
                save.write_bytes(save.read_bytes().ljust(41312, b"\0"))
                port.check_profile(path, name, disc_id)
                with self.assertRaises(ValueError):
                    port.check_profile(path, name[:-1], disc_id)

    def test_gameplay_requires_hw_draws_atrac_and_clean_reads(self):
        good = (
            '[atrac] decoder opened id-source="C:\\audio\\830973952.at3" sample=0\n'
            '[disc-read-summary] from_files=26352445 zero_filled=0 short_reads=0 open_failures=0\n'
            'GE DirectX12: frames=4225 draws=5673264 hw_draws=4326158 pipelines=20\n'
        )
        port.check_gameplay(good)
        for broken in (
            good.replace("hw_draws=4326158", "hw_draws=0"),
            good.replace("830973952.at3", ""),
            good.replace("zero_filled=0", "zero_filled=12"),
            good.replace("open_failures=0", "open_failures=1"),
        ):
            with self.assertRaises(ValueError):
                port.check_gameplay(broken)
