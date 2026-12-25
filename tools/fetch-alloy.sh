#!/bin/bash
# Download the Alloy release pinned in build.py, verify its SHA256 and unpack it.
# Prints two lines: the binary path and the zip path (for tests/run-tests.sh).
# Usage: tools/fetch-alloy.sh [destdir]
set -euo pipefail
HERE=$(cd "$(dirname "$0")/.." && pwd)
DEST=${1:-"$HERE/.cache/alloy"}
read -r VER SHA < <(python3 -I - "$HERE" <<'PY'
import re, sys
s = open(sys.argv[1] + "/build.py").read()
print(re.search(r'ALLOY_VERSION = "([^"]+)"', s).group(1), re.search(r'ALLOY_SHA256 = "([^"]+)"', s).group(1))
PY
)
mkdir -p "$DEST"
ZIP="$DEST/alloy-$VER-linux-amd64.zip"
if [ ! -f "$ZIP" ] || [ "$(sha256sum "$ZIP" | awk '{print $1}')" != "$SHA" ]; then
  curl -fL --retry 3 -o "$ZIP" "https://github.com/grafana/alloy/releases/download/v$VER/alloy-linux-amd64.zip"
fi
echo "$SHA  $ZIP" | sha256sum -c - >&2
[ -x "$DEST/alloy-linux-amd64" ] || { unzip -o -q "$ZIP" -d "$DEST"; chmod +x "$DEST/alloy-linux-amd64"; }
echo "$DEST/alloy-linux-amd64"
echo "$ZIP"
