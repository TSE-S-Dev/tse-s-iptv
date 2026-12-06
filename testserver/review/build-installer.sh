#!/usr/bin/env bash
# Builds a single self-contained installer for the App Review server:
#   testserver/review/build-installer.sh [output]   (default testserver/review/dist/tse-s-review-installer.sh)
# Copy the result to the server and run: sudo bash tse-s-review-installer.sh install --domain ... | --http-port ...
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/.." && pwd)"
out="${1:-$here/dist/tse-s-review-installer.sh}"
mkdir -p "$(dirname "$out")"
tmp="$(mktemp)"; trap 'rm -f "$tmp"' EXIT
COPYFILE_DISABLE=1 tar -C "$root" --exclude='__pycache__' --exclude='*.pyc' --exclude='.DS_Store' --exclude='review/dist' \
    -czf "$tmp" Dockerfile .dockerignore server media/generate.sh tests review
{ cat "$here/install.sh"; echo "__PAYLOAD_BELOW__"; base64 < "$tmp" | fold -w 76; } > "$out"
chmod +x "$out"
echo "$out ($(du -h "$out" | cut -f1 | tr -d ' '), sha256 $(shasum -a 256 "$out" | cut -c1-16)...)"
