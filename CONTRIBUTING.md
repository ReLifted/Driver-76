# Contributing to Driver ’76 ReLifted

Thanks for helping improve **Driver ’76 ReLifted**!

## Important Legal Rule

This repository contains **only original source code, build scripts, disc verification profiles, and tests**.

**Never** submit, attach, or link to:

- PSP disc images (`.iso`, `.cso`), decrypted executables (`BOOT.BIN`, `EBOOT.BIN`, `*.PRX`), or archives (`ALL.PSP`).
- Extracted game assets (`.pmf`, `.at3`, textures, audio, models) or personal save files (`.sav`, `SAVEDATA/`).
- Download links to copyrighted game copies.

Pull requests or issues containing copyrighted game files will be closed and removed.

## Reporting Bugs

When opening an issue, please include:

1. **Release version** (e.g., `v0.2.2`) or commit hash if built from source.
2. **Game region / disc ID** (`ULES-00740` Europe or `ULUS-10235` USA).
3. **Hardware & OS** (Windows version, CPU, GPU, and controller model if input-related).
4. **Steps to reproduce** and the relevant log files (`PSPNative.log` and `PSPNative_crash.txt`, if generated).

## Adding Support for Additional Releases / Regions

To propose support for another official PSP edition of Driver ’76:

1. Add a verified disc profile under `profiles/<DISC_ID>.json` (hashes, sizes, and sector offsets only — no game files).
2. Add the verified executable hook addresses in `cmake/Driver76.cmake` and guest RAM offsets in `src/achievements.hpp`.
3. Update save-directory prefix detection in `src/achievements.hpp` and `launcher/save_slots.cpp`, and runtime selection in `launcher/main.cpp`.
4. Add unit tests covering the new profile and save prefix.

## Testing Before Opening a Pull Request

Run the automated test suites and confirm no private paths or game files are tracked:

```powershell
python -m unittest discover -s tests -v
build\launcher\launcher_tests.exe
powershell -NoProfile -ExecutionPolicy Bypass -File tools/build_public_package.ps1 -OutputDir build/audit
```

If you changed runtime, rendering, or input behavior, also run the headless smoke checks against your local disc copy:

```powershell
python driver76.py smoke --test-profile
python driver76.py smoke --test-gameplay
```

## License

By contributing to this repository, you agree that your contributions will be licensed under the [GNU General Public License v3.0](LICENSE).
