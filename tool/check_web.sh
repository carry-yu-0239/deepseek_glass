#!/usr/bin/env bash
# Build a Web release without rewriting the repository lockfile or package cache.
set -euo pipefail
cd "$(dirname "$0")/.."
output=${1:-build/web}
base_href=${2:-/}
[[ "$base_href" = /* && "$base_href" = */ ]]
mkdir -p "$output"
output=$(cd "$output" && pwd)
font_cache=${GLASSSEEK_WEB_FONT_CACHE:-build/web-font-cache}
mkdir -p "$font_cache"
font_cache=$(cd "$font_cache" && pwd)
flutter_bin=$(readlink -f "$(command -v flutter)")
flutter_sdk=$(dirname "$(dirname "$flutter_bin")")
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
# Leave the Android project unchanged. For Web only, let the engine load
# individual fallback fonts when needed; keep the original font as a PDF asset.
stage = dest.parent
pubspec = stage / 'pubspec.yaml'
font = '  fonts:\n    - family: GlassSeek CJK\n      fonts:\n        - asset: assets/pdf/document-sans.ttf\n'
text = pubspec.read_text()
if text.count(font) != 1:
    raise SystemExit('Unexpected GlassSeek font configuration.')
pubspec.write_text(text.replace(font, '', 1))
entry = stage / 'lib/main.dart'
text = entry.read_text()
text = text.replace(
    "import 'package:flutter/foundation.dart' show kIsWeb;\n", '',
).replace(
    "// Bundle a CJK fallback for browsers that cannot reach the engine font CDN.\n"
    "const _webFontFallback = kIsWeb ? <String>['GlassSeek CJK'] : null;\n\n", '',
).replace(
    '                  fontFamilyFallback: _webFontFallback,\n', '',
).replace(
    '            fontFamilyFallback: _webFontFallback,\n', '',
)
if '_webFontFallback' in text:
    raise SystemExit('Review the Web-only startup font override.')
entry.write_text(text)
# The campus game is an independent static page, opened only on demand.
# Add its Settings shortcut in the staged Web copy, never in the Android app.
settings = stage / 'lib/screens/settings_sheet.dart'
text = settings.read_text().replace(
    "import 'package:prism_ui/prism_ui.dart' as prism;\n",
    "import 'package:prism_ui/prism_ui.dart' as prism;\n"
    "import 'package:url_launcher/url_launcher.dart';\n",
    1,
)
save = '''                ElasticControl(
                  enabled: !_busy && _isDirty,
                  child: prism.FilledButton('''
if text.count(save) != 1 or "import 'package:url_launcher/url_launcher.dart';" not in text:
    raise SystemExit('Review the Web-only campus shortcut placement.')
shortcut = '''                ElasticControl(
                  child: prism.TextButton(
                    key: const ValueKey('settings-campus-playground'),
                    onPressed: () => launchUrl(
                      Uri.base.resolve('egg/GDUFE-playground/'),
                      webOnlyWindowName: '_blank',
                    ),
                    child: const Text('追风一圈'),
                  ),
                ),
'''
settings.write_text(text.replace(save, shortcut + save, 1))
# Patch only the private build copy of Prism UI 0.1.3.
def replace(file, old, new):
    path = dest / 'lib' / file
    text = path.read_text()
    if text.count(old) != 1:
        raise SystemExit(f'Unexpected Prism UI source ({file}); review the Web compatibility patch.')
    path.write_text(text.replace(old, new))

# Flutter 3.50.1 Web requires this argument; use the native SDK default.
call = 'builder.pushClipRSuperellipse(corners.toRSuperellipse(rect));'
replace('liquid_glass.dart', call, call[:-2] + ', clipBehavior: ui.Clip.antiAlias);')
# CanvasKit lacks the backdrop shader. Let its compositor frost the panes
# directly instead of having Prism replay and snapshot an offscreen atlas.
replace('liquid_glass_capture.dart',
        'if (!_hasHostAbove) {\n      _capture();',
        'if (ui.ImageFilter.isShaderFilterSupported && !_hasHostAbove) {\n      _capture();')
replace('liquid_glass.dart', '''    builder.addPicture(Offset.zero, _frost!);
    builder.pop();''', '''    var sigma = 0.0;
    if (!ui.ImageFilter.isShaderFilterSupported) {
      var cap = 5.0;
      var dpr = 1.0;
      for (Layer? layer = parent; layer != null; layer = layer.parent) {
        if (layer is _LiquidGlassHostLayer) {
          if (layer.quality == LiquidGlassQuality.standard) cap = 3.0;
          dpr = layer.devicePixelRatio;
          break;
        }
      }
      // Keep live frost for bounded surfaces like the dock and menus. Large
      // panes and small nested controls use their existing painted frost.
      final area = rect.width * rect.height;
      if (area >= 2400 && area * dpr * dpr <= 110000) {
        sigma = math.min(cap, style.haze > 0 ? style.hazeBlur : style.blur);
        // Keep physical blur cost bounded even on high-density screens.
        sigma = math.min(sigma, 8.0 / dpr);
      }
    }
    if (sigma > 0) {
      builder.pushBackdropFilter(ui.ImageFilter.blur(
        sigmaX: sigma, sigmaY: sigma, tileMode: TileMode.clamp,
      ));
    }
    builder.addPicture(Offset.zero, _frost!);
    if (sigma > 0) builder.pop();
    builder.pop();''')
(dest.parent / 'pubspec_overrides.yaml').write_text(
    'dependency_overrides:\n  prism_ui:\n    path: prism\n')
PY
root=$PWD
cd "$work"
flutter pub get "${pub_args[@]}"
flutter build web --release --no-pub --no-web-resources-cdn --web-content-hash --base-href "$base_href"
# Keep the engine's exact URL paths, without eager app asset registration.
"${GLASSSEEK_WEB_FONT_PYTHON:-python3}" "$root/tool/mirror_web_fonts.py" \
  "$flutter_sdk/bin/cache/flutter_web_sdk/lib/_engine/engine/font_fallback_data.dart" \
  build/web/fallback-fonts "$font_cache" "$root/assets/pdf/OFL.txt"
# GitHub Pages serves this as a static app.
touch build/web/.nojekyll
test -s build/web/index.html
test -s build/web/flutter_bootstrap.js
cmp web/egg/GDUFE-playground/index.html build/web/egg/GDUFE-playground/index.html
grep -Fq "<base href=\"$base_href\">" build/web/index.html
cp -a build/web/. "$output/"
