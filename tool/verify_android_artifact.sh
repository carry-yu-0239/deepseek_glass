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

# Fingerprint of the signing certificate from the verified published v0.2.0 APK.
baseline=086e9a51da31973832a70ce6ed30587e5322f979a62acc33482c94dfc8c82f14
if [[ "$fingerprints" == "$baseline" ]]; then
  signer_match=yes
  review='安装包签名证书与 v0.2.0 一致。尚未进行真机覆盖安装和数据迁移测试。'
else
  signer_match=no
  review='安装包签名证书与 v0.2.0 不一致，Android 不能直接覆盖安装。不建议卸载旧版，卸载会删除旧版的本地数据。'
fi

report="$(dirname "$apk")/SIGNING.txt"
{
  printf 'package=%s\nversionCode=%s\nversionName=%s\n' "$name" "$code" "$version"
  printf 'certificate_sha256=%s\nv0.2.0_certificate_sha256=%s\ncertificate_matches_v0.2.0=%s\n' \
    "$fingerprints" "$baseline" "$signer_match"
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
    '- 受管草稿与课堂转录恢复，项目与课堂资料引用可回溯。' \
    '- 支持知识收藏、跨对话引用和跳回原文。' \
    '- 导出前可选择消息和预览。PDF 支持搜索、复制中英文正文，保留长图并新增 JSON 数据导出。' \
    '- 课堂默认使用精准模式。未经真实 API 对照测试的连续模式不开放。'
} > "$(dirname "$apk")/RELEASE_BODY.md"
