"""Mirror Flutter's versioned Noto fallback catalog for lazy same-origin use."""
from concurrent.futures import ThreadPoolExecutor
import io
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys

from fontTools.ttLib import TTFont

CDN = "https://fonts.gstatic.com/s/"
FONT_PATH = re.compile(r"'(noto[a-z0-9]+/v[0-9]+/[A-Za-z0-9_-]+(?:\.[0-9]+)?\.woff2)'")


def valid_font(path):
    try:
        with path.open("rb") as file:
            header = file.read(12)
    except FileNotFoundError:
        return False
    return (
        len(header) == 12
        and header[:4] == b"wOF2"
        and 48 <= int.from_bytes(header[8:12], "big") == path.stat().st_size
        and path.stat().st_size <= 8 * 1024 * 1024
    )


def download(relative, cache):
    dest = cache / relative
    if not valid_font(dest):
        dest.parent.mkdir(parents=True, exist_ok=True)
        current = dest.with_suffix(f".{os.getpid()}.pending")
        try:
            subprocess.run(
                ["curl", "--fail", "--silent", "--show-error", "--retry", "2",
                 "--retry-delay", "1", "--max-time", "30", CDN + relative,
                 "--output", current],
                check=True, capture_output=True, text=True,
            )
            if not valid_font(current):
                raise RuntimeError(f"Invalid WOFF2 response: {relative}")
            current.replace(dest)
        except subprocess.CalledProcessError as failure:
            raise RuntimeError(f"Error mirroring {relative}: {failure.stderr.strip()}") from failure
        finally:
            current.unlink(missing_ok=True)
    return dest


def main(catalog, output, cache, ofl):
    source = catalog.read_text(encoding="utf-8")
    declared = set(re.findall(r"'([^']+\.(?:woff2|ttf))'", source))
    paths = sorted(set(FONT_PATH.findall(source)))
    if not 100 < len(paths) <= 1200 or set(paths) != declared:
        raise RuntimeError("Flutter fallback catalog changed: verify URLs and font licenses.")
    print(f"Checking {len(paths)} Flutter fallback fonts.", flush=True)
    with ThreadPoolExecutor(max_workers=24) as workers:
        files = list(workers.map(lambda path: download(path, cache), paths))
    # Font binaries are redistributed unchanged. Retain the original family
    # copyright records and include the SIL OFL text alongside them.
    notices = {}
    for relative, font_file in zip(paths, files):
        family = relative.split("/", 1)[0]
        if family not in notices:
            with TTFont(io.BytesIO(font_file.read_bytes())) as font:
                names = font["name"]
                terms = " ".join(names.getDebugName(index) or "" for index in (13, 14)).lower()
                if "apache" in terms:
                    raise RuntimeError(f"{family} no longer uses the expected SIL OFL.")
                notices[family] = names.getDebugName(0) or "(See font name table.)"
        target = output / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(font_file, target)
    license_text = ofl.read_text(encoding="utf-8")
    start = license_text.index("SIL OPEN FONT LICENSE Version 1.1")
    source_lines = "\n".join(f"{name}: {copyright}" for name, copyright in notices.items())
    (output / "OFL.txt").write_text(
        "Flutter Noto fallback fonts, copied without modification.\n"
        "Source: https://fonts.gstatic.com/s/ (versioned URLs in the Flutter Web SDK).\n\n"
        + source_lines + "\n\n" + license_text[start:],
        encoding="utf-8",
    )
    print(f"Mirrored {len(files)} files, {sum(file.stat().st_size for file in files):,} bytes.", flush=True)


if __name__ == "__main__":
    main(*(Path(argument).resolve() for argument in sys.argv[1:]))
