"""Verify a supported PSP disc, stage local resources and index ALL.PSP."""
import csv
import hashlib
import json
from pathlib import Path
import struct
import tempfile


ROOT = Path(__file__).resolve().parent
BUILD = ROOT / "build"
DISC = BUILD / "disc"
PROFILES_DIR = ROOT / "profiles"


def load_profiles(folder=PROFILES_DIR):
    profiles = {}
    for path in sorted(Path(folder).glob("*.json")):
        data = json.loads(path.read_text(encoding="utf-8"))
        profiles[data["id"]] = data
    if not profiles:
        raise ValueError(f"No disc profiles found in {folder}")
    return profiles


PROFILES = load_profiles()
PROFILE = PROFILES["ULES00740"]
BOOT = DISC / PROFILE["boot"]
BLOCK = 4 * 1024 * 1024


def digest(path):
    sha = hashlib.sha256()
    with path.open("rb") as stream:
        while chunk := stream.read(BLOCK):
            sha.update(chunk)
    return sha.hexdigest()


def select_iso(path):
    if path:
        return path.resolve(strict=True)
    images = [p for p in (ROOT / "game-files").iterdir()
              if p.is_file() and p.suffix.lower() == ".iso"]
    if len(images) != 1:
        raise ValueError("Provide a single ISO in game-files/ or pass --iso.")
    return images[0]


def format_supported_profiles(profiles=None):
    items = (profiles or PROFILES).values()
    labels = []
    for p in items:
        region = p.get("region")
        label = f"{p['id']} v{p['version']}"
        if region:
            label += f" ({region})"
        labels.append(label)
    return ", ".join(labels)


def detect_profile(image, profiles=None):
    pool = list((profiles or PROFILES).values())
    size = image.stat().st_size
    candidates = [p for p in pool if p["iso_size"] == size]
    if candidates:
        sha = digest(image)
        for p in candidates:
            if p["iso_sha256"] == sha:
                return p
    raise ValueError(
        f"ISO does not match any supported Driver '76 release ({format_supported_profiles(profiles)}). "
        "A profile for that exact disc image is required."
    )


def detect_installed_profile(disc_dir=DISC, profiles=None):
    pool = list((profiles or PROFILES).values())
    for p in pool:
        boot_rel = p.get("boot")
        if not boot_rel or boot_rel not in p.get("files", {}):
            continue
        boot = Path(disc_dir) / boot_rel
        info = p["files"][boot_rel]
        if boot.is_file() and boot.stat().st_size == info["size"] and digest(boot) == info["sha256"]:
            return p
    raise ValueError(
        f"BOOT.BIN in {disc_dir} does not match any supported profile ({format_supported_profiles(profiles)}). "
        "Re-run prepare."
    )


def verify_image(image, profile=None):
    # Profiles use sector offsets, so an ID or a matching title is insufficient.
    if profile is None:
        profile = detect_profile(image)
    elif image.stat().st_size != profile["iso_size"] or digest(image) != profile["iso_sha256"]:
        raise ValueError(f"ISO does not match {profile['id']} v{profile['version']}. "
                         "A profile for that exact disc image is required.")
    region = f" ({profile['region']})" if profile.get("region") else ""
    print(f"Driver 76 · {profile['id']} v{profile['version']}{region} · SHA-256 OK", flush=True)
    return profile


def copy_extent(stream, target, info):
    """Only publish verified, complete files. Leave any prior copy intact on error."""
    if (target.is_file() and target.stat().st_size == info["size"]
            and digest(target) == info["sha256"]):
        return False
    target.parent.mkdir(parents=True, exist_ok=True)
    stream.seek(info["lba"] * 2048)
    sha = hashlib.sha256()
    remaining = info["size"]
    with tempfile.NamedTemporaryFile(dir=target.parent, delete=False) as out:
        partial = Path(out.name)
    try:
        with partial.open("wb") as out:
            while remaining:
                data = stream.read(min(BLOCK, remaining))
                if not data:
                    raise ValueError(f"Truncated ISO while reading {target.name}")
                sha.update(data)
                out.write(data)
                remaining -= len(data)
        if sha.hexdigest() != info["sha256"]:
            raise ValueError(f"Checksum mismatch for {target.name}")
        partial.replace(target)
    finally:
        partial.unlink(missing_ok=True)
    return True


def prepare(image, dest=DISC, profile=None):
    profile = verify_image(image, profile)
    dest = dest.resolve()
    copied = 0
    with image.open("rb") as stream:
        for name, info in profile["files"].items():
            path = (dest / name).resolve()
            if not path.is_relative_to(dest) or path == image.resolve():
                raise ValueError(f"Invalid disc destination path: {name}")
            copied += copy_extent(stream, path, info)
    print(f"{len(profile['files'])} files verified, {copied} extracted.", flush=True)
    return profile


def archive_index(path):
    """Read the fixed-width index observed in this release's ALL.PSP."""
    end = path.stat().st_size
    with path.open("rb") as stream:
        header = stream.read(16)
        if len(header) != 16:
            raise ValueError("Incomplete ALL.PSP header.")
        count, *copies = struct.unpack("<4I", header)
        if copies != [count] * 3 or not 0 < count <= min(65536, end // 16 - 1):
            raise ValueError("Invalid ALL.PSP asset count.")
        records = list(struct.iter_unpack("<4I", stream.read(count * 16)))
        if len(records) != count or any(a[0] >= b[0] for a, b in zip(records, records[1:])):
            raise ValueError("Duplicate or unsorted ALL.PSP asset IDs.")
        previous_end = stream.tell()
        for key, offset, size, size_copy in sorted(records, key=lambda x: x[1]):
            if (offset % 2048 or offset < previous_end or size == 0
                    or size != size_copy or offset + size > end):
                raise ValueError(f"Invalid ALL.PSP asset extent: {key:08X}")
            stream.seek(offset)
            magic = stream.read(min(size, 4))
            yield (f"{key:08X}", offset, size, magic.hex())
            previous_end = offset + size


def prepare_movies(archive, rows, folder):
    """Make seekable input for the native decoder outside the virtual disc."""
    count = 0
    expected = set()
    with archive.open("rb") as stream:
        for key, offset, size, magic in rows:
            if magic != b"PSMF".hex():
                continue
            stream.seek(offset)
            header = stream.read(2048)
            if (size < 2048 or len(header) != 2048 or header[:8] != b"PSMF0014"
                    or struct.unpack_from(">II", header, 8) != (2048, size - 2048)):
                raise ValueError(f"Invalid movie header: {key}")
            sha = hashlib.sha256(header)
            remaining = size - 2048
            while remaining:
                data = stream.read(min(BLOCK, remaining))
                if not data:
                    raise ValueError(f"Truncated movie data: {key}")
                sha.update(data)
                remaining -= len(data)
            info = {"lba": offset // 2048, "size": size, "sha256": sha.hexdigest()}
            target = folder / f"{offset}.pmf"
            copy_extent(stream, target, info)
            expected.add(target.name)
            count += 1
    if folder.is_dir():
        for stale in folder.glob("*.pmf"):
            if stale.name not in expected:
                stale.unlink()
    return count


def prepare_audio(archive, rows, folder):
    """Make seekable ATRAC3 input for the native audio decoder outside the virtual disc."""
    count = 0
    expected = set()
    with archive.open("rb") as stream:
        for key, offset, size, magic in rows:
            if magic != b"RIFF".hex():
                continue
            stream.seek(offset)
            header = stream.read(44)
            if (size < 44 or len(header) != 44 or header[:4] != b"RIFF"
                    or header[8:12] != b"WAVE" or header[12:16] != b"fmt "
                    or struct.unpack_from("<I", header, 4)[0] + 8 != size
                    or struct.unpack_from("<H", header, 20)[0] != 0x0270):
                raise ValueError(f"Invalid audio header: {key}")
            sha = hashlib.sha256(header)
            remaining = size - len(header)
            while remaining:
                data = stream.read(min(BLOCK, remaining))
                if not data:
                    raise ValueError(f"Truncated audio data: {key}")
                sha.update(data)
                remaining -= len(data)
            info = {"lba": offset // 2048, "size": size, "sha256": sha.hexdigest()}
            target = folder / f"{offset}.at3"
            copy_extent(stream, target, info)
            expected.add(target.name)
            count += 1
    if folder.is_dir():
        for stale in folder.glob("*.at3"):
            if stale.name not in expected:
                stale.unlink()
    return count


def index_disc(disc_dir=DISC, build_dir=BUILD):
    archive = Path(disc_dir) / "PSP_GAME/USRDIR/ALL.PSP"
    build_dir = Path(build_dir)
    rows = list(archive_index(archive))
    movies = prepare_movies(archive, rows, build_dir / "movies")
    audio = prepare_audio(archive, rows, build_dir / "audio")
    with (build_dir / "archive.csv").open("w", encoding="ascii", newline="") as out:
        writer = csv.writer(out)
        writer.writerow(["id", "offset", "size", "header_hex"])
        writer.writerows(rows)
    rel_csv = (build_dir / "archive.csv").relative_to(ROOT).as_posix() if build_dir.is_relative_to(ROOT) else str(build_dir / "archive.csv")
    print(f"ALL.PSP · {len(rows)} non-overlapping assets · {movies} movies · {audio} ATRAC3 tracks · {rel_csv}")
