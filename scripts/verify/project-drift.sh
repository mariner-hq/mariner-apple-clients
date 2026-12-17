#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"
require_cmd xcodegen "brew install xcodegen"
require_file project.yml
require_file Mariner.xcodeproj/project.pbxproj

tmp="$(mktemp -d "${TMPDIR:-/tmp}/mariner-ios-project.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

# Snapshot the committed/current project, regenerate in place so relative
# source paths stay identical, then compare. Restore the snapshot on drift so
# a failing gate never mutates the working tree.
cp -R "$ROOT/Mariner.xcodeproj" "$tmp/Mariner.xcodeproj"
xcodegen generate --spec project.yml --quiet >/dev/null

diff_file="$LOGS/project-drift.diff"
if ! diff -ruN -x xcuserdata -x '*.xcuserstate' "$tmp/Mariner.xcodeproj" "$ROOT/Mariner.xcodeproj" >"$diff_file"; then
  rm -rf "$ROOT/Mariner.xcodeproj"
  cp -R "$tmp/Mariner.xcodeproj" "$ROOT/Mariner.xcodeproj"
  cat "$diff_file" >&2
  echo "ERROR: Mariner.xcodeproj is stale; run: xcodegen generate" >&2
  exit 1
fi
rm -f "$diff_file"
echo "OK - Mariner.xcodeproj matches project.yml"
