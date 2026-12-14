"""Create a lighter browser copy; the full offline PDF font stays on demand."""
import sys
from pathlib import Path

from fontTools.ttLib import TTFont


def main():
    stage = Path(sys.argv[1])
    asset = "assets/web_fonts/glassseek-cjk.woff2"
    target = stage / asset
    target.parent.mkdir()
    with TTFont(stage / "assets/pdf/document-sans.ttf", recalcTimestamp=False) as font:
        font.flavor = "woff2"
        font.save(target)
    with (stage / "pubspec.yaml").open("a") as document:
        document.write(
            "  fonts:\n"
            "    - family: GlassSeek CJK\n"
            "      fonts:\n"
            f"        - asset: {asset}\n"
        )


if __name__ == "__main__":
    main()
