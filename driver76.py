"""Local build and boot checks for supported PSP releases of Driver '76."""
import argparse
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

from disc import (
    BOOT, BUILD, DISC, PROFILE, PROFILES, ROOT,
    detect_installed_profile, digest, index_disc, prepare, select_iso, verify_image,
)


BIN = BUILD / "native/bin"
EXE = BIN / "PSPNative.exe"
LAUNCHER_DIR = BUILD / "launcher"
LAUNCHER_EXE = LAUNCHER_DIR / "Driver 76 ReLifted.exe"
RECOMP = ROOT / ".local/PSPRecomp"
REMOTE = "https://github.com/batatinhafcbatatinha-pixel/PSPRecomp.git"
REVISION = "73d344968e7767322c8fa0d3e5bf740e21541d19"


def layout_paths(build_name=None):
    base = BUILD / build_name if build_name else BUILD
    disc_dir = base / "disc"
    native_dir = base / "native"
    bin_dir = native_dir / "bin"
    return {
        "base": base,
        "disc": disc_dir,
        "gen": base / "gen",
        "native": native_dir,
        "bin": bin_dir,
        "exe": bin_dir / "PSPNative.exe",
    }


def execute(*args, **kwargs):
    print("+", *args, flush=True)
    subprocess.run(args, cwd=ROOT, check=True, **kwargs)


def get_framework():
    if not RECOMP.exists():
        execute("git", "init", "-q", RECOMP)
        execute("git", "-C", RECOMP, "remote", "add", "origin", REMOTE)
    if not (RECOMP / ".git").is_dir():
        raise ValueError(f"Check the dependency checkout at {RECOMP}")
    git = ["git", "-C", RECOMP]
    head = subprocess.run([*git, "rev-parse", "--verify", "--quiet", "HEAD"],
                          capture_output=True, text=True, check=False).stdout.strip()
    if not head:
        execute(*git, "fetch", "--depth=1", "origin", REVISION)
        execute(*git, "checkout", "--detach", REVISION)
    elif head != REVISION:
        raise ValueError(f"Local PSPRecomp revision does not match {REVISION}")


def compile_target(folder, jobs, targets, *options, log_dir=BUILD):
    execute("cmake", "-S", RECOMP, "-B", folder, "-G", "Ninja",
            "-DCMAKE_BUILD_TYPE=Release", "-DPSPRECOMP_BUILD_TESTS=OFF",
            "-DPSPRECOMP_MSVC_MP_JOBS=1", *options)
    # Localized MSVC can print every included header. Keep the full log on disk.
    log_dir.mkdir(parents=True, exist_ok=True)
    log = log_dir / f"{folder.name}.log"
    print(f"Building {', '.join(targets)} · {log}", flush=True)
    with log.open("wb") as output:
        result = subprocess.run(["cmake", "--build", folder, "--parallel", str(jobs),
                                 "--target", *targets], cwd=ROOT, stdout=output,
                                stderr=subprocess.STDOUT, check=False)
    if result.returncode:
        lines = log.read_text(encoding="utf-8", errors="replace").splitlines()
        print("\n".join(line for line in lines if "error " in line.lower())[:2400])
        raise RuntimeError(f"Build failed. Check {log}")


_LVQ_RE = re.compile(
    rb'\{ const std::uint32_t vfpu_address = ([^\r\n;]+);\r?\n'
    rb'      float vfpu_value\[4\]\{\r?\n'
    rb'        __builtin_bit_cast\(float, aot_mem\.aot_load32\(vfpu_address \+ 0u\)\),\r?\n'
    rb'        __builtin_bit_cast\(float, aot_mem\.aot_load32\(vfpu_address \+ 4u\)\),\r?\n'
    rb'        __builtin_bit_cast\(float, aot_mem\.aot_load32\(vfpu_address \+ 8u\)\),\r?\n'
    rb'        __builtin_bit_cast\(float, aot_mem\.aot_load32\(vfpu_address \+ 12u\)\)\};\r?\n'
    rb'      ctx\.write_vfpu_vector_ct<(\d+)u, 4u>\(vfpu_value\); \}'
)
_SVQ_RE = re.compile(
    rb'\{ float vfpu_value\[4\]\{\}; ctx\.read_vfpu_vector_ct<(\d+)u, 4u>\(vfpu_value\);\r?\n'
    rb'      const std::uint32_t vfpu_address = ([^\r\n;]+);\r?\n'
    rb'      aot_mem\.aot_store32\(vfpu_address \+ 0u, __builtin_bit_cast\(std::uint32_t, vfpu_value\[0\]\)\);\r?\n'
    rb'      aot_mem\.aot_store32\(vfpu_address \+ 4u, __builtin_bit_cast\(std::uint32_t, vfpu_value\[1\]\)\);\r?\n'
    rb'      aot_mem\.aot_store32\(vfpu_address \+ 8u, __builtin_bit_cast\(std::uint32_t, vfpu_value\[2\]\)\);\r?\n'
    rb'      aot_mem\.aot_store32\(vfpu_address \+ 12u, __builtin_bit_cast\(std::uint32_t, vfpu_value\[3\]\)\); \}'
)
_VTFM_RE = re.compile(
    rb'\{ float vfpu_matrix\[16\]\{\}, vfpu_target_raw\[4\]\{\}, vfpu_target\[4\]\{\}, vfpu_result\[4\]\{\};\r?\n'
    rb'      ctx\.read_vfpu_matrix\(vfpu_matrix, (\d+)u, (\d+)u\);\r?\n'
    rb'      ctx\.read_vfpu_vector_ct<(\d+)u, (\d+)u>\(vfpu_target_raw\);\r?\n'
    rb'      constexpr std::uint32_t vfpu_side = (\d+)u;\r?\n'
    rb'      constexpr std::uint32_t vfpu_input_length = (\d+)u;\r?\n'
    rb'      for \(std::uint32_t i = 0; i < 4u; \+\+i\) vfpu_target\[i\] = i < vfpu_input_length \? vfpu_target_raw\[i\] : 0\.0f;\r?\n'
    rb'      if \(vfpu_side - 1u >= vfpu_input_length\) vfpu_target\[vfpu_side - 1u\] = 1\.0f;\r?\n'
    rb'      for \(std::uint32_t row = 0; row \+ 1u < vfpu_side; \+\+row\) \{\r?\n'
    rb'        float sum = 0\.0f;\r?\n'
    rb'        for \(std::uint32_t column = 0; column < vfpu_side; \+\+column\) sum \+= vfpu_matrix\[row \* 4u \+ column\] \* vfpu_target\[column\];\r?\n'
    rb'        vfpu_result\[row\] = sum;\r?\n'
    rb'      \}\r?\n'
    rb'      float vfpu_final_row\[4\]\{vfpu_matrix\[\(vfpu_side - 1u\) \* 4u \+ 0u\], vfpu_matrix\[\(vfpu_side - 1u\) \* 4u \+ 1u\],\r?\n'
    rb'                              vfpu_matrix\[\(vfpu_side - 1u\) \* 4u \+ 2u\], vfpu_matrix\[\(vfpu_side - 1u\) \* 4u \+ 3u\]\};\r?\n'
    rb'      ctx\.apply_vfpu_source_prefix_ct<4u, 0u>\(vfpu_final_row\);\r?\n'
    rb'      ctx\.apply_vfpu_source_prefix_ct<4u, 1u>\(vfpu_target\);\r?\n'
    rb'      for \(std::uint32_t column = 0; column < 4u; \+\+column\) vfpu_result\[vfpu_side - 1u\] \+= vfpu_final_row\[column\] \* vfpu_target\[column\];\r?\n'
    rb'      const std::uint32_t vfpu_destination_prefix = ctx\.vfpu_ctrl\[2\];\r?\n'
    rb'      const std::uint32_t vfpu_last_lane = vfpu_side - 1u;\r?\n'
    rb'      ctx\.vfpu_ctrl\[2\] = \(\(vfpu_destination_prefix & \(1u << 8u\)\) << vfpu_last_lane\) \|\r?\n'
    rb'                         \(\(vfpu_destination_prefix & 3u\) << \(vfpu_last_lane \* 2u\)\);\r?\n'
    rb'      ctx\.write_vfpu_vector_with_destination_prefix\(vfpu_result, (\d+)u, vfpu_side\); \}'
)


def _rewrite_vtfm(match):
    mat, side1, vec, inlen1, side2, inlen2, dst = match.groups()
    if side1 != side2 or inlen1 != inlen2:
        return match.group(0)
    return (b"ctx.execute_vfpu_vtfm_ct<" + dst + b"u, " + mat + b"u, " + vec
            + b"u, " + side1 + b"u, " + inlen1 + b"u>();")


def optimize_register_access(unit):
    """Avoid out-of-line calls under /Ob0 for register indexing, bit_cast, FPU flags, and VFPU ops."""
    # Each generated entry holds the same AllegrexContext& across local jumps
    # and nested calls. Alias the backing arrays, never the register values.
    anchor = b"    std::uint32_t jump_target = 0u;"
    if unit.count(anchor) != 1:
        raise ValueError("Unexpected PSPRecomp unit entry layout")
    prefix, body = unit.split(anchor)
    for bank in (b"gpr", b"fpr"):
        access = b"ctx." + bank + b"["
        if access in body:
            prefix += b"    auto *const d76_" + bank + b" = ctx." + bank + b".data();\n"
            body = body.replace(access, b"d76_" + bank + b"[")
    body = body.replace(b"std::bit_cast<std::uint32_t>(", b"__builtin_bit_cast(std::uint32_t, ")
    body = body.replace(b"std::bit_cast<float>(", b"__builtin_bit_cast(float, ")
    body = body.replace(b"ctx.fpu_condition()", b"((ctx.fcr31 & 0x800000u) != 0u)")
    if b"vfpu_value[4]{" in body:
        body = _LVQ_RE.sub(
            rb"{ const std::uint32_t vfpu_address = \1;\n"
            rb"      float vfpu_value[4]; aot_mem.aot_load128(vfpu_address, vfpu_value);\n"
            rb"      ctx.write_vfpu_vector_ct<\2u, 4u>(vfpu_value); }",
            body,
        )
    if b"vfpu_value[4]{}; ctx.read_vfpu_vector_ct<" in body:
        body = _SVQ_RE.sub(
            rb"{ float vfpu_value[4]; ctx.read_vfpu_vector_ct<\1u, 4u>(vfpu_value);\n"
            rb"      const std::uint32_t vfpu_address = \2;\n"
            rb"      aot_mem.aot_store128(vfpu_address, vfpu_value); }",
            body,
        )
    if b"ctx.read_vfpu_matrix(" in body:
        body = _VTFM_RE.sub(_rewrite_vtfm, body)
    return prefix + anchor + body


def build(jobs, avx2=True, profile=None, build_name=None):
    if not all(shutil.which(x) for x in ("git", "cmake", "ninja", "cl")):
        raise RuntimeError("Run build.cmd to load Visual Studio, CMake, and Ninja.")
    paths = layout_paths(build_name)
    paths["base"].mkdir(parents=True, exist_ok=True)
    if profile is None:
        profile = detect_installed_profile(paths["disc"])
    boot = paths["disc"] / profile["boot"]
    get_framework()
    tools = BUILD / "tools"
    compile_target(tools, jobs, ["psp_recomp", "psp_analyze"], "-DPSPRECOMP_PROFILE=")
    report = paths["base"] / "analysis.json"
    base = profile["load_base"]
    execute(tools / "psp_analyze.exe", boot, report, base)
    data = json.loads(report.read_text(encoding="utf-8"))
    if (data["sha256"] != profile["files"][profile["boot"]]["sha256"]
            or data["module"]["name"] != "DriverPSP" or data["relocations"]["invalid"]
            or data["relocations"]["unsupported"]):
        raise ValueError("PSP executable failed static analysis.")
    generated = paths["gen"]
    # Generate in isolation so a failed run cannot leave partial input for CMake.
    with tempfile.TemporaryDirectory(dir=paths["base"]) as tmp:
        new = Path(tmp) / "gen"
        execute(tools / "psp_recomp.exe", boot, "--auto", new, base, "0x1000")
        if not (new / "generated_registry.cpp").is_file():
            raise ValueError("Failed to generate the recompiled function registry.")
        generated.mkdir(exist_ok=True)
        for stale in generated.glob("generated_unit_*.cpp"):
            if not (new / stale.name).exists():
                stale.unlink()
        for src in new.iterdir():
            dst = generated / src.name
            if src.match("generated_unit_*.cpp"):
                src.write_bytes(optimize_register_access(src.read_bytes()))
            if not dst.exists() or digest(src) != digest(dst):
                src.replace(dst)
    av = RECOMP / "host/third_party/ffmpeg"
    if not all((av / f"lib/{name}.lib").is_file() and list((av / "bin").glob(f"{name}-*.dll"))
               for name in ("avcodec", "avformat", "avutil", "swscale", "swresample")):
        execute(sys.executable, RECOMP / "tools/pspport/fetch_ffmpeg.py")
    compile_target(paths["native"], jobs, ["PSPNative"], "-DPSPRECOMP_PROFILE=generic",
                   f"-DCMAKE_PROJECT_INCLUDE={(ROOT / 'cmake/Driver76.cmake').as_posix()}",
                   f"-DDRIVER76_DISC_ID={profile['id']}",
                   "-DPSPRECOMP_GENERATED_OPT_LEVEL=2",
                   f"-DPSPRECOMP_NATIVE_AVX2={'ON' if avx2 else 'OFF'}",
                   f"-DGENERIC_GENERATED_DIR={generated.as_posix()}", "-DGENERIC_TITLE=Driver 76",
                   log_dir=paths["base"])
    build_launcher(jobs)
    print(f"Build completed ({profile['id']}): {paths['exe']}")
    print(f"Launcher built:  {LAUNCHER_EXE}")


def build_launcher(jobs):
    execute("cmake", "-S", ROOT / "launcher", "-B", LAUNCHER_DIR, "-G", "Ninja",
            "-DCMAKE_BUILD_TYPE=Release")
    log = BUILD / "launcher.log"
    print(f"Building Driver 76 ReLifted launcher · {log}", flush=True)
    with log.open("wb") as output:
        result = subprocess.run(["cmake", "--build", LAUNCHER_DIR, "--parallel", str(jobs)],
                                cwd=ROOT, stdout=output, stderr=subprocess.STDOUT, check=False)
    if result.returncode:
        lines = log.read_text(encoding="utf-8", errors="replace").splitlines()
        print("\n".join(line for line in lines if "error " in line.lower())[:2400])
        raise RuntimeError(f"Launcher build failed. Check {log}")


def check_install(build_name=None):
    paths = layout_paths(build_name)
    if not paths["exe"].is_file():
        raise ValueError("Run build.cmd first.")
    profile = detect_installed_profile(paths["disc"])
    for name, info in profile["files"].items():
        file = paths["disc"] / name
        if not file.is_file() or file.stat().st_size != info["size"]:
            raise ValueError(f"Missing or incomplete disc file: {name}")
    return profile, paths


def reached_vblank(output, code, target):
    # This runtime returns 4 on requested stops as well as on unexpected stops.
    return (code == 4 and f"Runtime stopped: VBlank diagnostic stop at {target}" in output.splitlines()
            and re.search(r"^Functions:\s+[1-9]\d*$", output, re.MULTILINE) is not None
            and "PSPNative error:" not in output)


def check_frames(folder, output):
    """Reject blank, frozen or truncated GPU captures on the startup test."""
    header = b"P6\n480 272\n255\n"
    frames = set()
    for path in folder.glob("gpu_*.ppm"):
        data = path.read_bytes()
        if not data.startswith(header) or len(data) != len(header) + 480 * 272 * 3:
            raise ValueError(f"Incomplete or unexpected GPU capture format: {path.name}")
        pixels = data[len(header):]
        if len(set(pixels)) > 3:
            frames.add(pixels)
    if len(frames) < 2:
        raise ValueError("Expected at least two distinct non-blank GPU captures.")
    if not re.search(r"^\[mpeg\] decoded frame=[1-9]", output, re.MULTILINE):
        raise ValueError("Opening movie decoding was not observed.")
    return len(frames)


def check_profile(work, name, disc_id="ULES00740"):
    save = work / f"SAVEDATA/{disc_id}001/00000000.000"
    if not save.is_file() or save.stat().st_size != 41312:
        raise ValueError("Disposable test profile was not saved completely.")
    with save.open("rb") as stream:
        if not stream.read(40).startswith((name + "\0").encode("utf-16le")):
            raise ValueError("Entered profile name was not written to the test save.")


def check_gameplay(output):
    """Require hardware-transformed 3D draws, ATRAC3 decode and clean disc reads."""
    if not re.search(r"^GE DirectX12:.*\bhw_draws=[1-9]\d*\b", output, re.MULTILINE):
        raise ValueError("No hardware-transformed DirectX 12 3D draws were recorded.")
    if not re.search(r'^\[atrac\] decoder opened id-source="[^"]+\.at3"', output, re.MULTILINE):
        raise ValueError("ATRAC3 audio decoding was not observed.")
    if not re.search(r"^\[disc-read-summary\] .*zero_filled=0 .*open_failures=0\b", output, re.MULTILINE):
        raise ValueError("Incomplete reads or open failures detected while loading the world.")


def smoke(target, timeout, profile=False, gameplay=False, name="Player", language="en", build_name=None):
    disc_profile, paths = check_install(build_name)
    exe = paths["exe"]
    bin_dir = paths["bin"]
    disc_dir = paths["disc"]
    boot = disc_dir / disc_profile["boot"]
    if gameplay:
        target = 4600
        timeout = max(timeout, 150)
    elif profile:
        target = 3450
    run_dir = Path(tempfile.mkdtemp(prefix="boot-", dir=paths["base"]))
    log = run_dir / "boot.log"
    print(f"Headless check ({disc_profile['id']}) · {log}", flush=True)
    env = {**os.environ, "PSPRECOMP_STOP_VBLANK": str(target), "PSPRECOMP_MPEG_DIAG": "1",
           "PSPRECOMP_ATRAC_DIAG": "1", "PSPRECOMP_IO_DIAG": "1", "PSPRECOMP_HLE_HISTOGRAM": "1",
           "PSPRECOMP_DX12_GE_READBACK": "1", "PSPRECOMP_GE_GPU_DUMP_DIR": str(run_dir),
           "PSPRECOMP_GE_GPU_DUMP_EVERY": str(max(1, target // 6)),
           "PSPRECOMP_TRACE_ON_ERROR": "1", "PSPRECOMP_PORT_INPUT": "0",
           "DRIVER76_LANGUAGE": language}
    if profile or gameplay:
        # A fresh virtual stick opens the profile chooser after the warning.
        # Confirm, move down to Create, accept the name, then confirm saving.
        # In gameplay mode, also press Continue and skip the intro movie into 3D NYC.
        env = {k: v for k, v in env.items() if not k.startswith("PSPRECOMP_CTRL_PULSE")
               and k != "PSPRECOMP_PAD_FILE"}
        env.update(PSPRECOMP_FRAME_LIMIT="0", DRIVER76_PROFILE_NAME=name)
        pulses = [("", 2500, "0x4000"), ("2", 2880, "0x40"),
                  ("3", 3080, "0x4000"), ("4", 3340, "0x4000")]
        if gameplay:
            pulses.extend([("5", 3610, "0x4000"), ("6", 3900, "0x4000")])
        for suffix, start, button in pulses:
            prefix = "PSPRECOMP_CTRL_PULSE" + suffix
            env[prefix + "_BUTTONS"] = button
            env[prefix + "_START_VBLANK"] = str(start)
            env[prefix + "_END_VBLANK"] = str(start + 10)
    # Keep diagnostic settings and saved games separate from interactive play.
    with tempfile.TemporaryDirectory(dir=run_dir) as tmp:
        work = Path(tmp)
        for item in [exe, bin_dir / "ProperShaders.ini", *bin_dir.glob("*.dll")]:
            shutil.copyfile(item, work / item.name)
        (work / "PSPNative.ini").write_text(
            "[Display]\nEnabled=false\nFullscreen=false\nResolutionMode=PSP\n"
            "[Rendering]\nBackend=DirectX12\nDX12GEColor=true\nHardwareTransform=true\n"
            "InternalResolutionMode=PSP\nMSAA=1\n"
            "[Audio]\nEnabled=false\n[Diagnostics]\nLogToFile=true\n"
            "LogFile=PSPNative.log\nFlushEveryLine=true\n", encoding="ascii")
        try:
            with log.open("wb") as stream:
                proc = subprocess.run([work / exe.name, boot, disc_dir], cwd=work, env=env,
                                      stdout=stream, stderr=subprocess.STDOUT, timeout=timeout,
                                      creationflags=subprocess.CREATE_NO_WINDOW)
        except subprocess.TimeoutExpired as error:
            raise RuntimeError(f"Timed out after {timeout}s. Check {log}") from error
        finally:
            if (work / "PSPNative.log").is_file():
                shutil.copyfile(work / "PSPNative.log", run_dir / "runtime.log")
            if (work / "PSPNative_crash.txt").is_file():
                shutil.copyfile(work / "PSPNative_crash.txt", run_dir / "crash.txt")
        output = log.read_text(encoding="utf-8", errors="replace")
        for line in output.splitlines():
            if line.startswith(("Runtime stopped:", "GE DirectX12:", "PSPNative error:", "Functions:")):
                print(line)
        if not reached_vblank(output, proc.returncode, target):
            raise RuntimeError(f"Did not reach target {target} VBlanks (exit code {proc.returncode}).")
        if target >= 120:
            frames = check_frames(run_dir, output)
            print(f"Opening video decoded and {frames} distinct non-blank captures verified.")
        if profile or gameplay:
            check_profile(work, name, disc_profile["id"])
            print("Disposable profile verified, including UTF-16LE name.")
        if gameplay:
            check_gameplay(output)
            print("Hardware-transformed DirectX 12 3D rendering and ATRAC3 audio verified.")
    print(f"Reached {target} VBlanks.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["verify", "prepare", "build", "smoke", "run"])
    parser.add_argument("--iso", type=Path)
    parser.add_argument("--jobs", type=int, default=6)
    checks = parser.add_mutually_exclusive_group()
    checks.add_argument("--vblanks", type=int, default=120)
    checks.add_argument("--test-profile", action="store_true",
                        help="Dismiss the warning, create and verify a disposable profile at 3450 VBlanks.")
    checks.add_argument("--test-gameplay", action="store_true",
                        help="Create a profile, skip the intro and verify 3D rendering and ATRAC3 audio at 4600 VBlanks.")
    parser.add_argument("--timeout", type=int, default=90)
    parser.add_argument("--profile-name", default="Player",
                        help="Profile name supplied to the PSP on-screen keyboard.")
    parser.add_argument("--language", choices=["en", "es", "fr", "de", "it"], default="en",
                        help="PSP system language (default: en; USA supports en/fr/es).")
    parser.add_argument("--direct", action="store_true",
                        help="Launch PSPNative.exe directly instead of opening Driver 76 ReLifted.exe.")
    parser.add_argument("--no-avx2", action="store_true",
                        help="Disable /arch:AVX2 code generation for older pre-Haswell CPUs.")
    parser.add_argument("--build-name", default=None,
                        help="Optional subdirectory under build/ (e.g. 'usa') for an isolated edition build.")
    args = parser.parse_args()
    if args.build_name and not re.fullmatch(r"[A-Za-z0-9_-]+", args.build_name):
        parser.error("--build-name must contain only letters, digits, underscores, or hyphens.")
    if (args.test_profile or args.test_gameplay) and args.action != "smoke":
        parser.error("--test-profile and --test-gameplay require the smoke action.")
    if min(args.jobs, args.vblanks, args.timeout) < 1:
        parser.error("Numeric options must be positive.")
    if not 1 <= len(args.profile_name.strip()) <= 19 or any(
            not c.isprintable() or ord(c) > 0xffff for c in args.profile_name):
        parser.error("Use a profile name of 1 to 19 printable BMP characters.")
    if args.action == "verify":
        verify_image(select_iso(args.iso))
    elif args.action in ("prepare", "build"):
        paths = layout_paths(args.build_name)
        paths["base"].mkdir(parents=True, exist_ok=True)
        matched = prepare(select_iso(args.iso), dest=paths["disc"])
        index_disc(disc_dir=paths["disc"], build_dir=paths["base"])
        if args.action == "build":
            build(args.jobs, avx2=not args.no_avx2, profile=matched, build_name=args.build_name)
    elif args.action == "smoke":
        smoke(args.vblanks, args.timeout, args.test_profile, args.test_gameplay,
              args.profile_name.strip(), args.language, build_name=args.build_name)
    else:
        disc_profile, paths = check_install(args.build_name)
        if not args.direct and not args.build_name and LAUNCHER_EXE.is_file():
            return subprocess.call([LAUNCHER_EXE], cwd=ROOT)
        env = {**os.environ, "DRIVER76_PROFILE_NAME": args.profile_name.strip(),
               "DRIVER76_LANGUAGE": args.language}
        boot = paths["disc"] / disc_profile["boot"]
        return subprocess.call([paths["exe"], boot, paths["disc"]], cwd=paths["bin"], env=env)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
        sys.exit(f"Error: {error}")
