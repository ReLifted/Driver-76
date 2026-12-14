# Driver '76 — Native PC Port (Windows x64)

A native Windows x64 port of **Driver '76** (European PSP release `ULES-00740` v1.01) built with static AOT recompilation to C++20 via [PSPRecomp](https://github.com/batatinhafcbatatinha-pixel/PSPRecomp) and DirectX 12 rendering.

> This repository **does not include** the ISO or any copyrighted game files. You must provide your own legally owned PSP copy.

## Current Status

- SHA-256 verification of the `ULES-00740` v1.01 image and safe extraction of the 15 disc files plus indexing of `ALL.PSP` (2,638 assets, 52 PMF videos, and 161 ATRAC3 audio tracks).
- Native Windows x64 boot on DirectX 12, configurable European language selection (`en`, `es`, `fr`, `de`, `it`), and virtual Memory Stick (`SAVEDATA/`) profile creation and loading.
- Native PSMF/PMF video playback and FFmpeg-backed ATRAC3 music and voiceover decoding directly from `ALL.PSP`.
- VBlank sub-interrupt (`#0`) dispatch and hardware-transformed DirectX 12 3D in-game frame presentation.
- Support for up to 4K / native desktop rendering, controllers (SDL3 and XInput), and native PC keyboard/mouse controls.

## Requirements

- 64-bit Windows 10/11 with a DirectX 12 capable GPU.
- Visual Studio 2022 / Build Tools with the x64 C++ toolset, CMake, and Ninja.
- Python 3.10+ and Git on your `PATH`.
- Your own ISO copy of **Driver '76 (Europe)** (`ULES-00740` v1.01).

## Getting Started

### Windows Portable Build (Zero Build Tools Required)

1. Download **`Driver76-ReLifted-0.1.0-Windows-x64.zip`** from [Releases](https://github.com/ReLifted/Driver-76/releases/latest) (or package your own locally with `powershell -ExecutionPolicy Bypass -File tools/build_portable_package.ps1`).
2. Extract the archive anywhere (no installer, administrator rights, Python, or Visual Studio required).
3. Double-click **`Play-Driver76.bat`**, select your own European PSP **Driver '76** (`ULES-00740` v1.01) `.iso` when prompted on first launch, and play.

### 1-Click Build from Source (Recommended for Developers)

1. Download and extract **`Driver76-ReLifted-Source-0.1.0-*.zip`** from [Releases](https://github.com/ReLifted/Driver-76/releases/latest) (or clone this repository).
2. Double-click **`Build-ReLifted.bat`**.
3. Select your own European PSP `.iso` (`ULES-00740` v1.01) when prompted. The assistant automatically checks/installs Git, Python, and Visual Studio x64 C++ Build Tools via `winget`, verifies your ISO read-only, compiles the native DirectX 12 executable, and launches the game.

### Manual Command-Line Build

1. Place your ISO inside the local `game-files/` folder (gitignored).
2. Run the full build:
   ```cmd
   build.cmd
   ```
3. Launch the game:
   ```cmd
   run.cmd
   ```
   Optional launch flags:
   ```cmd
   run.cmd --profile-name "Driver" --language en
   ```
   Supported `--language` values: `en` (default), `es`, `fr`, `de`, `it`.

## Release Packaging

- **Public source-and-tools archive (zero binaries or game assets):**
  ```powershell
  powershell -NoProfile -ExecutionPolicy Bypass -File tools/build_public_package.ps1 -Version 0.1.0
  ```
- **Local Windows x64 portable archive (zero game assets; extracts from the player's ISO on first run):**
  ```powershell
  powershell -NoProfile -ExecutionPolicy Bypass -File tools/build_portable_package.ps1 -Version 0.1.0
  ```
Both scripts write `.zip` and `.zip.sha256` files into `build/release/` (gitignored).

## PC Controls (Keyboard, Mouse, and Gamepad)

### Keyboard & Mouse
- `W`: **Accelerate** in vehicle (double-tap for Nitro) / move forward on foot
- `S`: **Brake / Reverse** in vehicle / move backward on foot (hold `Left Shift` or `Left Alt` on foot to walk backward without rotating the camera)
- `A` / `D`: **Steer left / right** and move laterally
- `Space`: **Handbrake** (`Circle`)
- `F` or `E`: **Enter / exit vehicle** (`Triangle`)
- `Left Click`: **Fire weapon** (`R`)
- `Right Click`: **Aim / lock-on** (`L`)
- `Middle Click` or `C`: **Look behind**
- `V`: **Thrill Cam / slow motion**
- `H`: **Horn**
- `Q` / `X` or `Mouse Wheel`: **Switch target, weapon, or track**
- `R`: **Reload** / Load or Create Profile on the title screen (`Square`)
- `Arrow Keys`: **Navigate menus** (D-Pad)
- `Enter`: **Confirm / Select** in menus (`Cross`)
- `Backspace`: **Back / Cancel** in menus (`Circle`)
- `Esc`: **Pause / skip cutscenes** (`Start`)
- `M` or `Tab`: **Map** (`Select`)

### Gamepad (Xbox, PlayStation, and generic via SDL3 / XInput)
- Left Stick: steer and move
- `RT` / `A` (`Cross`): **Accelerate**
- `LT` / `X` (`Square`): **Brake / Reverse**
- `B` (`Circle`): **Handbrake**
- `Y` (`Triangle`): **Enter / exit vehicle**
- `RB` / `LB`: **Fire** / **Aim & lock-on**
- D-Pad, `Start`, and `Select`/`Back`: menus, pause, and map

## Graphics Configuration (4K, Fullscreen, Filtering)

The first build generates `build/native/bin/PSPNative.ini` (preserved across rebuilds). By default it uses your desktop resolution for both display output and 3D internal rendering (`ResolutionMode=Desktop`, `InternalResolutionMode=Desktop`, `Fullscreen=true`).

You can edit `InternalResolutionMode`, `MSAA`, `SMAA`, `AnisotropicFiltering`, `UpscaleFilter` (`Bilinear`, `FSR`, `DLSS`), `VSync`, and `Volume` directly in that file.

## Automated Tests

```cmd
python -m unittest discover -s tests
python driver76.py smoke --test-profile
python driver76.py smoke --test-gameplay
```

Headless smoke tests run inside an isolated temporary directory so your normal save files are never modified.
