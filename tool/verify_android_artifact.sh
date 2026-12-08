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

# Fingerprints from verified public APKs. v0.3.5 is the current upgrade baseline.
baseline_035=d16324f869042ed9b2babaca08ae459cfa4a9b7b2fe001af3830ba007a93aff5
baseline_034=a4f981f9ada08c96c97f55db3f5d2a6da18163d5ab5fa7ae32c4b26e1b07c08e
baseline_020=086e9a51da31973832a70ce6ed30587e5322f979a62acc33482c94dfc8c82f14
baseline_033=644bdef032e673948218dbba5f80085dd4175dd979cba4469fb5c7d66695adac
match_035=no
match_020=no
match_034=no
match_033=no
if [[ "$fingerprints" == "$baseline_035" ]]; then match_035=yes; fi
if [[ "$fingerprints" == "$baseline_020" ]]; then match_020=yes; fi
if [[ "$fingerprints" == "$baseline_033" ]]; then match_033=yes; fi
if [[ "$fingerprints" == "$baseline_034" ]]; then match_034=yes; fi
upgrade_match=no
if [[ "$match_035" == yes && "$code" -gt 19 ]]; then
  upgrade_match=yes
  review='与 v0.3.5 签名一致且版本号递增。覆盖安装与迁移验证由发布工作流另行确认。'
else
  review='此 APK 的签名与 v0.3.5 不同，无法覆盖安装。旧版有本地数据时请保留现有安装。'
fi
if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  printf 'upgrade_signer_match=%s\n' "$upgrade_match" >> "$GITHUB_OUTPUT"
fi

report="$(dirname "$apk")/SIGNING.txt"
{
  printf 'package=%s\nversionCode=%s\nversionName=%s\n' "$name" "$code" "$version"
  printf 'certificate_sha256=%s\n' "$fingerprints"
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
    '- 设置新增 .glassseek 加密备份，支持按数据类型恢复与增量合并。' \
    '- 原生端会话迁移到加密的 SQLite 记录，保留旧版数据作为回滚来源。' \
    '- 详见 [备份与迁移说明](https://github.com/carry-yu-0239/deepseek_glass/blob/v0.3.6/docs/backup-and-migration-v0.3.6.md)。'
} > "$(dirname "$apk")/RELEASE_BODY.md"
