#!/usr/bin/env bash
set -euo pipefail

apk="${1:?path to APK}"
sdk="${ANDROID_SDK_ROOT:-${ANDROID_HOME:?Android SDK not configured}}"
tools="$(find "$sdk/build-tools" -mindepth 1 -maxdepth 1 -type d | sort -V | tail -n1)"
[[ -x "$tools/apksigner" && -x "$tools/aapt2" ]]

details="$("$tools/apksigner" verify --print-certs "$apk")"
fingerprints="$(awk -F ': ' '/^Signer #[0-9]+ certificate SHA-256 digest: / {print $2}' <<< "$details")"
[[ "$fingerprints" =~ ^[0-9a-f]{64}$ ]]
badging="$("$tools/aapt2" dump badging "$apk")"
identity="$(grep '^package:' <<< "$badging")"
read -r name code version < <(python3 - "$identity" <<'PY'
import re, sys
data = dict(re.findall(r"([A-Za-z]+)='([^']*)'", sys.argv[1]))
print(data['name'], int(data['versionCode']), data['versionName'])
PY
)
declared="$(awk '/^version: / {print $2}' pubspec.yaml)"
[[ "$name" == com.carryyu.glassseek.deepseek_glass ]]
[[ "$version" == "${declared%+*}" && "$code" == "${declared##*+}" ]]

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
  printf '### 安装\n\n%s\n\n' "$review"
  printf '### 本版更新\n\n'
  printf '%s\n' \
    '- 受管草稿与课堂转录恢复，项目与课堂资料引用可回溯。' \
    '- 支持知识收藏、跨对话引用和跳回原文。' \
    '- 导出前可选择消息和预览。PDF 支持搜索、复制中英文正文，保留长图并新增 JSON 数据导出。' \
    '- 课堂默认使用精准模式。未经真实 API 对照测试的连续模式不开放。'
} > "$(dirname "$apk")/RELEASE_BODY.md"
