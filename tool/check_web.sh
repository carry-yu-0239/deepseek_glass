#!/usr/bin/env bash
# Build a Web release without rewriting the repository lockfile or package cache.
set -euo pipefail
cd "$(dirname "$0")/.."
output=${1:-build/web}
base_href=${2:-/}
[[ "$base_href" = /* && "$base_href" = */ ]]
mkdir -p "$output"
output=$(cd "$output" && pwd)
test -s assets/pdf/document-sans.ttf
pub_args=()
if [[ "${GLASSSEEK_PUB_OFFLINE:-0}" == 1 ]]; then pub_args+=(--offline); fi
flutter pub get --enforce-lockfile "${pub_args[@]}"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp -R lib assets web pubspec.yaml pubspec.lock "$work/"
python3 - "$work" <<'PY'
import json, pathlib, shutil, sys, urllib.parse

config = pathlib.Path('.dart_tool/package_config.json').resolve()
package = next(p for p in json.loads(config.read_text())['packages'] if p['name'] == 'prism_ui')
source = pathlib.Path(urllib.parse.unquote(urllib.parse.urlparse(
    urllib.parse.urljoin(config.as_uri(), package['rootUri'])).path))
dest = pathlib.Path(sys.argv[1]) / 'prism'
shutil.copytree(source, dest)
# Flutter 3.50.1 Web requires this named argument; use the native SDK default.
# Fail if the pinned dependency changes so that the workaround can be reviewed.
file = dest / 'lib/liquid_glass.dart'
text = file.read_text()
call = 'builder.pushClipRSuperellipse(corners.toRSuperellipse(rect));'
if text.count(call) != 1:
    raise SystemExit('Unexpected Prism UI source; review the Web compatibility patch.')
file.write_text(text.replace(call, call[:-2] + ', clipBehavior: ui.Clip.antiAlias);'))
(dest.parent / 'pubspec_overrides.yaml').write_text(
    'dependency_overrides:\n  prism_ui:\n    path: prism\n')
PY
cd "$work"
flutter pub get "${pub_args[@]}"
flutter build web --release --no-pub --no-web-resources-cdn --web-content-hash --base-href "$base_href"
# GitHub Pages serves this as a static app.
touch build/web/.nojekyll
test -s build/web/index.html
test -s build/web/flutter_bootstrap.js
grep -Fq "<base href=\"$base_href\">" build/web/index.html
cp -a build/web/. "$output/"
