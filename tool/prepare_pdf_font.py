"""Prepare the PDF font for local builds/CI; nothing is downloaded at runtime.

Pass an existing, unmodified Debian trixie TTC to skip the network download.
Install the generator with: python -m pip install fonttools==4.61.1
"""
import argparse
import hashlib
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
from urllib.request import urlopen

ROOT = Path(__file__).resolve().parents[1]
DEB_URL = (
    "https://deb.debian.org/debian/pool/main/f/fonts-noto-cjk/"
    "fonts-noto-cjk_20240730+repack1-1_all.deb"
)
# https://packages.debian.org/trixie/all/fonts-noto-cjk/download
DEB_SHA256 = "f5dc28a754e17327d99f0a612134d92c8dd6187314ae967cb77f25df60860139"
TTC_SHA256 = "b76b0433203017ca80401b2ee0dd69350349871c4b19d504c34dbdd80541690a"
TTC_PATH = "usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc"


def sha256(path):
    with path.open("rb") as source:
        return hashlib.file_digest(source, "sha256").hexdigest()


def download_font(directory):
    deb = directory / "fonts.deb"
    digest = hashlib.sha256()
    with urlopen(DEB_URL, timeout=40) as response, deb.open("wb") as dest:
        size = 0
        for chunk in iter(lambda: response.read(128 * 1024), b""):
            size += len(chunk)
            if size > 57_000_000:
                raise ValueError("Unexpected package size")
            dest.write(chunk)
            digest.update(chunk)
    if digest.hexdigest() != DEB_SHA256:
        raise ValueError("Noto font package checksum mismatch")
    subprocess.run(["dpkg-deb", "-x", str(deb), str(directory)], check=True)
    return directory / TTC_PATH


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ttc", type=Path)
    args = parser.parse_args()
    with TemporaryDirectory(prefix="glassseek-pdf-font-") as staging:
        output = ROOT / "assets/pdf/document-sans.ttf"
        source = args.ttc if args.ttc is not None else download_font(Path(staging))
        if sha256(source) != TTC_SHA256:
            raise ValueError("Noto source font checksum mismatch")
        output.parent.mkdir(parents=True, exist_ok=True)
        temporary = output.with_suffix(".tmp")
        try:
            subprocess.run(
                [sys.executable, str(Path(__file__).with_name("convert_pdf_font.py")),
                 str(source), str(temporary)],
                check=True,
            )
            temporary.replace(output)
        finally:
            temporary.unlink(missing_ok=True)


if __name__ == "__main__":
    main()
