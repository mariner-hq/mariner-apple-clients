#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"
require_cmd xcodegen "brew install xcodegen"
require_file project.yml
require_file Mariner.xcodeproj/project.pbxproj

tmp="$(mktemp -d "${TMPDIR:-/tmp}/mariner-ios-project-drift.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

# Mirror the checkout under a temporary project root with symlinks to the
# checkout's top-level entries and a copied spec. XcodeGen reads through those
# links and writes the generated project inside the temp mirror with the same
# relative source paths, without touching the tracked project while other
# gates build against it.
cp "$ROOT/project.yml" "$tmp/project.yml"
shopt -s nullglob
for entry in "$ROOT"/* "$ROOT"/.[!.]*; do
  name="${entry##*/}"
  case "$name" in
    .git|.build|.swiftpm|Mariner.xcodeproj|project.yml) continue ;;
  esac
  ln -s "$entry" "$tmp/$name"
done
shopt -u nullglob

if ! (cd "$tmp" && xcodegen generate --spec project.yml --quiet) >/dev/null; then
  echo "ERROR: xcodegen generate failed for project-drift" >&2
  exit 1
fi

diff_file="$LOGS/project-drift.diff"
if ! diff -ruN -x xcuserdata -x '*.xcuserstate' "$ROOT/Mariner.xcodeproj" "$tmp/Mariner.xcodeproj" >"$diff_file"; then
  cat "$diff_file" >&2
  echo "ERROR: Mariner.xcodeproj is stale; run: xcodegen generate" >&2
  exit 1
fi
rm -f "$diff_file"
echo "OK - Mariner.xcodeproj matches project.yml"
