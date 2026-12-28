<div align="center">

<img alt="Driver ’76 ReLifted" src="assets/driver76-logo.png" width="440">

# Driver ’76 ReLifted

**Native Windows x64 recompilation of Driver ’76 (2007, PSP)**

*DirectX 12 · Unlimited FPS · Mouse and gamepad controls · Offline achievements*

[![Windows x64](https://img.shields.io/badge/Platform-Windows%2010%2F11%20x64-0078D6?style=for-the-badge&logo=windows)](https://github.com/ReLifted/Driver-76/releases/latest)
[![DirectX 12](https://img.shields.io/badge/Renderer-DirectX%2012-AC162C?style=for-the-badge)](#performance--benchmarks)
[![Offline](https://img.shields.io/badge/Gameplay-Offline-2EA043?style=for-the-badge)](#getting-started)
[![License: GPL v3](https://img.shields.io/badge/License-GPLv3-blue?style=for-the-badge)](LICENSE)

[Screenshots](#screenshots) · [Performance](#performance--benchmarks) · [Getting Started](#getting-started) · [Launcher & Controls](#launcher-controls--overlays) · [Achievements](#local-achievements) · [Building](#build-from-source)

</div>

---

**Driver ’76 ReLifted** uses [PSPRecomp](https://github.com/batatinhafcbatatinha-pixel/PSPRecomp) to translate the PSP executable (Europe `ULES-00740` v1.01 or USA `ULUS-10235` v1.01) to C++20 ahead of time. The Windows build uses a native DirectX 12 renderer, SDL3 gamepad input, and FFmpeg for PMF video and ATRAC3 audio.

> [!IMPORTANT]
> The project supplies the source code and tools. You supply the game files. Gameplay and achievements work offline after import.

---

## Screenshots

Captured in-game at **1920 × 1080** with native DirectX 12 and uncapped FPS (`F3` performance HUD visible in the top-left corner):

| Manhattan night chase (376.7 FPS · 2.65 ms) | Daytime NYC & pedestrians (215.6 FPS · 4.64 ms) |
| :---: | :---: |
| ![Manhattan night chase with Performance overlay](assets/screenshots/manhattan-night-chase.png) | ![Daytime NYC skyline and pedestrians with Performance overlay](assets/screenshots/nyc-skyline-driving.png) |
| **Bridge & foliage (290.6 FPS · 3.44 ms)** | **On-foot action in Manhattan (225.0 FPS · 4.45 ms)** |
| ![Stone archway bridge driving with Performance overlay](assets/screenshots/stone-bridge-driving.png) | ![On-foot night action in Manhattan with Performance overlay](assets/screenshots/manhattan-on-foot.png) |

---

## Performance & Benchmarks

**Unlimited** is the default FPS setting. Press **F3** to toggle the performance overlay, or set a frame limit under **Graphics**.

### Uncapped FPS (Unlimited frame limit — default PC preset, 1920 × 1080)

| Scenario | Min FPS | Average FPS | Peak FPS | Avg. Frame Time | Speedup vs. PSP (30 FPS) |
| --- | ---: | ---: | ---: | ---: | ---: |
| **Menus / boot** | 764 FPS | **~880 FPS** | 999 FPS | ~1.1 ms | **29.3x** |
| **Manhattan night chase** | 190 FPS | **290 FPS** | 377 FPS | ~3.4 ms | **9.7x** |
| **Suburbs & bridge driving** | 200 FPS | **270 FPS** | 314 FPS | ~3.7 ms | **9.0x** |
| **NYC highway & city driving** | 190 FPS | **265 FPS** | 315 FPS | ~3.8 ms | **8.8x** |
| **In-engine cutscenes** | 164 FPS | **230 FPS** | 276 FPS | ~4.3 ms | **7.7x** |
| **On-foot action (Manhattan night)** | 190 FPS | **220 FPS** | 240 FPS | ~4.5 ms | **7.3x** |

### Captured screenshot breakdown (1920 × 1080)

| Scenario | FPS | Frame Time | CPU Draws | GPU Time | Speedup vs. PSP (30 FPS) |
| --- | ---: | ---: | ---: | ---: | ---: |
| **Menus / boot** | **764–999 FPS** | ~1.0–1.3 ms | — | — | **25.5–33.3x** |
| **Manhattan night chase** | **376.7 FPS** | 2.65 ms | 4.99 ms | 0.64 ms | **12.6x** |
| **Bridge & foliage driving** | **290.6 FPS** | 3.44 ms | 2.92 ms | 0.40 ms | **9.7x** |
| **NYC highway driving** | **265.4 FPS** | 3.77 ms | 4.19 ms | 0.48 ms | **8.8x** |
| **On-foot action (Manhattan night)** | **225.0 FPS** | 4.45 ms | 4.07 ms | 0.51 ms | **7.5x** |
| **Daytime NYC & pedestrians** | **215.6 FPS** | 4.64 ms | 4.12 ms | 0.47 ms | **7.2x** |

### Optimization comparison (1920 × 1080, diagnostics enabled)

| Benchmark | Before optimization | After optimization | Avg. frame time after | Gain |
| --- | ---: | ---: | ---: | ---: |
| NYC driving (with SMAA, earlier baseline) | 101.4 FPS | **165.4 FPS** | 6.05 ms | +63.1% |
| In-engine cutscene (with SMAA, earlier baseline) | 116.8 FPS | **156.7 FPS** | 6.38 ms | +34.2% |
| 3D NYC headless (1080p, MSAA 1x, AF 16x, full diag) | 186.7 avg / 193.2 med FPS | **245.0 avg / 257.8 med FPS** | 4.08 ms (3.88 ms med) | **+31.2% / +33.4%** |
| 3D NYC headless (1080p, MSAA 1x, AF 16x, clean realtime) | — | **268.5 avg / 273.6 med FPS** (282.1 peak) | ~3.66 ms med | — |

Key performance features enabled by default:
- **Asynchronous GE execution (`PSPRECOMP_GE_ASYNC`)**: overlaps PSP display-list execution on a dedicated worker thread with guest CPU work (`0.0 ms` median wait in 3D NYC). Set `PSPRECOMP_GE_ASYNC=0` to force synchronous execution.
- **Direct GPU packed vertex shaders (`0x0121` / `0x00A1`)**: uploads raw 12-byte and 8-byte PSP world geometry directly to DirectX 12 with GPU world transform and 2-light directional shading (`PSNR = 56.49 dB`, 99.81% channel parity). Set `DRIVER76_PACKED_GPU=0` to fall back to CPU vertex decoding.
- **DirectX 12 & GE fast paths**: triple buffering, dedicated opaque pixel shader (`PSMainOpaque` without `discard` for Early-Z/Hi-Z), sequential GE state-register burst loop, SSE2 4-wide bounding-box culling, fast T4/T8/RGBA8888 texture decoders, and cached view-projection/viewport transforms.
- **AVX2 & AOT VFPU codegen**: Release builds compile with `/arch:AVX2`, 128-bit `aot_load128`/`aot_store128` (`lv.q`/`sv.q`), compile-time `execute_vfpu_vtfm_ct` (`VTFM`/`VHTFM`), and streamlined indirect-call/HLE dispatch.

Actual performance depends on your hardware, settings, and scene.

---

## Key Features

| Feature | Details |
| --- | --- |
| **Native rendering** | DirectX 12 with internal resolutions up to 4K, FSR or DLSS upscaling, MSAA, SMAA, anisotropic filtering, VSync, and GPU selection. |
| **Shared ReLifted Launcher** | Open Driver ’76 from ReLifted Launcher to manage graphics, control profiles (keyboard/mouse and gamepad), save slots, and language settings. |
| **Customizable PC controls** | Mouse camera on foot and in vehicles, remappable keyboard controls, Xbox/PlayStation/generic gamepad support, and live-switching on-screen button prompts (PlayStation, Xbox/non-Sony, or Keyboard & Mouse). Select the original PSP layout or modern trigger controls. |
| **Save slots and languages** | Separate playthroughs and support for English, Spanish, French, German, and Italian (Europe) or English, French, and Spanish (USA). |
| **Local achievements** | 18 offline achievements with in-game notifications and progress recognized from existing saves. |
| **Disc verification** | The importer checks the ISO against the expected SHA-256 for supported Europe (`ULES-00740` v1.01) and USA (`ULUS-10235` v1.01) releases. |

---

## Getting Started

### Windows installer

1. Download the Windows x64 setup from [Releases](https://github.com/ReLifted/Driver-76/releases/latest). Setup registers the game with ReLifted Launcher. If .NET 10 Desktop Runtime x64 is missing, setup downloads it from Microsoft and asks permission to install it.
2. Open **Driver 76 ReLifted.exe** or its shortcut to launch **ReLifted Launcher**.
3. If your PSP ISO (Europe `ULES-00740` v1.01 or USA `ULUS-10235` v1.01) has not been imported yet, select it when prompted during first-run setup, then click **Play**.

### Portable Windows build

Download the Windows x64 ZIP from [Releases](https://github.com/ReLifted/Driver-76/releases/latest) and extract it in full. Keep **Driver 76 ReLifted.exe**, `relifted.game.json`, and `data\` together. The starter uses the installed shared launcher when available or opens the bundled portable launcher, which requires .NET 10 Desktop Runtime x64.

### Build from source

You need Windows 10 or 11 x64, a DirectX 12 GPU, Visual Studio 2022 or newer with x64 C++ Build Tools, CMake, Ninja, Python 3.10 or newer, Git, and the supported PSP ISO.

Run [Build-ReLifted.bat](Build-ReLifted.bat) to install missing tools via `winget`, verify the ISO, compile the game and launcher, and start the game. For a manual build, place the ISO in `game-files/` and run the following commands.

```cmd
build.cmd
run.cmd
```

Release builds enable `/arch:AVX2` by default; pass `--no-avx2` (for example, `build.cmd --no-avx2`) on pre-Haswell CPUs without AVX2 support.

To start the runtime directly, run `run.cmd --direct --profile-name "Driver" --language en`. Supported language codes are `en`, `es`, `fr`, `de`, and `it` on Europe (`en`, `fr`, and `es` on USA).

---

## Launcher, Controls & Overlays

Open **Controls** on the Driver ’76 page in ReLifted Launcher to remap the 16 keyboard and mouse actions and 14 gamepad actions. Start with **Native PSP** or **Modern Triggers**, or save both sets of bindings in a custom profile. Choose gamepad inputs from the list or capture them with an XInput controller.

The packaged build stores the default playthrough in `data\SAVEDATA` and extra slots in `data\SAVEDATA_SLOTS`. Uninstalling unregisters Driver ’76 and preserves saves, imported disc data, settings, and the shared launcher.

### Default keyboard and mouse controls

| Input | Action |
| --- | --- |
| `W` / `S` / `A` / `D` | Accelerate (double-tap for nitro), brake or reverse, steer or move |
| Mouse | Look around on foot and in vehicles |
| `Space` / `H` / `F` | Handbrake, horn, enter or exit the vehicle |
| Left click / right click | Fire, aim or lock on |
| Middle click or `C` | Look behind |
| `V` | Thrill Cam / slow motion |
| `Q` / `X` or mouse wheel | Switch target, weapon, or track |
| `R` | Reload or open the profile menu from the title screen |
| Arrows / `Enter` / `Backspace` / `Esc` | Navigate, confirm, go back, pause or skip |
| `M` or `Tab` | Open the map |
| `F1` or `F2` | Toggle contextual control hints |
| `F3` | Toggle the FPS overlay |
| `Alt+Tab` | Release the cursor and pause while the game is unfocused |

### Default gamepad controls

| Input | Action |
| --- | --- |
| Left stick / right stick | Steer or move, look around |
| D-pad | Navigate, look behind, toggle Thrill Cam, switch target or weapon |
| Xbox `A` / PlayStation Cross | Accelerate (double-tap for nitro), confirm |
| Xbox `X` / PlayStation Square | Brake or reverse, reload, open the profile menu |
| Xbox `B` / PlayStation Circle | Handbrake, cancel |
| Xbox `Y` / PlayStation Triangle | Enter or exit the vehicle |
| Left stick click or Xbox `A+B` | Horn |
| Left bumper or trigger / right bumper or trigger | Aim or look left, fire or look right |
| Start / Back | Pause / map |

For trigger-based driving, choose the modern **Gamepad Layout** in **Controls**. Right trigger accelerates, left trigger brakes or reverses, and the bumpers retain the PSP shoulder-button actions.

### Dynamic on-screen button prompts

In-game button prompts (as well as the optional `F1`/`F2` controls overlay) switch automatically in real time based on the last active input device:
- **PlayStation controllers** (Sony DualShock / DualSense / PS3 / PS4 / PS5, detected by Sony USB VID `0x054C` or controller name): keep the native PSP PlayStation icons.
- **Xbox & all non-Sony controllers** (Xbox 360 / One / Series, XInput, Switch Pro, 8BitDo, Logitech, and generic gamepads): render 4x high-resolution Xbox button icons (`A`/`B`/`X`/`Y`/`LB`/`RB`/`LT`/`RT`/`BACK`/`START`/`LS`/D-Pad) adapted to the active layout (Native PSP or Modern Triggers) and menu vs. driving context.
- **Keyboard & Mouse**: render 4x high-resolution keycaps and mouse icons reading your live `[Keyboard]` bindings and menu / on-foot / driving context.

You can override automatic detection via `ButtonPrompts` under `[Controls]` in `PSPNative.ini` or the `DRIVER76_BUTTON_PROMPTS` environment variable (`auto`, `keyboard`, `xbox`, `playstation`, or `original`).

### Graphics and controls

Configure **Display**, **Rendering**, **Controls**, and **Profile** directly from **ReLifted Launcher**. Game audio is always enabled at full volume and controlled through Windows or your audio device. Packaged builds store settings in `data/PSPNative.ini`. Source builds use `build/native/bin/PSPNative.ini`.

---

## Local Achievements

Driver ’76 ReLifted adds 18 achievements for story progress, side jobs, collectibles, garage milestones, and more. Each playthrough stores its unlocks in `achievements.ini`. When the game loads an existing save, it checks the saved progress and unlocks any milestones it can verify.

---

## Windows packages

After building the game, use Inno Setup 6 (6.3 or later) and the launcher artifacts pinned in `tools/launcher-release.json`. Set `RELIFTED_LAUNCHER_DIR` to that release directory or use a sibling ReLifted Launcher checkout. To bundle both Europe (`ULES-00740`) and USA (`ULUS-10235`) runtimes in a single package, also build the USA runtime into `build/usa/` via `build.cmd --iso "<usa.iso>" --build-name usa`.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tools/build_release.ps1 -Version 0.2.2
```

`build/release/` contains `Driver76-ReLifted-0.2.2-Setup.exe`, `Driver76-ReLifted-0.2.2-Windows-x64.zip` and their SHA-256 files. Pass `-PortableOnly` to skip the installer and the Inno Setup dependency.

Install for the current Windows user or extract the entire ZIP into a separate directory. Open **Driver 76 ReLifted.exe**. Keep it beside `relifted.game.json` and `data/`. Setup registers the manifest and creates a shortcut to the shared launcher. Uninstalling preserves player data. The ZIP includes a fallback under `data/` for computers without a shared installation and requires .NET 10 Desktop Runtime x64.

Use `powershell -ExecutionPolicy Bypass -File tools/launcher_package.ps1` to register the development tree. Use `tools/build_public_package.ps1` for the separate source archive.

---

## Verification

```cmd
python -m unittest discover -s tests -v
build\launcher\launcher_tests.exe
python driver76.py smoke --test-profile
python driver76.py smoke --test-gameplay
```

The smoke tests use isolated directories for saves and settings.

To test the Windows packages, use a Windows account with the shared launcher installed and no existing Driver ’76 installation. Close the launcher first. The test checks the ZIP and both checksums, then installs, repairs and uninstalls the game in a temporary directory to verify that saves and settings survive.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tools/test-game-release.ps1 -SetupPath build/release/Driver76-ReLifted-0.2.2-Setup.exe
```

## Contributing

Contributions, bug reports, and support for additional PSP regions are welcome. Please read [CONTRIBUTING.md](CONTRIBUTING.md) before opening an issue or pull request.

## License & Credits

Driver ’76 ReLifted is licensed under the [GNU General Public License v3.0](LICENSE). See [Third-Party Notices](THIRD_PARTY_NOTICES.md) for third-party dependencies, their licenses, and trademark information.
