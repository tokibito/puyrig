#!/bin/sh
# Builds puyrig with the programs for the targets in it: first one for each kind of processor that a target may
# have, then puyrig itself around them. Also runs in the Git Bash of Windows.
# Usage: ./build.sh [TARGET] [FILE], such as ./build.sh windows-x64 dist/puyrig.exe. By default for this
# computer, as dist/puyrig
set -eu
cd "$(dirname "$0")"
output=${2:-dist/puyrig}
mkdir -p dist
rm -f agents/*.gz agents/*.sha256
for target in linux-x64 linux-arm64; do
  puy build puyrig --target $target -o dist/agent-$target
done
# Only now, or the second would have the first in it
for target in linux-x64 linux-arm64; do
  gzip -9 -c dist/agent-$target > agents/$target.gz
  if command -v sha256sum > /dev/null; then
    sha256sum dist/agent-$target
  else
    shasum -a 256 dist/agent-$target
  fi | cut -c1-64 > agents/$target.sha256
  rm dist/agent-$target
done
if [ -n "${1:-}" ]; then
  puy build puyrig --target "$1" -o "$output"
else
  puy build puyrig -o "$output"
fi
