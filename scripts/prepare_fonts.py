#!/usr/bin/env python3
"""Fetch original official fonts at build time; never publish a raw font archive."""
import argparse
import hashlib
import json
import shutil
import sys
import tempfile
import urllib.request
import zipfile
from pathlib import Path, PurePosixPath

ROOT = Path(__file__).resolve().parent.parent
DIRECTORY = ROOT / "assets" / "fonts" / "alibaba"
FAMILY = "AlibabaPuHuiTi3"
URLS = (
    "https://fonts.alibabadesign.com/AlibabaPuHuiTi-3.zip",
    # Alibaba's original OSS distribution endpoint, not a third-party mirror.
    "https://puhuiti.oss-cn-hangzhou.aliyuncs.com/AlibabaPuHuiTi-3.zip",
)
FACES = {
    400: "AlibabaPuHuiTi-3-55-Regular.ttf",
    500: "AlibabaPuHuiTi-3-65-Medium.ttf",
    600: "AlibabaPuHuiTi-3-75-SemiBold.ttf",
    700: "AlibabaPuHuiTi-3-85-Bold.ttf",
}


def digest(data):
    return hashlib.sha256(data).hexdigest()


def read_faces(archive):
    """Read only explicitly allowed font basenames, not arbitrary ZIP paths."""
    with zipfile.ZipFile(archive) as source:
        faces = {}
        for weight, name in FACES.items():
            matches = [
                info for info in source.infolist()
                if not info.is_dir()
                and "__MACOSX" not in PurePosixPath(info.filename).parts
                and PurePosixPath(info.filename).name.casefold() == name.casefold()
            ]
            if not matches:
                raise ValueError(f"Official archive does not contain {name}")
            if any(info.file_size < 100000 or info.file_size > 40000000 for info in matches):
                raise ValueError(f"Unexpected font size: {name}")
            candidates = [source.read(info) for info in matches]
            data = candidates[0]
            if any(other != data for other in candidates[1:]):
                raise ValueError(f"Ambiguous duplicate font entries: {name}")
            if data[:4] != b"\x00\x01\x00\x00":
                raise ValueError(f"Not an original TrueType face: {name}")
            faces[weight] = data
    if len({digest(data) for data in faces.values()}) != len(FACES):
        raise ValueError("Different font weights unexpectedly have identical content")
    return faces


def install(faces):
    DIRECTORY.mkdir(parents=True, exist_ok=True)
    for weight, name in FACES.items():
        target = DIRECTORY / name
        target.write_bytes(faces[weight])
        print(f"Installed {weight}: {name}, {target.stat().st_size} bytes, sha256={digest(faces[weight])}")


def prepare(archive):
    if archive:
        install(read_faces(archive))
        return
    failures = []
    with tempfile.TemporaryDirectory(prefix="glassseek-fonts-") as directory:
        local = Path(directory) / "official.zip"
        for url in URLS:
            try:
                print(f"Downloading official font archive: {url}", flush=True)
                request = urllib.request.Request(url, headers={"User-Agent": "GlassSeek-build/1.0"})
                with urllib.request.urlopen(request, timeout=60) as response, local.open("wb") as output:
                    shutil.copyfileobj(response, output)
                print(f"Official ZIP sha256={digest(local.read_bytes())}")
                faces = read_faces(local)
                install(faces)
                return
            except (OSError, ValueError, zipfile.BadZipFile) as error:
                failures.append(f"{url}: {error}")
                print(f"Official font source failed: {error}", file=sys.stderr, flush=True)
        raise RuntimeError("Could not obtain and validate the official font archive:\n" + "\n".join(failures))


def verify_apk(apk):
    prefix = "assets/flutter_assets/"
    with zipfile.ZipFile(apk) as bundle:
        manifest = json.loads(bundle.read(prefix + "FontManifest.json"))
        matching = [entry for entry in manifest if entry.get("family") == FAMILY]
        if len(matching) != 1:
            raise ValueError(f"Expected one {FAMILY} family in Flutter font manifest")
        actual = {int(face.get("weight", 400)): face["asset"] for face in matching[0]["fonts"]}
        expected = {weight: "assets/fonts/alibaba/" + name for weight, name in FACES.items()}
        if actual != expected:
            raise ValueError(f"Unexpected font manifest: {actual}")
        for weight, name in FACES.items():
            packaged = bundle.read(prefix + expected[weight])
            original = (DIRECTORY / name).read_bytes()
            if packaged != original:
                raise ValueError(f"Font changed or missing in APK: {name}")
            print(f"Verified APK font {weight}: {name}, sha256={digest(packaged)}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--archive", type=Path, help="Use an already downloaded official ZIP")
    group.add_argument("--verify-apk", type=Path, help="Verify manifest and exact packaged font bytes")
    args = parser.parse_args()
    if args.verify_apk:
        verify_apk(args.verify_apk)
    else:
        prepare(args.archive)
