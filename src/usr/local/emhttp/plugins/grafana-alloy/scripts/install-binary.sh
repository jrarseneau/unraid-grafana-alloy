#!/bin/bash
# Install the pinned Alloy binary into /usr/local/bin (RAM) from the zip cached on flash.
# Downloads (with retries) only when the cached zip is missing or fails its SHA256 check.
# Never uses the GitHub API and never depends on "latest".
. "${ALLOY_EMHTTP:-/usr/local/emhttp/plugins/grafana-alloy}/scripts/common.sh"

ver=$(pinned_version); sha=$(pinned_sha256); base=$(pinned_urlbase)
if [ -z "$ver" ] || [ -z "$sha" ] || [ -z "$base" ]; then echo "version.env is missing or incomplete: $VERSION_ENV"; exit 1; fi

if [ "$(installed_version)" = "$ver" ]; then echo "Alloy v$ver already installed."; exit 0; fi

zip="$PKG_DIR/alloy-$ver-linux-amd64.zip"
mkdir -p "$PKG_DIR"

sha_ok() { [ -f "$1" ] && [ "$(sha256sum "$1" | awk '{print $1}')" = "$sha" ]; }

if ! sha_ok "$zip"; then
  rm -f "$zip"
  avail=$(df --output=avail -k "$PKG_DIR" 2>/dev/null | tail -1 | tr -d ' ')
  if [ -n "$avail" ] && [ "$avail" -lt 250000 ]; then echo "Not enough free space in $PKG_DIR (${avail}K)"; exit 1; fi
  echo "Downloading Alloy v$ver (~146 MB)..."
  ok=""
  for i in 1 2 3 4 5 6 7 8; do
    if curl -fL --connect-timeout 15 --retry 2 --retry-delay 5 -o "$zip.part" "$base/alloy-linux-amd64.zip"; then
      mv -f "$zip.part" "$zip"; ok=1; break
    fi
    echo "  attempt $i failed; retrying in 10s (network may still be coming up)"
    rm -f "$zip.part"; sleep 10
  done
  [ -n "$ok" ] || { echo "Download failed."; exit 1; }
  sha_ok "$zip" || { echo "SHA256 mismatch for $zip - refusing to install."; rm -f "$zip"; exit 1; }
fi

echo "Installing Alloy v$ver from cache..."
mkdir -p "$(dirname "$BIN")"
if ! unzip -p "$zip" alloy-linux-amd64 > "$BIN.new"; then rm -f "$BIN.new"; echo "unzip failed"; exit 1; fi
chmod 755 "$BIN.new"
got=$("$BIN.new" --version 2>/dev/null | head -1 | sed -n 's/.*version v\([0-9][0-9.]*\).*/\1/p')
if [ "$got" != "$ver" ]; then rm -f "$BIN.new"; echo "Installed binary reports '$got', expected '$ver'."; exit 1; fi
mv -f "$BIN.new" "$BIN"

# keep only the current package on flash
for old in "$PKG_DIR"/alloy-*-linux-amd64.zip; do [ "$old" = "$zip" ] || rm -f "$old"; done
echo "Alloy v$ver installed."
