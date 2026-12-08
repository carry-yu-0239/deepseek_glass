#!/usr/bin/env python3
"""Prepare the Prism 0.1.3 compatibility fix for Flutter's Web SceneBuilder."""
import json
from pathlib import Path
import shutil
from urllib.parse import unquote, urljoin, urlparse

root = Path(__file__).resolve().parent.parent
config = root / ".dart_tool/package_config.json"
packages = json.loads(config.read_text(encoding="utf-8"))["packages"]
package = next(item for item in packages if item["name"] == "prism_ui")
source = Path(unquote(urlparse(urljoin(config.as_uri(), package["rootUri"])).path))
target = root / ".dart_tool/prism_web_compat"
overrides = root / "pubspec_overrides.yaml"
override = "dependency_overrides:\n  prism_ui:\n    path: .dart_tool/prism_web_compat\n"
if overrides.exists() and overrides.read_text(encoding="utf-8") != override:
    raise SystemExit("Existing pubspec_overrides.yaml must be preserved.")
if source == target and overrides.is_file():
    raise SystemExit(0)
if "version: 0.1.3\n" not in (source / "pubspec.yaml").read_text(encoding="utf-8"):
    raise SystemExit("Review the Prism Web compatibility fix for the installed version.")
patch = "builder.pushClipRSuperellipse(corners.toRSuperellipse(rect));"
code = (source / "lib/liquid_glass.dart").read_text(encoding="utf-8")
if code.count(patch) != 1:
    raise SystemExit("Prism SceneBuilder call no longer matches the expected source.")
shutil.copytree(source, target, dirs_exist_ok=True)
(target / "lib/liquid_glass.dart").write_text(
    code.replace(
        patch,
        "builder.pushClipRSuperellipse(corners.toRSuperellipse(rect), "
        "clipBehavior: Clip.antiAlias);",
    ),
    encoding="utf-8",
)
overrides.write_text(override, encoding="utf-8")
