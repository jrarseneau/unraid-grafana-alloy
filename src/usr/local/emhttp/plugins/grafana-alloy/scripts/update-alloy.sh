#!/bin/bash
# Update the Alloy binary safely.
#   update-alloy.sh --check   report whether a newer release is available (changes nothing)
#   update-alloy.sh --apply   what cron runs: only if "Auto-update" is on, the service is enabled,
#                             and the release is at least AUTO_UPDATE_DELAY_DAYS old
#   update-alloy.sh --now     update immediately (GUI button); ignores the auto-update setting and delay
#
# Safety rules, in order:
#   1. only the latest STABLE GitHub release (never a pre-release), and only within the same major version
#   2. the zip must match the SHA256 published in that release's SHA256SUMS
#   3. the new binary must report the expected version AND validate the CURRENT generated config
#   4. after the switch Alloy must answer /-/ready within the health timeout, otherwise the previous
#      binary is restored and restarted
# Every outcome is logged and (when Unraid's notify script exists) sent as a notification.
. "${ALLOY_EMHTTP:-/usr/local/emhttp/plugins/grafana-alloy}/scripts/common.sh"

API="${ALLOY_UPDATE_API:-https://api.github.com/repos/grafana/alloy/releases/latest}"
DL="${ALLOY_UPDATE_DL:-https://github.com/grafana/alloy/releases/download}"
STATE="$RUNDIR/update.state"
RC="$EMHTTP/scripts/rc.grafana-alloy"
HEALTH_TIMEOUT="${ALLOY_UPDATE_HEALTH_TIMEOUT:-60}"
NOTIFY="${ALLOY_NOTIFY:-/usr/local/emhttp/webGui/scripts/notify}"
mode=${1:---check}

notify() { # importance subject message
  [ -x "$NOTIFY" ] && "$NOTIFY" -e "Grafana Alloy" -s "$2" -d "$3" -i "$1" >/dev/null 2>&1
  return 0
}
record() { # message
  mkdir -p "$RUNDIR"
  printf 'LAST_CHECK="%s"\nLAST_RESULT="%s"\n' "$(date +%s)" "${1//\"/}" > "$STATE"
  say "$1"
}
fail() { record "$1"; notify warning "Alloy update not applied" "$1"; exit 1; }

case $mode in --check|--apply|--now) ;; *) echo "Usage: $0 --check|--apply|--now"; exit 2;; esac
cfg_load
mkdir -p "$RUNDIR"

if [ "$mode" = --apply ]; then
  [ "$(cfg AUTO_UPDATE)" = yes ] || exit 0
  if [ "$(cfg SERVICE)" != yes ]; then record "Auto-update skipped: Alloy is disabled."; exit 0; fi
fi

exec 8>"$LOCKFILE.update"
flock -n 8 || { echo "Another update is already running."; exit 1; }

# ---- 1. what is the latest stable release? --------------------------------------------
json=$(curl -fsS -m 30 -H 'Accept: application/vnd.github+json' "$API") \
  || { [ "$mode" = --check ] && { echo "Could not reach the release API."; exit 1; }; fail "Could not reach the release API."; }
tag=$(printf '%s' "$json" | sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p' | head -1)
pub=$(printf '%s' "$json" | sed -n 's/.*"published_at": *"\([^"]*\)".*/\1/p' | head -1)
if printf '%s' "$json" | grep -Eq '"(prerelease|draft)": *true'; then
  record "Latest release is a pre-release or draft; ignoring."; exit 0
fi
if ! [[ $tag =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  record "Latest release tag '${tag:-none}' is not a plain stable version; ignoring."; exit 0
fi
latest=${tag#v}
cur=$(pinned_version)
[ -n "$cur" ] || { record "No pinned version found."; exit 1; }

if [ "${latest%%.*}" != "${cur%%.*}" ]; then
  record "Alloy v$latest is a new major version (current v$cur): not updated automatically; read the release notes first."
  exit 0
fi
if [ "$latest" = "$cur" ] || [ "$(printf '%s\n%s\n' "$cur" "$latest" | sort -V | tail -1)" != "$latest" ]; then
  record "Alloy v$cur is up to date (latest release v$latest)."; exit 0
fi

pubep=$(date -d "$pub" +%s 2>/dev/null || echo 0)
days=$(( ( $(date +%s) - pubep ) / 86400 ))
delay=$(cfg AUTO_UPDATE_DELAY_DAYS)
if [ "$mode" = --check ]; then
  msg="Update available: v$latest (current v$cur), released $days day(s) ago."
  [ "$days" -lt "$delay" ] && msg+=" Auto-update will wait until it is $delay day(s) old."
  record "$msg"; echo "$msg"; exit 0
fi
if [ "$mode" = --apply ] && [ "$days" -lt "$delay" ]; then
  record "Alloy v$latest is only $days day(s) old; waiting until $delay."; exit 0
fi

# ---- 2. download and verify -----------------------------------------------------------
work=$(mktemp -d "$RUNDIR/update.XXXXXX") || fail "Cannot create a work directory."
trap 'rm -rf "$work"' EXIT
say "Updating Alloy v$cur -> v$latest ..."
curl -fL --connect-timeout 15 --retry 3 --retry-delay 5 -o "$work/SHA256SUMS" "$DL/$tag/SHA256SUMS" \
  || fail "Could not download SHA256SUMS for v$latest."
expected=$(awk '$2=="alloy-linux-amd64.zip" || $2=="*alloy-linux-amd64.zip" {print $1}' "$work/SHA256SUMS" | head -1)
[[ $expected =~ ^[0-9a-f]{64}$ ]] || fail "SHA256SUMS for v$latest has no valid entry for alloy-linux-amd64.zip."
curl -fL --connect-timeout 15 --retry 3 --retry-delay 5 -o "$work/alloy.zip" "$DL/$tag/alloy-linux-amd64.zip" \
  || fail "Could not download Alloy v$latest."
actual=$(sha256sum "$work/alloy.zip" | awk '{print $1}')
[ "$actual" = "$expected" ] || fail "SHA256 mismatch for Alloy v$latest; refusing to install."

unzip -p "$work/alloy.zip" alloy-linux-amd64 > "$work/alloy" 2>/dev/null || fail "Could not unpack Alloy v$latest."
chmod 755 "$work/alloy"
got=$("$work/alloy" --version 2>/dev/null | head -1 | sed -n 's/.*version v\([0-9][0-9.]*\).*/\1/p')
[ "$got" = "$latest" ] || fail "Downloaded binary reports v${got:-?}, expected v$latest."

# ---- 3. does the new binary accept the config this server actually uses? ---------------
if out=$(ALLOY_BIN="$work/alloy" "$RC" validate 2>&1); then :; else
  fail "Alloy v$latest rejects the current configuration, so it was not installed: $(printf '%s' "$out" | head -2 | tr '\n' ' ' | cut -c1-200)"
fi

# ---- 4. switch, health-check, roll back on failure -------------------------------------
prev="$RUNDIR/alloy.prev"
had_prev=""
if [ -x "$BIN" ]; then cp -p "$BIN" "$prev" && had_prev=1; fi
mkdir -p "$PKG_DIR" "$(dirname "$BIN")"
cp "$work/alloy.zip" "$PKG_DIR/alloy-$latest-linux-amd64.zip.part" && mv -f "$PKG_DIR/alloy-$latest-linux-amd64.zip.part" "$PKG_DIR/alloy-$latest-linux-amd64.zip" \
  || fail "Could not cache the new package on flash."
cp "$work/alloy" "$BIN.new" && mv -f "$BIN.new" "$BIN"
had_override=""
if [ -f "$OVERRIDE_ENV" ]; then cp -p "$OVERRIDE_ENV" "$work/override.prev" && had_override=1; fi
printf 'ALLOY_VERSION=%s\nALLOY_SHA256=%s\nALLOY_URL_BASE=%s\n' "$latest" "$expected" "$DL/$tag" > "$OVERRIDE_ENV.new" \
  && mv -f "$OVERRIDE_ENV.new" "$OVERRIDE_ENV"

if is_running; then
  "$RC" restart >/dev/null 2>&1 8>&-
  healthy=""
  for _ in $(seq 1 "$HEALTH_TIMEOUT"); do
    if is_running && curl -fsS -m 2 "$(api_base)/-/ready" >/dev/null 2>&1; then healthy=1; break; fi
    sleep 1
  done
  if [ -z "$healthy" ]; then
    # roll back
    if [ -n "$had_prev" ]; then mv -f "$prev" "$BIN"; fi
    if [ -n "$had_override" ]; then cp -p "$work/override.prev" "$OVERRIDE_ENV"; else rm -f "$OVERRIDE_ENV"; fi
    rm -f "$PKG_DIR/alloy-$latest-linux-amd64.zip"
    "$RC" stop >/dev/null 2>&1 8>&-; "$RC" start >/dev/null 2>&1 8>&-
    record "Alloy v$latest was not healthy after the update; rolled back to v$cur."
    notify alert "Alloy update rolled back" "v$latest did not become ready; restored v$cur."
    exit 1
  fi
fi

# keep only the current package on flash
for old in "$PKG_DIR"/alloy-*-linux-amd64.zip; do
  [ "$old" = "$PKG_DIR/alloy-$latest-linux-amd64.zip" ] || rm -f "$old"
done
rm -f "$prev"
record "Updated Alloy v$cur -> v$latest."
notify normal "Alloy updated" "Grafana Alloy was updated from v$cur to v$latest."
exit 0
