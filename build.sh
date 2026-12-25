#!/usr/bin/env bash
# 将 src/*.sh 合并为可独立分发的单文件 termux-qemu-tool.sh，并更新 version。
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
OUT="$ROOT/termux-qemu-tool.sh"
TMP="$OUT.tmp.$$"
trap 'rm -f "$TMP"' EXIT

: > "$TMP"
first=1
for f in "$ROOT"/src/[0-9][0-9]-*.sh; do
    if (( first == 0 )); then printf '\n' >> "$TMP"; fi
    cat "$f" >> "$TMP"
    first=0
done

bash -n "$TMP"
mv -f "$TMP" "$OUT"
chmod +x "$OUT" 2>/dev/null || true

local_version=$(sed -n 's/^LOCAL_VERSION="\([0-9][0-9]*\)".*/\1/p' "$ROOT/src/00-header.sh" | head -n 1)
if [[ -n "$local_version" ]]; then
    printf '%s\n' "$local_version" > "$ROOT/version"
fi
printf 'Built %s (%s bytes, build %s)\n' "$OUT" "$(wc -c < "$OUT" | tr -d ' ')" "$local_version"
