#!/usr/bin/env bash
set -euo pipefail

apk="${1:?path to APK}"
fail() { printf 'APK verification failed: %s\n' "$*" >&2; exit 1; }
sdk="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-}}"
[[ -f "$apk" ]] || fail "APK not found: $apk"
[[ -n "$sdk" && -d "$sdk/build-tools" ]] || fail 'Android SDK build-tools not configured'
build_tools=''
while IFS= read -r dir; do
  if [[ -x "$dir/apksigner" && -x "$dir/aapt2" ]]; then
    build_tools="$dir"
    break
  fi
done < <(find "$sdk/build-tools" -mindepth 1 -maxdepth 1 -type d | sort -Vr)
[[ -n "$build_tools" ]] || fail "No build-tools installation contains apksigner and aapt2 in $sdk"
printf 'Verifying with Android build-tools %s\n' "${build_tools##*/}"

if ! details="$("$build_tools/apksigner" verify --verbose --print-certs "$apk")"; then
  printf '%s\n' "$details" >&2
  fail 'apksigner could not verify APK integrity'
fi
# Recent build-tools identify the signing scheme (e.g. "V2 Signer:"),
# whereas older builds print a numbered signer without a scheme.
signer_count="$(awk '/^Number of signers: / {print $NF}' <<< "$details" | tr -d '\r')"
[[ -z "$signer_count" || "$signer_count" == 1 ]] ||
  fail "Expected one signer, got: $signer_count"
fingerprints="$(awk '
  { sub(/\r$/, "") }
  /^[[:space:]]*(Signer #[0-9]+|V[0-9]+([.][0-9]+)? Signer( #[0-9]+)?:) certificate SHA-256 digest:[[:space:]]*/ {
    sub(/^[[:space:]]*(Signer #[0-9]+|V[0-9]+([.][0-9]+)? Signer( #[0-9]+)?:) certificate SHA-256 digest:[[:space:]]*/, "")
    gsub(/[:[:space:]]/, "")
    print tolower($0)
  }
' <<< "$details" | sort -u)"
if [[ ! "$fingerprints" =~ ^[0-9a-f]{64}$ ]]; then
  printf '%s\n' "$details" >&2
  fail 'Expected exactly one SHA-256 signing certificate'
fi
badging="$("$build_tools/aapt2" dump badging "$apk")" || fail 'aapt2 could not read APK metadata'
identity="$(grep '^package:' <<< "$badging")" || fail 'No package metadata found'
if ! fields="$(python3 - "$identity" <<'APK_IDENTITY'
import re, sys
data = dict(re.findall(r"([A-Za-z]+)='([^']*)'", sys.argv[1]))
print(data['name'], int(data['versionCode']), data['versionName'])
APK_IDENTITY
)"; then
  fail "Could not parse package metadata: $identity"
fi
read -r name code version <<< "$fields"
declared="$(awk '/^version:[[:space:]]/ {print $2}' pubspec.yaml | tr -d '\r')"
[[ "$name" == com.carryyu.glassseek.deepseek_glass ]] || fail "Unexpected package name: $name"
[[ "$version" == "${declared%+*}" && "$code" == "${declared##*+}" ]] ||
  fail "APK version $version+$code differs from pubspec version $declared"

# Release v0.3.9 SIGNING.txt. Older comparisons are informational.
baseline_039=8eac5c741ec4579c9691c10d2404ae1d44e315e588cf47e9d45c341462bfca41
baseline_038=0ef310b88ab8a892b0856eaf90df8164634cfda2d73e6db65dcc23249ae7bed1
baseline_037=ed8763a7109da84e6ecfd79ad7bbdf9952f33c598424382fa09155d1331cbd55
baseline_035=d16324f869042ed9b2babaca08ae459cfa4a9b7b2fe001af3830ba007a93aff5
baseline_034=a4f981f9ada08c96c97f55db3f5d2a6da18163d5ab5fa7ae32c4b26e1b07c08e
baseline_020=086e9a51da31973832a70ce6ed30587e5322f979a62acc33482c94dfc8c82f14
baseline_033=644bdef032e673948218dbba5f80085dd4175dd979cba4469fb5c7d66695adac
match_020=no
match_034=no
match_033=no
if [[ "$fingerprints" == "$baseline_020" ]]; then match_020=yes; fi
if [[ "$fingerprints" == "$baseline_033" ]]; then match_033=yes; fi
if [[ "$fingerprints" == "$baseline_034" ]]; then match_034=yes; fi
match_035=no
if [[ "$fingerprints" == "$baseline_035" ]]; then match_035=yes; fi
upgrade_match=no
match_037=no
if [[ "$fingerprints" == "$baseline_037" ]]; then match_037=yes; fi
match_038=no
if [[ "$fingerprints" == "$baseline_038" ]]; then match_038=yes; fi
match_039=no
if [[ "$fingerprints" == "$baseline_039" ]]; then match_039=yes; fi
if [[ "$match_039" == yes && "$code" -gt 23 ]]; then
  upgrade_match=yes
  review='与 v0.3.9 签名一致且版本号递增，尚未进行真机覆盖安装与数据迁移验证。'
else
  review='仅供新装、不能覆盖升级、不要为安装而卸载旧版。'
fi
if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  printf 'upgrade_signer_match=%s\n' "$upgrade_match" >> "$GITHUB_OUTPUT"
fi

report="$(dirname "$apk")/SIGNING.txt"
{
  printf 'package=%s\nversionCode=%s\nversionName=%s\n' "$name" "$code" "$version"
  printf 'certificate_sha256=%s\n' "$fingerprints"
  printf 'v0.3.9_certificate_sha256=%s\ncertificate_matches_v0.3.9=%s\n' "$baseline_039" "$match_039"
  printf 'v0.3.8_certificate_sha256=%s\ncertificate_matches_v0.3.8=%s\n' "$baseline_038" "$match_038"
  printf 'v0.3.7_certificate_sha256=%s\ncertificate_matches_v0.3.7=%s\n' "$baseline_037" "$match_037"
  printf 'v0.3.5_certificate_sha256=%s\ncertificate_matches_v0.3.5=%s\n' "$baseline_035" "$match_035"
  printf 'v0.3.4_certificate_sha256=%s\ncertificate_matches_v0.3.4=%s\n' "$baseline_034" "$match_034"
  printf 'upgrade_signer_match=%s\n' "$upgrade_match"
  printf 'v0.3.3_certificate_sha256=%s\ncertificate_matches_v0.3.3=%s\n' "$baseline_033" "$match_033"
  printf 'v0.2.0_certificate_sha256=%s\ncertificate_matches_v0.2.0=%s\n' "$baseline_020" "$match_020"
} | tee "$report"

if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
  {
    printf '### APK identity\n\n```text\n'
    cat "$report"
    printf '```\n\n%s\n' "$review"
  } >> "$GITHUB_STEP_SUMMARY"
fi

{
  printf '### 安装\n\n%s\n\n' "$review"
  printf '### 本版更新\n\n'
  printf '%s\n' \
    '- 无需创建项目即可开始一节课，也能将已有对话转为课堂。下课后仍可补课件、继续提问。' \
    '- 「刚才没听懂」固定已转写片段，选中课件文字可回到原对话追问。' \
    '- 本课笔记保留当时的回答、问题与课堂出处，支持稍后再看和跨课程搜索。' \
    '- 录音、启动及安装体验待真机验证。'
} > "$(dirname "$apk")/RELEASE_BODY.md"
