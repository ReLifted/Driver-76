"""Local build and boot checks for the European PSP release of Driver '76."""
import argparse
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

from disc import BOOT, BUILD, DISC, PROFILE, ROOT, digest, index_disc, prepare, select_iso, verify_image


BIN = BUILD / "native/bin"
EXE = BIN / "PSPNative.exe"
RECOMP = ROOT / ".local/PSPRecomp"
REMOTE = "https://github.com/batatinhafcbatatinha-pixel/PSPRecomp.git"
REVISION = "73d344968e7767322c8fa0d3e5bf740e21541d19"


def execute(*args, **kwargs):
    print("+", *args, flush=True)
    subprocess.run(args, cwd=ROOT, check=True, **kwargs)


def get_framework():
    if not RECOMP.exists():
        execute("git", "init", "-q", RECOMP)
        execute("git", "-C", RECOMP, "remote", "add", "origin", REMOTE)
    if not (RECOMP / ".git").is_dir():
        raise ValueError(f"Revisa la carpeta de dependencia {RECOMP}")
    git = ["git", "-C", RECOMP]
    head = subprocess.run([*git, "rev-parse", "--verify", "--quiet", "HEAD"],
                          capture_output=True, text=True, check=False).stdout.strip()
    if not head:
        execute(*git, "fetch", "--depth=1", "origin", REVISION)
        execute(*git, "checkout", "--detach", REVISION)
    elif head != REVISION:
        raise ValueError(f"La revisión local de PSPRecomp no coincide con {REVISION}")


def compile_target(folder, jobs, targets, *options):
    execute("cmake", "-S", RECOMP, "-B", folder, "-G", "Ninja",
            "-DCMAKE_BUILD_TYPE=Release", "-DPSPRECOMP_BUILD_TESTS=OFF",
            "-DPSPRECOMP_MSVC_MP_JOBS=1", *options)
    # Localized MSVC can print every included header. Keep the full log on disk.
    log = BUILD / f"{folder.name}.log"
    print(f"Compilando {', '.join(targets)} · {log}", flush=True)
    with log.open("wb") as output:
        result = subprocess.run(["cmake", "--build", folder, "--parallel", str(jobs),
                                 "--target", *targets], cwd=ROOT, stdout=output,
                                stderr=subprocess.STDOUT, check=False)
    if result.returncode:
        lines = log.read_text(encoding="utf-8", errors="replace").splitlines()
        print("\n".join(line for line in lines if "error " in line.lower())[:2400])
        raise RuntimeError(f"No se pudo compilar. Consulta {log}")


def build(jobs):
    if not all(shutil.which(x) for x in ("git", "cmake", "ninja", "cl")):
        raise RuntimeError("Usa build.cmd para cargar Visual Studio, CMake y Ninja.")
    get_framework()
    tools = BUILD / "tools"
    compile_target(tools, jobs, ["psp_recomp", "psp_analyze"], "-DPSPRECOMP_PROFILE=")
    report = BUILD / "analysis.json"
    base = PROFILE["load_base"]
    execute(tools / "psp_analyze.exe", BOOT, report, base)
    data = json.loads(report.read_text(encoding="utf-8"))
    if (data["sha256"] != PROFILE["files"][PROFILE["boot"]]["sha256"]
            or data["module"]["name"] != "DriverPSP" or data["relocations"]["invalid"]
            or data["relocations"]["unsupported"]):
        raise ValueError("El ejecutable de PSP no ha superado el análisis.")
    generated = BUILD / "gen"
    # Generate in isolation so a failed run cannot leave partial input for CMake.
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        new = Path(tmp) / "gen"
        execute(tools / "psp_recomp.exe", BOOT, "--auto", new, base, "0x8000")
        if not (new / "generated_registry.cpp").is_file():
            raise ValueError("No se ha generado el registro de funciones.")
        generated.mkdir(exist_ok=True)
        for stale in generated.glob("generated_unit_*.cpp"):
            if not (new / stale.name).exists():
                stale.unlink()
        for src in new.iterdir():
            dst = generated / src.name
            if not dst.exists() or digest(src) != digest(dst):
                src.replace(dst)
    av = RECOMP / "host/third_party/ffmpeg"
    if not all((av / f"lib/{name}.lib").is_file() and list((av / "bin").glob(f"{name}-*.dll"))
               for name in ("avcodec", "avformat", "avutil", "swscale", "swresample")):
        execute(sys.executable, RECOMP / "tools/pspport/fetch_ffmpeg.py")
    compile_target(BUILD / "native", jobs, ["PSPNative"], "-DPSPRECOMP_PROFILE=generic",
                   f"-DCMAKE_PROJECT_INCLUDE={(ROOT / 'cmake/Driver76.cmake').as_posix()}",
                   "-DPSPRECOMP_GENERATED_OPT_LEVEL=1",
                   f"-DGENERIC_GENERATED_DIR={generated.as_posix()}", "-DGENERIC_TITLE=Driver 76")
    print(f"Compilación terminada: {EXE}")


def check_install():
    if not EXE.is_file():
        raise ValueError("Primero ejecuta build.cmd.")
    if not BOOT.is_file() or digest(BOOT) != PROFILE["files"][PROFILE["boot"]]["sha256"]:
        raise ValueError("BOOT.BIN no coincide con la versión compilada. Repite la preparación.")
    for name, info in PROFILE["files"].items():
        file = DISC / name
        if not file.is_file() or file.stat().st_size != info["size"]:
            raise ValueError(f"Archivo ausente o incompleto: {name}")


def reached_vblank(output, code, target):
    # This runtime returns 4 on requested stops as well as on unexpected stops.
    return (code == 4 and f"Runtime stopped: VBlank diagnostic stop at {target}" in output.splitlines()
            and re.search(r"^Functions:\s+[1-9]\d*$", output, re.MULTILINE) is not None
            and "PSPNative error:" not in output)


def smoke(target, timeout):
    check_install()
    run_dir = Path(tempfile.mkdtemp(prefix="boot-", dir=BUILD))
    log = run_dir / "boot.log"
    print(f"Prueba sin ventana · {log}", flush=True)
    env = {**os.environ, "PSPRECOMP_STOP_VBLANK": str(target),
           "PSPRECOMP_IO_DIAG": "1", "PSPRECOMP_HLE_HISTOGRAM": "1",
           "PSPRECOMP_DX12_GE_READBACK": "1", "PSPRECOMP_GE_GPU_DUMP_DIR": str(run_dir),
           "PSPRECOMP_GE_GPU_DUMP_EVERY": str(max(1, target // 6)),
           "PSPRECOMP_TRACE_ON_ERROR": "1", "PSPRECOMP_PORT_INPUT": "0"}
    # Keep diagnostic settings and saved games separate from interactive play.
    with tempfile.TemporaryDirectory(dir=run_dir) as tmp:
        work = Path(tmp)
        for item in [EXE, BIN / "ProperShaders.ini", *BIN.glob("*.dll")]:
            shutil.copyfile(item, work / item.name)
        (work / "PSPNative.ini").write_text(
            "[Display]\nEnabled=false\nFullscreen=false\nResolutionMode=PSP\n"
            "[Rendering]\nBackend=DirectX12\nDX12GEColor=true\nHardwareTransform=true\n"
            "InternalResolutionMode=PSP\nMSAA=1\n"
            "[Audio]\nEnabled=false\n[Diagnostics]\nLogToFile=true\n"
            "LogFile=PSPNative.log\nFlushEveryLine=true\n", encoding="ascii")
        try:
            with log.open("wb") as stream:
                proc = subprocess.run([work / EXE.name, BOOT, DISC], cwd=work, env=env,
                                      stdout=stream, stderr=subprocess.STDOUT, timeout=timeout,
                                      creationflags=subprocess.CREATE_NO_WINDOW)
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
        raise RuntimeError(f"No se alcanzó el objetivo de {target} VBlank. Salida {proc.returncode}.")
    print(f"Se alcanzaron {target} VBlank. Falta validar el contenido de los fotogramas.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["verify", "prepare", "build", "smoke", "run"])
    parser.add_argument("--iso", type=Path)
    parser.add_argument("--jobs", type=int, default=6)
    parser.add_argument("--vblanks", type=int, default=120)
    parser.add_argument("--timeout", type=int, default=45)
    parser.add_argument("--profile-name", default="Jugador",
                        help="Nombre para el teclado virtual al crear un perfil.")
    args = parser.parse_args()
    if min(args.jobs, args.vblanks, args.timeout) < 1:
        parser.error("Se necesitan valores positivos.")
    if not 1 <= len(args.profile_name.strip()) <= 19 or any(
            not c.isprintable() or ord(c) > 0xffff for c in args.profile_name):
        parser.error("Usa un nombre de 1 a 19 caracteres sin caracteres de control ni emojis.")
    if args.action == "verify":
        verify_image(select_iso(args.iso), PROFILE)
    elif args.action in ("prepare", "build"):
        prepare(select_iso(args.iso))
        index_disc()
        if args.action == "build":
            build(args.jobs)
    elif args.action == "smoke":
        smoke(args.vblanks, args.timeout)
    else:
        check_install()
        env = {**os.environ, "DRIVER76_PROFILE_NAME": args.profile_name.strip()}
        return subprocess.call([EXE, BOOT, DISC], cwd=BIN, env=env)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
        sys.exit(f"Error: {error}")
