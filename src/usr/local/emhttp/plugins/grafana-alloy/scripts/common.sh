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
SOURCES_FILE="${ALLOY_SOURCES:-$BOOT/sources.conf}"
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
  chk SITE             '^[a-z0-9][a-z0-9_-]{0,31}$' "lowercase letters, digits, _ - (max 32)"
  chk SELF_METRICS     '^(yes|no)$' "must be yes or no"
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
  chk SYSTEM_LOG_PATHS '^$|^(/[A-Za-z0-9_./*? -]+)(,/[A-Za-z0-9_./*? -]+)*$' "comma separated absolute paths or globs (letters digits _ . / * ? - and spaces)"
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
  chk AUTO_UPDATE      '^(yes|no)$' "must be yes or no"
  chk AUTO_UPDATE_DELAY_DAYS '^[0-9]{1,3}$' "whole days, 0-999"
  chk LOKI_AUTH        '^(none|basic|bearer)$' "must be none, basic or bearer"
  chk LOKI_USER        '^[A-Za-z0-9_.@:-]{0,128}$' "letters, digits and _ . @ : - only"
  chk LOKI_TENANT      '^[A-Za-z0-9_.-]{0,150}$' "letters, digits and _ . - only"
  chk LOKI_TLS_SKIP_VERIFY '^(yes|no)$' "must be yes or no"
  chk LOKI_CA_FILE     '^$|^/[A-Za-z0-9_./-]+$' "absolute path or empty"
  chk METRICS_AUTH     '^(none|basic|bearer)$' "must be none, basic or bearer"
  chk METRICS_USER     '^[A-Za-z0-9_.@:-]{0,128}$' "letters, digits and _ . @ : - only"
  chk METRICS_TENANT   '^[A-Za-z0-9_.-]{0,150}$' "letters, digits and _ . - only"
  chk METRICS_TLS_SKIP_VERIFY '^(yes|no)$' "must be yes or no"
  chk METRICS_CA_FILE  '^$|^/[A-Za-z0-9_./-]+$' "absolute path or empty"
  [[ ${CFG[DATA_DIR]-} == *..* ]] && ERRORS+=("DATA_DIR: '..' not allowed")
  if [ -n "$strict" ]; then
    sync_secrets
    [ -n "${CFG[LOKI_URL]-}" ] || ERRORS+=("LOKI_URL: required")
    if [ "${CFG[LOKI_AUTH]-}" = basic ]; then
      [ -n "${CFG[LOKI_USER]-}" ] || ERRORS+=("LOKI_USER: required for basic auth")
      [ -s "$(secret_path loki-password)" ] || ERRORS+=("Loki password not set (Secrets section)")
    elif [ "${CFG[LOKI_AUTH]-}" = bearer ]; then
      [ -s "$(secret_path loki-token)" ] || ERRORS+=("Loki bearer token not set (Secrets section)")
    fi
    if [ -n "${CFG[METRICS_URL]-}" ]; then
      if [ "${CFG[METRICS_AUTH]-}" = basic ]; then
        [ -n "${CFG[METRICS_USER]-}" ] || ERRORS+=("METRICS_USER: required for basic auth")
        [ -s "$(secret_path metrics-password)" ] || ERRORS+=("Metrics password not set (Secrets section)")
      elif [ "${CFG[METRICS_AUTH]-}" = bearer ]; then
        [ -s "$(secret_path metrics-token)" ] || ERRORS+=("Metrics bearer token not set (Secrets section)")
      fi
    fi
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

# The plugin ships a pinned version (version.env). Auto-update records a newer one in
# version.override.env on flash; whichever is higher wins, so a later plugin release that
# raises the pin is never held back by an old override.
OVERRIDE_ENV="${ALLOY_VERSION_OVERRIDE:-$BOOT/version.override.env}"
env_val() { sed -n "s/^$2=//p" "$1" 2>/dev/null | head -1; }
effective_env() {
  local ov pv
  if [ -r "$OVERRIDE_ENV" ]; then
    ov=$(env_val "$OVERRIDE_ENV" ALLOY_VERSION); pv=$(env_val "$VERSION_ENV" ALLOY_VERSION)
    if [ -n "$ov" ] && [ "$(printf '%s\n%s\n' "$ov" "$pv" | sort -V | tail -1)" = "$ov" ] && [ "$ov" != "$pv" ]; then
      printf '%s' "$OVERRIDE_ENV"; return
    fi
  fi
  printf '%s' "$VERSION_ENV"
}
pinned_version() { env_val "$(effective_env)" ALLOY_VERSION; }
pinned_sha256()  { env_val "$(effective_env)" ALLOY_SHA256; }
pinned_urlbase() { env_val "$(effective_env)" ALLOY_URL_BASE; }

installed_version() {
  [ -x "$BIN" ] || return 1
  "$BIN" --version 2>/dev/null | head -1 | sed -n 's/.*version v\([0-9][0-9.]*\).*/\1/p'
}

http_port() { local l; l=$(cfg HTTP_LISTEN); printf '%s' "${l##*:}"; }
# Base URL of Alloy's local HTTP server (0.0.0.0 means "reach it on loopback").
api_base() { local l h; l=$(cfg HTTP_LISTEN); h=${l%:*}; [ "$h" = 0.0.0.0 ] && h=127.0.0.1; printf 'http://%s:%s' "$h" "${l##*:}"; }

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

# --- secrets -----------------------------------------------------------------
# Persistent copy: $BOOT/secrets on the flash drive, like other Unraid plugin
# credentials (FAT cannot enforce file modes, so keep the flash drive private).
# Alloy never reads the flash copy: at each start the files are copied into RAM
# ($RUNDIR/secrets, dir 700 / files 600) and the generated config points there.
# Secret values are never kept in the settings file or passed on a command line.
SECRET_STORE="${ALLOY_SECRETS:-$BOOT/secrets}"
SECRET_RUN="$RUNDIR/secrets"
SECRET_NAMES="loki-password loki-token metrics-password metrics-token"
secret_path() { printf '%s/%s' "$SECRET_RUN" "$1"; }
valid_secret_name() { local n; for n in $SECRET_NAMES; do [ "$n" = "$1" ] && return 0; done; return 1; }
sync_secrets() {
  local n
  ( umask 077; mkdir -p "$SECRET_RUN" ) 2>/dev/null || return 1
  chmod 700 "$SECRET_RUN" 2>/dev/null
  for n in $SECRET_NAMES; do rm -f "$SECRET_RUN/$n"; done
  for n in $SECRET_NAMES; do
    if [ -s "$SECRET_STORE/$n" ]; then
      ( umask 077; cp "$SECRET_STORE/$n" "$SECRET_RUN/$n" ) && chmod 600 "$SECRET_RUN/$n" 2>/dev/null
    fi
  done
  return 0
}

# --- log source rows (sources.conf) -------------------------------------------
# One source per line, ';'-separated (no field may contain ';'):
#   name;path-glob;job;labels;exclude-regex;start-at-beginning(yes|no);drop-older-hours;enabled
# validate_source_row <fields...>  -> prints reasons, returns 1 on error
RE_RX='^[]A-Za-z0-9_./*+?|()[^$-]*$'
RE_JOB='^[A-Za-z0-9_./-]{1,64}$'
RE_LABELS='^$|^[A-Za-z_][A-Za-z0-9_]*=[A-Za-z0-9_./:-]+(,[A-Za-z_][A-Za-z0-9_]*=[A-Za-z0-9_./:-]+)*$'
validate_source_row() {
  local name=$1 path=$2 job=$3 labels=$4 excl=$5 fromstart=$6 drop=$7 enabled=$8 bad=0
  [[ $name =~ ^[a-z][a-z0-9_]{0,31}$ ]]              || { echo "name '$name': lowercase letters, digits, _ (start with a letter, max 32)"; bad=1; }
  [[ $path =~ ^/[A-Za-z0-9_./*?\ -]+$ ]]             || { echo "$name: path must be an absolute path/glob (letters digits _ . / * ? - and spaces)"; bad=1; }
  [[ $job =~ $RE_JOB ]]                              || { echo "$name: job: letters digits _ . / - (max 64)"; bad=1; }
  [[ $labels =~ $RE_LABELS ]]                        || { echo "$name: labels: key=value pairs separated by commas"; bad=1; }
  if [[ $labels =~ (^|,)(job|filename|log_file|service_name|host|site|__[A-Za-z0-9_]*)= ]]; then echo "$name: labels may not set job, service_name, host, site, filename, log_file or names starting with __"; bad=1; fi
  [[ $excl =~ $RE_RX ]]                              || { echo "$name: exclude regex has characters that are not allowed"; bad=1; }
  [[ $fromstart =~ ^(yes|no)$ ]]                     || { echo "$name: start-at-beginning must be yes or no"; bad=1; }
  [[ $drop =~ ^[0-9]{1,4}$ ]]                        || { echo "$name: drop-older hours must be 0-9999"; bad=1; }
  [[ $enabled =~ ^(yes|no)$ ]]                       || { echo "$name: enabled must be yes or no"; bad=1; }
  return $bad
}

# --- scheduled auto-update ----------------------------------------------------
# Unraid merges /boot/config/plugins/*/*.cron into root's crontab via update_cron.
# Minute and hour (03:00-05:59) come from the hostname so many servers do not hit GitHub together.
manage_cron() {
  local f="$BOOT/autoupdate.cron" want="" ck
  if [ "$(cfg AUTO_UPDATE)" = yes ]; then
    ck=$(hostname 2>/dev/null | cksum | cut -d' ' -f1)
    want=$(printf '# Grafana Alloy: daily check for a new stable release\n%s %s * * * %s/scripts/update-alloy.sh --apply >/dev/null 2>&1\n' \
      "$((ck % 60))" "$((3 + ck % 3))" "$EMHTTP")
    if [ "$(cat "$f" 2>/dev/null)" != "${want%$'\n'}" ]; then mkdir -p "$BOOT"; printf '%s\n' "$want" | sed '/^$/d' > "$f"; fi
  else
    [ -e "$f" ] && rm -f "$f"
  fi
  if command -v update_cron >/dev/null 2>&1; then update_cron >/dev/null 2>&1; fi
  return 0
}
