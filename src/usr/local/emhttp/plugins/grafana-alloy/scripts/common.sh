#!/bin/bash
# Shared helpers for the Grafana Alloy Unraid plugin.
# Sourced by rc.alloy, apply.sh, genconfig.sh and install-binary.sh.
# Every path can be overridden with ALLOY_* env vars so the scripts can be
# tested off-box against a scratch directory.

EMHTTP="${ALLOY_EMHTTP:-/usr/local/emhttp/plugins/grafana-alloy}"
BOOT="${ALLOY_BOOT:-/boot/config/plugins/grafana-alloy}"
CFG_FILE="${ALLOY_CFG:-$BOOT/grafana-alloy.cfg}"
DEFAULT_CFG="${ALLOY_DEFAULT_CFG:-$EMHTTP/default.cfg}"
CUSTOM_DIR="${ALLOY_CUSTOM:-$BOOT/custom}"
PKG_DIR="${ALLOY_PKG:-$BOOT/packages}"
BIN="${ALLOY_BIN:-/usr/local/bin/alloy}"
RUNDIR="${ALLOY_RUNDIR:-/var/lib/grafana-alloy}"
CONF_DIR="$RUNDIR/conf"
PIDFILE="${ALLOY_PIDFILE:-/var/run/grafana-alloy.pid}"
LOCKFILE="${ALLOY_LOCK:-/var/run/grafana-alloy.lock}"
LOGFILE="${ALLOY_LOGFILE:-/var/log/grafana-alloy.log}"
VERSION_ENV="${ALLOY_VERSION_ENV:-$EMHTTP/version.env}"
VARINI="${ALLOY_VARINI:-/var/local/emhttp/var.ini}"
DOCKER_SOCK="${ALLOY_DOCKER_SOCK:-/var/run/docker.sock}"
DOCKER_CFG="${ALLOY_DOCKER_CFG:-/boot/config/docker.cfg}"

declare -A CFG
ERRORS=()

say() { echo "$*"; logger -t alloy -- "$*" 2>/dev/null || true; }

# --- config -----------------------------------------------------------------
# Parse KEY="value" files WITHOUT sourcing them: values come from a web form and
# must never be executed.
cfg_load() {
  CFG=()
  local f line re='^[[:space:]]*([A-Z][A-Z0-9_]*)="(.*)"[[:space:]]*$'
  for f in "$DEFAULT_CFG" "$CFG_FILE"; do
    [ -r "$f" ] || continue
    while IFS= read -r line || [ -n "$line" ]; do
      line="${line%$'\r'}"
      if [[ $line =~ $re ]]; then CFG["${BASH_REMATCH[1]}"]="${BASH_REMATCH[2]}"; fi
    done < "$f"
  done
}
cfg() { printf '%s' "${CFG[$1]-}"; }

# Escape for an Alloy double-quoted string.
aq() { local s=$1; s=${s//\\/\\\\}; s=${s//\"/\\\"}; printf '%s' "$s"; }

# validate_cfg [strict]  -> fills ERRORS; strict also enforces required fields.
validate_cfg() {
  ERRORS=()
  local strict=${1:-}
  chk() { # key regex message
    local val=${CFG[$1]-}
    [[ $val =~ $2 ]] || ERRORS+=("$1: $3")
  }
  local url_re='^https?://[A-Za-z0-9._-]+(:[0-9]{1,5})?(/[A-Za-z0-9._~/%-]*)?$'
  local re_rx='^[]A-Za-z0-9_./*+?|()[^$-]*$'   # regex text: no quotes, spaces, backslashes or braces
  local re_job='^[A-Za-z0-9_./-]{1,64}$'
  local re_lname='^[A-Za-z_][A-Za-z0-9_]{0,30}$'
  chk SERVICE          '^(yes|no)$' "must be yes or no"
  chk HOST_LABEL       '^[A-Za-z0-9_.-]{0,63}$' "letters, digits, . _ - only (max 63)"
  chk HOST_LABEL_NAME  "$re_lname" "label name: letters, digits, _ (must not start with a digit)"
  chk EXTRA_LABELS     '^$|^[A-Za-z_][A-Za-z0-9_]*=[A-Za-z0-9_./:-]+(,[A-Za-z_][A-Za-z0-9_]*=[A-Za-z0-9_./:-]+)*$' "key=value pairs separated by commas (values: letters digits _ . / : -)"
  chk LOKI_URL         "^\$|$url_re" "must be an http(s) URL without query string"
  chk DOCKER_LOGS      '^(yes|no)$' "must be yes or no"
  chk DOCKER_JOB       "$re_job" "letters, digits, _ . / - (max 64)"
  chk DOCKER_APP_LABEL '^(yes|no)$' "must be yes or no"
  chk DOCKER_IMAGE_LABEL '^(yes|no)$' "must be yes or no"
  chk DOCKER_EXCLUDE   "$re_rx" "regex limited to A-Za-z0-9 _ . / * + ? | ( ) [ ] ^ \$ - (no quotes, spaces, backslashes, braces)"
  chk DROP_OLDER_HOURS '^[1-9][0-9]{0,3}$' "whole hours, 1-9999"
  chk SYSTEM_LOGS      '^(yes|no)$' "must be yes or no"
  chk SYSTEM_JOB       "$re_job" "letters, digits, _ . / - (max 64)"
  chk SYSTEM_EXCLUDE   "$re_rx" "regex limited to A-Za-z0-9 _ . / * + ? | ( ) [ ] ^ \$ - (no quotes, spaces, backslashes, braces)"
  chk SYSTEM_TAIL_FROM_END '^(yes|no)$' "must be yes or no"
  chk SYSTEM_DROP_OLDER_HOURS '^[0-9]{1,4}$' "whole hours, 0 = off"
  chk DOCKER_METRICS_JOB "$re_job" "letters, digits, _ . / - (max 64)"
  chk SYSTEM_METRICS_JOB "$re_job" "letters, digits, _ . / - (max 64)"
  chk SYSTEM_LOG_PATHS '^$|^(/[A-Za-z0-9_./*?-]+)(,/[A-Za-z0-9_./*?-]+)*$' "comma separated absolute paths (no spaces)"
  chk SYSLOG_LISTEN    '^$|^[A-Za-z0-9.-]+:[0-9]{1,5}$' "host:port, e.g. 0.0.0.0:514, or empty"
  chk SYSLOG_PROTO     '^(udp|tcp)$' "must be udp or tcp"
  chk SYSLOG_FORMAT    '^(rfc3164|rfc5424)$' "must be rfc3164 or rfc5424"
  chk METRICS_URL      "^\$|$url_re" "must be an http(s) URL without query string"
  chk DOCKER_METRICS   '^(yes|no)$' "must be yes or no"
  chk SYSTEM_METRICS   '^(yes|no)$' "must be yes or no"
  chk SCRAPE_INTERVAL  '^[0-9]{1,3}[sm]$' "e.g. 30s or 1m"
  chk HTTP_LISTEN      '^[0-9.]+:[0-9]{1,5}$' "ip:port, e.g. 0.0.0.0:12345"
  chk LOG_LEVEL        '^(debug|info|warn|error)$' "debug, info, warn or error"
  chk DATA_DIR         '^/[A-Za-z0-9_./-]+$' "absolute path, letters digits . _ - /"
  [[ ${CFG[DATA_DIR]-} == *..* ]] && ERRORS+=("DATA_DIR: '..' not allowed")
  if [ -n "$strict" ]; then
    [ -n "${CFG[LOKI_URL]-}" ] || ERRORS+=("LOKI_URL: required")
    # (an empty METRICS_URL simply disables the metrics fragment; only enabled scrapers need it)
    if [ "${CFG[DOCKER_METRICS]-}" = yes ] || [ "${CFG[SYSTEM_METRICS]-}" = yes ]; then
      [ -n "${CFG[METRICS_URL]-}" ] || ERRORS+=("METRICS_URL: required when metrics are enabled")
    fi
  fi
  [ ${#ERRORS[@]} -eq 0 ]
}

# --- environment checks ------------------------------------------------------
array_started() {
  [ -n "${ALLOY_SKIP_ARRAY:-}" ] && return 0
  grep -q '^mdState="STARTED"' "$VARINI" 2>/dev/null
}

docker_enabled() { grep -q '^DOCKER_ENABLED="yes"' "$DOCKER_CFG" 2>/dev/null; }

pinned_version() { sed -n 's/^ALLOY_VERSION=//p' "$VERSION_ENV" 2>/dev/null | head -1; }
pinned_sha256()  { sed -n 's/^ALLOY_SHA256=//p'  "$VERSION_ENV" 2>/dev/null | head -1; }
pinned_urlbase() { sed -n 's/^ALLOY_URL_BASE=//p' "$VERSION_ENV" 2>/dev/null | head -1; }

installed_version() {
  [ -x "$BIN" ] || return 1
  "$BIN" --version 2>/dev/null | head -1 | sed -n 's/.*version v\([0-9][0-9.]*\).*/\1/p'
}

http_port() { local l; l=$(cfg HTTP_LISTEN); printf '%s' "${l##*:}"; }

# --- process state -----------------------------------------------------------
pid_of() {
  local p
  [ -f "$PIDFILE" ] || return 1
  p=$(cat "$PIDFILE" 2>/dev/null)
  [[ $p =~ ^[0-9]+$ ]] || return 1
  [ -r "/proc/$p/cmdline" ] || return 1
  tr '\0' ' ' < "/proc/$p/cmdline" | grep -q alloy || return 1
  echo "$p"
}
is_running() { [ -n "$(pid_of)" ]; }
