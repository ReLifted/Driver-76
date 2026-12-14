"""Verify the supported PSP disc, stage local resources and index ALL.PSP."""
import csv
import hashlib
import json
from pathlib import Path
import struct
import tempfile


ROOT = Path(__file__).resolve().parent
BUILD = ROOT / "build"
DISC = BUILD / "disc"
PROFILE = json.loads((ROOT / "profiles/ULES00740.json").read_text(encoding="utf-8"))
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
        raise ValueError("Se necesita una ISO en game-files o una ruta con --iso.")
    return images[0]


def verify_image(image, profile):
    # This profile uses sector offsets, so an ID or a matching title is insufficient.
    if image.stat().st_size != profile["iso_size"] or digest(image) != profile["iso_sha256"]:
        raise ValueError(f"ISO incompatible con {profile['id']} v{profile['version']}. "
                         "Se requiere un perfil para esa imagen exacta.")
    print(f"Driver 76 · {profile['id']} v{profile['version']} · SHA-256 correcto", flush=True)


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
                    raise ValueError(f"ISO truncada al leer {target.name}")
                sha.update(data)
                out.write(data)
                remaining -= len(data)
        if sha.hexdigest() != info["sha256"]:
            raise ValueError(f"Contenido incorrecto en {target.name}")
        partial.replace(target)
    finally:
        partial.unlink(missing_ok=True)
    return True


def prepare(image, dest=DISC, profile=PROFILE):
    verify_image(image, profile)
    dest = dest.resolve()
    copied = 0
    with image.open("rb") as stream:
        for name, info in profile["files"].items():
            path = (dest / name).resolve()
            if not path.is_relative_to(dest) or path == image.resolve():
                raise ValueError(f"Ruta de disco incorrecta: {name}")
            copied += copy_extent(stream, path, info)
    print(f"{len(profile['files'])} archivos verificados, {copied} extraídos.", flush=True)


def archive_index(path):
    """Read the fixed-width index observed in this release's ALL.PSP."""
    end = path.stat().st_size
    with path.open("rb") as stream:
        header = stream.read(16)
        if len(header) != 16:
            raise ValueError("Cabecera ALL.PSP incompleta.")
        count, *copies = struct.unpack("<4I", header)
        if copies != [count] * 3 or not 0 < count <= min(65536, end // 16 - 1):
            raise ValueError("Recuento de recursos incorrecto.")
        records = list(struct.iter_unpack("<4I", stream.read(count * 16)))
        if len(records) != count or any(a[0] >= b[0] for a, b in zip(records, records[1:])):
            raise ValueError("Identificadores de recursos repetidos o desordenados.")
        previous_end = stream.tell()
        for key, offset, size, size_copy in sorted(records, key=lambda x: x[1]):
            if (offset % 2048 or offset < previous_end or size == 0
                    or size != size_copy or offset + size > end):
                raise ValueError(f"Bloque de recursos incorrecto: {key:08X}")
            stream.seek(offset)
            magic = stream.read(min(size, 4))
            yield (f"{key:08X}", offset, size, magic.hex())
            previous_end = offset + size


def prepare_movies(archive, rows, folder):
    """Make seekable input for the native decoder outside the virtual disc."""
    count = 0
    with archive.open("rb") as stream:
        for key, offset, size, magic in rows:
            if magic != b"PSMF".hex():
                continue
            stream.seek(offset)
            header = stream.read(2048)
            if (size < 2048 or len(header) != 2048 or header[:8] != b"PSMF0014"
                    or struct.unpack_from(">II", header, 8) != (2048, size - 2048)):
                raise ValueError(f"Cabecera de vídeo incorrecta: {key}")
            sha = hashlib.sha256(header)
            remaining = size - 2048
            while remaining:
                data = stream.read(min(BLOCK, remaining))
                if not data:
                    raise ValueError(f"Vídeo truncado: {key}")
                sha.update(data)
                remaining -= len(data)
            info = {"lba": offset // 2048, "size": size, "sha256": sha.hexdigest()}
            copy_extent(stream, folder / f"{offset}.pmf", info)
            count += 1
    return count


def prepare_audio(archive, rows, folder):
    """Make seekable ATRAC3 input for the native audio decoder outside the virtual disc."""
    count = 0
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
                raise ValueError(f"Cabecera de audio incorrecta: {key}")
            sha = hashlib.sha256(header)
            remaining = size - len(header)
            while remaining:
                data = stream.read(min(BLOCK, remaining))
                if not data:
                    raise ValueError(f"Audio truncado: {key}")
                sha.update(data)
                remaining -= len(data)
            info = {"lba": offset // 2048, "size": size, "sha256": sha.hexdigest()}
            copy_extent(stream, folder / f"{offset}.at3", info)
            count += 1
    return count


def index_disc():
    archive = DISC / "PSP_GAME/USRDIR/ALL.PSP"
    rows = list(archive_index(archive))
    movies = prepare_movies(archive, rows, BUILD / "movies")
    audio = prepare_audio(archive, rows, BUILD / "audio")
    with (BUILD / "archive.csv").open("w", encoding="ascii", newline="") as out:
        writer = csv.writer(out)
        writer.writerow(["id", "offset", "size", "header_hex"])
        writer.writerows(rows)
    print(f"ALL.PSP · {len(rows)} recursos sin solapamientos · {movies} vídeos · {audio} pistas ATRAC3 · build/archive.csv")
