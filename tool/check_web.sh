#!/usr/bin/env bash
# Build an isolated Web scaffold without touching the checkout or package cache.
set -euo pipefail
cd "$(dirname "$0")/.."
test -s assets/pdf/document-sans.ttf
flutter pub get
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp -R lib assets pubspec.yaml pubspec.lock "$work/"
python3 - "$work" <<'PY'
import json, pathlib, shutil, sys, urllib.parse
config = pathlib.Path('.dart_tool/package_config.json').resolve()
package = next(p for p in json.loads(config.read_text())['packages'] if p['name']=='prism_ui')
source = pathlib.Path(urllib.parse.unquote(urllib.parse.urlparse(urllib.parse.urljoin(config.as_uri(), package['rootUri'])).path))
dest = pathlib.Path(sys.argv[1]) / 'prism'
shutil.copytree(source, dest)
# Flutter 3.50.1 Web requires this argument. Use the native SDK default.
file = dest / 'lib/liquid_glass.dart'
text = file.read_text()
call = 'builder.pushClipRSuperellipse(corners.toRSuperellipse(rect));'
assert text.count(call) == 1
file.write_text(text.replace(call, call[:-2] + ', clipBehavior: ui.Clip.antiAlias);'))
(dest.parent / 'pubspec_overrides.yaml').write_text('dependency_overrides:\n  prism_ui:\n    path: prism\n')
PY
cd "$work"
flutter create --no-pub --platforms=web --project-name=deepseek_glass .
flutter pub get
flutter build web --release --no-pub
