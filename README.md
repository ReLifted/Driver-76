<p align="center">
  <img src="assets/driver76-logo.png" alt="Driver '76 ReLifted" width="320">
</p>

# Driver '76 ReLifted — Native PC Port (Windows x64)

A native Windows x64 port of **Driver '76** (European PSP release `ULES-00740` v1.01) built with static AOT recompilation to C++20 via [PSPRecomp](https://github.com/batatinhafcbatatinha-pixel/PSPRecomp) and DirectX 12 rendering.

> This repository **does not include** the ISO or any copyrighted game files. You must provide your own legally owned PSP copy.

## Current Status

- Native Windows GUI Launcher (**`Driver 76 ReLifted.exe`**) with built-in SHA-256 ISO verification and extraction, multi-save playthrough manager (`SAVEDATA` + isolated `SAVEDATA_SLOTS`), language/profile selection, DirectX 12 graphics settings (4K / Desktop / 1440p / 1080p, FSR/DLSS, MSAA, SMAA, AF, VSync, GPU adapter picker), audio volume, and customizable PC controls.
- Standalone per-user Windows x64 GUI Installer (**`Driver76-ReLifted-0.1.0-Setup.exe`**) with LZX:21 compression, Start Menu & Desktop shortcuts, Add/Remove Programs integration, and a save-preserving `Uninstall.exe`.
- Clean portable Windows x64 folder layout (`Driver 76 ReLifted.exe` + `data\`) bundling FFmpeg, SDL3, and MSVC x64 CRT redistributable DLLs — zero `.bat` scripts, Python, or compiler tools required to play.
- SHA-256 verification of the `ULES-00740` v1.01 image and safe extraction of the 15 disc files plus indexing of `ALL.PSP` (2,638 assets, 52 PMF videos, and 161 ATRAC3 audio tracks).
- Native Windows x64 boot on DirectX 12, configurable European language selection (`en`, `es`, `fr`, `de`, `it`), virtual Memory Stick (`SAVEDATA/`) profile creation/loading, PSMF/PMF video playback, FFmpeg ATRAC3 audio decoding, and VBlank sub-interrupt (`#0`) hardware-transformed 3D rendering.

## Getting Started

### Option 1: Windows x64 GUI Installer (Recommended for Players)

1. Download **`Driver76-ReLifted-0.1.0-Setup.exe`** from [Releases](https://github.com/ReLifted/Driver-76/releases/latest) (or build it locally with `powershell -NoProfile -ExecutionPolicy Bypass -File tools/build_installer.ps1`).
2. Run the installer (installs per-user to `%LOCALAPPDATA%\Programs\Driver 76 ReLifted` — no administrator prompt required).
3. Launch **Driver '76 ReLifted**, click **Select ISO...** in the launcher to import your own European PSP **Driver '76** (`ULES-00740` v1.01) `.iso`, adjust Graphics/Audio/Controls as desired, and click **Play**.

### Option 2: Windows x64 Portable Archive (Zero Installation Required)

1. Download and extract **`Driver76-ReLifted-0.1.0-Windows-x64.zip`** anywhere.
2. Open the extracted **`Driver 76 ReLifted`** folder:
   ```text
   Driver 76 ReLifted\
   ├── Driver 76 ReLifted.exe
   └── data\
   ```
3. Run **`Driver 76 ReLifted.exe`**, select your European PSP `ULES-00740` `.iso` on first launch, and click **Play**.

### Option 3: 1-Click Build from Source (Developers)

Requirements: 64-bit Windows 10/11 (DX12 GPU), Visual Studio 2022+ x64 C++ Build Tools (with CMake & Ninja), Python 3.10+, Git, and your own `ULES-00740` v1.01 `.iso`.

1. Download and extract **`Driver76-ReLifted-Source-0.1.0-*.zip`** from [Releases](https://github.com/ReLifted/Driver-76/releases/latest) (or clone this repository).
2. Double-click **`Build-ReLifted.bat`** (automatically installs missing tools via `winget`, verifies your ISO read-only, builds both `PSPNative.exe` and `Driver 76 ReLifted.exe`, and launches the game).

### Manual Command-Line Build

1. Place your ISO inside the local `game-files/` folder (gitignored).
2. Run the full build:
   ```cmd
   build.cmd
   ```
3. Launch the native GUI launcher:
   ```cmd
   run.cmd
   ```
   Or bypass the launcher and start the runtime directly:
   ```cmd
   run.cmd --direct --profile-name "Driver" --language en
   ```
   Supported `--language` values: `en` (default), `es`, `fr`, `de`, `it`.

## Release Packaging

All packaging scripts write verified artifacts and `.sha256` checksums into `build/release/` (gitignored) and never include copyrighted game data or saves:

- **Standalone Windows x64 GUI Installer (`Driver76-ReLifted-<version>-Setup.exe`):**
  ```powershell
  powershell -NoProfile -ExecutionPolicy Bypass -File tools/build_installer.ps1 -Version 0.1.0
  ```
- **Portable Windows x64 Archive (`Driver76-ReLifted-<version>-Windows-x64.zip`):**
  ```powershell
  powershell -NoProfile -ExecutionPolicy Bypass -File tools/build_portable_package.ps1 -Version 0.1.0
  ```
- **Public Source & Tools Archive (`Driver76-ReLifted-Source-<version>-<commit>.zip`, zero binaries):**
  ```powershell
  powershell -NoProfile -ExecutionPolicy Bypass -File tools/build_public_package.ps1 -Version 0.1.0
  ```

## PC Controls (Customizable Keyboard, Mouse, and Gamepad)

All 16 keyboard/mouse actions can be customized directly from the launcher's **Controls** tab (saved under `[Keyboard]` in `PSPNative.ini`). You can also enable the **Controls Overlay** option in the Controls tab (or press `F1` in-game) to show contextual PC key hints and live PSP-to-PC button translations in the screen corners for menus, load/save screens, driving, and on-foot play.

### Keyboard & Mouse (Default Layout)
- `W` / `S` / `A` / `D`: **Accelerate (2x: Nitro)** / **Brake & Reverse** / **Steer & Move**
- **Mouse**: **Free 360° camera look on foot & in vehicles** (yaw + vertical pitch, automatic cursor lock on click, `Alt+Tab` to unlock; sensitivity and Y-axis inversion configurable in the launcher; note: *Driver '76* has no jump mechanic on PSP)
- `Space`: **Handbrake** (`Circle`, separated from Horn and camera look)
- `H`: **Horn** (dedicated horn action, independent of Handbrake)
- `F`: **Enter / exit vehicle** (`Triangle`)
- `Left Click`: **Fire weapon** (`R`)
- `Right Click`: **Aim / lock-on** (`L`)
- `Middle Click` or `C`: **Look behind**
- `V`: **Thrill Cam / slow motion**
- `Q` / `X` or `Mouse Wheel`: **Switch target, weapon, or track**
- `R`: **Reload** / Load or Create Profile on the title screen (`Square`)
- `Arrow Keys` / `Enter` / `Backspace` / `Esc`: **Navigate menus** / **Confirm** / **Back** / **Pause & skip**
- `M` or `Tab`: **Map** (`Select`)

### Gamepad — Native PSP Controls (Default, Xbox / PlayStation / Generic via SDL3 & XInput)
- **Left Stick**: PSP Analog Nub (steer and move)
- **Right Stick**: Smooth 360° camera look on foot & in vehicles
- **D-Pad**: PSP D-Pad (menus, look behind, Thrill Cam, target/weapon switching)
- **`A` / `Cross (×)`**: PSP **Cross** — Accelerate (double-tap for Nitro) / Confirm in menus
- **`X` / `Square (□)`**: PSP **Square** — Brake & Reverse / Reload / Profile menu
- **`B` / `Circle (○)`**: PSP **Circle** — Handbrake / Back & Cancel
- **`Y` / `Triangle (△)`**: PSP **Triangle** — Enter / exit vehicle
- **`L3` (Left Stick Click) or `A+B`**: **Horn**
- **`LB` / `L1` or `LT` / `L2`**: PSP **L Trigger** — Aim & lock-on / Look left
- **`RB` / `R1` or `RT` / `R2`**: PSP **R Trigger** — Fire weapon / Look right
- **`Start` / `Options`** & **`Back` / `Select` / `Share`**: Pause (`Start`) & Map (`Select`)

> Prefer modern trigger driving? Switch **Gamepad Layout** in the launcher's **Controls** tab (or set `ModernControlScheme=true` in `PSPNative.ini`) to map `RT`/`R2` to Accelerate and `LT`/`L2` to Brake/Reverse while keeping `LB`/`RB` as PSP `L`/`R`.

## Graphics & Audio Configuration

Use the **Graphics**, **Audio**, and **Controls** tabs in **`Driver 76 ReLifted.exe`** (which preserves comments and edits `data/PSPNative.ini` or `build/native/bin/PSPNative.ini` directly). Settings include output resolution, internal 3D render resolution (up to 4K / Desktop), upscaler (`Bilinear`, `Nearest`, `FSR`, `DLSS`), `MSAA`, `SMAA`, `AnisotropicFiltering`, `VSync`, frame rate cap, GPU adapter selection, master volume, mouse sensitivity, and Y-axis inversion.

## Automated Tests

```cmd
python -m unittest discover -s tests -v
build\launcher\launcher_tests.exe
powershell -NoProfile -ExecutionPolicy Bypass -File tools/test_installer_lifecycle.ps1
python driver76.py smoke --test-profile
python driver76.py smoke --test-gameplay
```

Headless smoke tests and installer lifecycle tests run inside isolated temporary directories so your normal save files and settings are never modified.
