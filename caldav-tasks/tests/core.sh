#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
temp="$(mktemp -d "${TMPDIR:-/tmp}/caldav-tasks-model.XXXXXXXX")"
trap 'rm -rf -- "$temp"' EXIT
mkdir "$temp/lib" "$temp/tests"
# Noctalia requires the .luau suffix; the standalone CLI resolves without it.
for file in "$root"/lib/*.luau "$root/tests/model.luau"; do
    sed -E 's/(require\("[^"]*)\.luau("\))/\1\2/g' "$file" > "$temp/${file#"$root/"}"
done
luau "$temp/tests/model.luau"
