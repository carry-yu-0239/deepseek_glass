#!/usr/bin/env bash
set -euo pipefail
mkdir -p diagnosis
pkg=com.carryyu.glassseek.deepseek_glass
adb shell wm size 1080x2400
adb shell wm density 440
adb shell cmd uimode night yes
adb install -r diagnosis/app-release.apk
adb logcat -c
cleanup() {
  adb logcat -d -v threadtime > diagnosis/logcat.txt || true
  grep -iE 'flutter|AndroidRuntime|Impeller|Vulkan|FATAL EXCEPTION|shader|RenderFlex|ErrorWidget|EXCEPTION CAUGHT|Dart' diagnosis/logcat.txt > diagnosis/relevant-logcat.txt || true
  tail -n 150 diagnosis/relevant-logcat.txt || true
}
trap cleanup EXIT
adb shell am force-stop "$pkg"
adb shell am start -W -n "$pkg/.MainActivity" | tee diagnosis/start.txt
sleep 6
adb exec-out screencap -p > diagnosis/home-dark.png
capture_ui() {
  local name="$1"
  timeout 25s adb shell uiautomator dump /sdcard/window.xml > "diagnosis/$name-dump.txt" 2>&1 || true
  adb pull /sdcard/window.xml "diagnosis/$name.xml" >/dev/null 2>&1 || true
  adb shell rm /sdcard/window.xml || true
}
capture_ui home-dark
# The current UI has no semantics label on the settings icon. At 440dpi
# its center lies near x=986 and 105-145dp from the top; obtain the title's
# center from UIAutomator when possible, then tap the settings icon.
read -r x y < <(python3 - <<'PY'
import pathlib, re, xml.etree.ElementTree as ET
p=pathlib.Path('diagnosis/home-dark.xml')
x,y=986,180
if p.exists():
    try:
        for n in ET.parse(p).iter('node'):
            if n.get('text') == 'GlassSeek' or n.get('content-desc') == 'GlassSeek':
                vals=list(map(int,re.findall(r'\d+',n.attrib['bounds'])))
                if len(vals)==4:
                    y=(vals[1]+vals[3])//2+8
                    break
    except Exception:
        pass
print(x,y)
PY
)
adb shell input tap "$x" "$y"
sleep 3
adb exec-out screencap -p > diagnosis/settings-after-tap.png
capture_ui settings-after-tap
python3 - <<'PY'
from pathlib import Path
p=Path('diagnosis/settings-after-tap.xml')
if not p.exists():
    print('UI hierarchy unavailable; inspect screenshots and logcat.')
else:
    s=p.read_text()
    print('Settings visible:', '连接 DeepSeek' in s or 'DeepSeek API Key' in s)
PY
adb shell am force-stop "$pkg"
adb shell cmd uimode night no
adb shell am start -W -n "$pkg/.MainActivity"
sleep 5
adb exec-out screencap -p > diagnosis/home-light.png
capture_ui home-light
