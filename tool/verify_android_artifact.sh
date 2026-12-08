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

# Verified certificate fingerprints of both published upgrade baselines.
baseline_020=086e9a51da31973832a70ce6ed30587e5322f979a62acc33482c94dfc8c82f14
baseline_033=644bdef032e673948218dbba5f80085dd4175dd979cba4469fb5c7d66695adac
match_020=no
match_033=no
if [[ "$fingerprints" == "$baseline_020" ]]; then match_020=yes; fi
if [[ "$fingerprints" == "$baseline_033" ]]; then match_033=yes; fi
if [[ "$match_033" == no && "$match_020" == no ]]; then
  review='与 v0.3.3 和 v0.2.0 签名不同，无法直接覆盖安装。旧版有本地数据时请勿卸载。'
else
  review='签名对照见 SIGNING.txt；未验证覆盖安装和数据迁移。旧版有本地数据时请勿卸载。'
fi

report="$(dirname "$apk")/SIGNING.txt"
{
  printf 'package=%s\nversionCode=%s\nversionName=%s\n' "$name" "$code" "$version"
  printf 'certificate_sha256=%s\n' "$fingerprints"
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
  printf '### 安装\n\n**仅供新装，未完成安卓真机验收。**\n\n%s\n\n' "$review"
  printf '### 本版更新\n\n'
  printf '%s\n' \
    '- 整理回复下方的操作区，常用操作就地保留，其余收进菜单。' \
    '- 修复重复创建空白对话，不影响已有对话与草稿。' \
    '- 调整历史选中样式，统一对话与历史菜单的图标。' \
    '- 对话参数集中到分段控制和档位滑杆，保留继承与手动覆盖。'
} > "$(dirname "$apk")/RELEASE_BODY.md"
