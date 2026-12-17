<p align="center">
  <img src="assets/driver76-logo.png" alt="Driver '76 ReLifted" width="320">
</p>

# Driver '76 ReLifted — Native PC Port (Windows x64)

A native Windows x64 port of **Driver '76** (European PSP release `ULES-00740` v1.01) built with static AOT recompilation to C++20 via [PSPRecomp](https://github.com/batatinhafcbatatinha-pixel/PSPRecomp) and DirectX 12 rendering.

> This repository **does not include** the ISO or any copyrighted game files. You must provide your own legally owned PSP copy.

## Current Status

- [ReLifted Launcher](https://github.com/ReLifted/Launcher) opens Driver '76 in your shared library. The original game launcher provides built-in SHA-256 ISO verification and extraction, multi-save playthrough manager (`SAVEDATA` + isolated `SAVEDATA_SLOTS`), language/profile selection, DirectX 12 graphics settings (4K / Desktop / 1440p / 1080p, FSR/DLSS, MSAA, SMAA, AF, VSync, GPU adapter picker), audio volume, and customizable PC controls.
- Standalone per-user Windows x64 GUI Installer (**`Driver76-ReLifted-0.1.0-Setup.exe`**) with LZX:21 compression, Start Menu & Desktop shortcuts, Add/Remove Programs integration, and a save-preserving `Uninstall.exe`.
- Clean portable Windows x64 folder layout (`Driver 76 ReLifted.exe`, `relifted.game.json` and `data\`) bundling FFmpeg, SDL3, and MSVC x64 CRT redistributable DLLs — zero `.bat` scripts, Python, or compiler tools required to play.
- SHA-256 verification of the `ULES-00740` v1.01 image and safe extraction of the 15 disc files plus indexing of `ALL.PSP` (2,638 assets, 52 PMF videos, and 161 ATRAC3 audio tracks).
- Native Windows x64 boot on DirectX 12, configurable European language selection (`en`, `es`, `fr`, `de`, `it`), virtual Memory Stick (`SAVEDATA/`) profile creation/loading, PSMF/PMF video playback, FFmpeg ATRAC3 audio decoding, and VBlank sub-interrupt (`#0`) hardware-transformed 3D rendering.

## Getting Started

### Option 1: Windows x64 GUI Installer (Recommended for Players)

1. Download **`Driver76-ReLifted-0.1.0-Setup.exe`** from [Releases](https://github.com/ReLifted/Driver-76/releases/latest) (or build it locally with `powershell -NoProfile -ExecutionPolicy Bypass -File tools/build_installer.ps1`).
2. Run setup. The game installs per user and registers its manifest with **ReLifted Launcher v0.1.2**. Setup reuses the shared launcher and checks for .NET 10 Desktop Runtime x64. If needed, it downloads the runtime from Microsoft and requests permission to install it.
3. Open **Driver 76 ReLifted.exe** or its shortcut. Select **Set up** in the library, then **Select ISO** in the original importer. Choose your European PSP ISO (`ULES-00740`, v1.01). Once import finishes, use **Play**.

### Option 2: Portable Windows x64 archive

Extract the entire Windows ZIP from [Releases](https://github.com/ReLifted/Driver-76/releases/latest). Keep `Driver 76 ReLifted.exe`, `relifted.game.json` and `data\` together. The starter uses the shared launcher when installed and the bundled portable executable otherwise. The portable launcher requires .NET 10 Desktop Runtime x64.

### Using the shared library

- Open the game shortcut to select Driver '76 in the current launcher window. Other installed ReLifted games remain available in the sidebar.
- Adjust graphics, volume, controls and language from the game page. Use **Open original launcher** for disc import, advanced controls and profiles. Run `"Driver 76 ReLifted.exe" --classic` to open it directly.
- The default save lives in `data\SAVEDATA`. Additional playthroughs use `data\SAVEDATA_SLOTS`. Uninstalling unregisters this game and preserves saves, imported disc data, settings and the shared launcher.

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

For the portable ZIP and installer, put the original [v0.1.2 release assets](https://github.com/ReLifted/Launcher/releases/tag/v0.1.2) in the directory named by `RELIFTED_LAUNCHER_DIR`. The two files are `ReLiftedLauncher.exe` and `ReLifted-Launcher-0.1.2-win-x64-Setup.exe`. The scripts also recognize a sibling ReLifted Launcher checkout with its published artifacts. They verify SHA-256 before packaging. Source builds can still open the native importer when those assets are unavailable.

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

All 16 keyboard/mouse actions can be customized directly from the original launcher's **Controls** tab (saved under `[Keyboard]` in `PSPNative.ini`). You can also enable the **Controls Overlay** option in the Controls tab (or press `F1` in-game) to show contextual PC key hints and live PSP-to-PC button translations in the screen corners for menus, load/save screens, driving, and on-foot play.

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
