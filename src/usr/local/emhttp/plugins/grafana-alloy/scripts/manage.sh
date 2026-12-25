#!/bin/bash
# Fragment, log-source and secret management for the Grafana Alloy plugin.
# Sourced by rc.grafana-alloy (needs genconfig, cmd_reload, is_running).
# Every change is validated with the real `alloy validate` BEFORE it is written,
# so the GUI can never leave Alloy with a config that refuses to load.

FRAG_RE='^[A-Za-z0-9._-]{1,60}\.alloy$'
MAX_FRAG_BYTES=262144
MAX_SECRET_BYTES=4096

# validate_generated <tmpdir>  -> 0 if genconfig + alloy validate both succeed
validate_generated() {
  local tmp=$1 out
  out=$(genconfig "$tmp" 2>&1) || { echo "$out"; rm -rf "$tmp"; return 1; }
  if [ ! -x "$BIN" ]; then echo "Alloy binary not installed yet; cannot validate."; rm -rf "$tmp"; return 1; fi
  out=$("$BIN" validate "$tmp" 2>&1) || { echo "${out//$tmp\//}"; rm -rf "$tmp"; return 1; }
  rm -rf "$tmp"
  return 0
}

frag_ok_name() { [[ $1 =~ $FRAG_RE ]]; }

# stage_custom <stagedir> <name> <candidate-file|''>  : copy enabled fragments except <name>, add candidate as <name>
stage_custom() {
  local stg=$1 name=$2 cand=$3 f n
  rm -rf "$stg"; mkdir -p "$stg"
  for f in "$CUSTOM_DIR"/*.alloy; do
    [ -f "$f" ] || continue
    n=$(basename "$f"); [ "$n" = "$name" ] && continue
    cp "$f" "$stg/$n"
  done
  [ -n "$cand" ] && cp "$cand" "$stg/$name"
  return 0
}

check_with_custom() { # <name> <candidate-file|''>  -> validate config using a staged custom dir
  local stg="$RUNDIR/custom.stage"
  mkdir -p "$RUNDIR"
  stage_custom "$stg" "$1" "$2"
  ( CUSTOM_DIR=$stg; validate_generated "$RUNDIR/conf.check" )
  local rc=$?
  rm -rf "$stg"
  return $rc
}

cmd_frag_list() {
  local f n st
  for f in "$CUSTOM_DIR"/*.alloy "$CUSTOM_DIR"/*.alloy.disabled; do
    [ -f "$f" ] || continue
    n=$(basename "$f"); st=enabled
    case $n in *.disabled) n=${n%.disabled}; st=disabled;; esac
    printf '%s\t%s\t%s\n' "$n" "$st" "$(stat -c %s "$f")"
  done
}

cmd_frag_get() {
  local n=$1 f
  frag_ok_name "$n" || { echo "Invalid fragment name."; return 1; }
  for f in "$CUSTOM_DIR/$n" "$CUSTOM_DIR/$n.disabled"; do
    [ -f "$f" ] && { cat "$f"; return 0; }
  done
  echo "Fragment not found."; return 1
}

cmd_frag_save() {
  local n=$1 tmpf target size
  frag_ok_name "$n" || { echo "Invalid fragment name (letters, digits, . _ - and it must end in .alloy)."; return 1; }
  mkdir -p "$RUNDIR"
  tmpf=$(mktemp "$RUNDIR/frag.XXXXXX") || return 1
  head -c $((MAX_FRAG_BYTES + 1)) > "$tmpf"
  size=$(stat -c %s "$tmpf")
  if [ "$size" -gt "$MAX_FRAG_BYTES" ]; then rm -f "$tmpf"; echo "Fragment too large (max $MAX_FRAG_BYTES bytes)."; return 1; fi
  if [ "$size" -eq 0 ]; then rm -f "$tmpf"; echo "Fragment is empty."; return 1; fi
  cfg_load
  if ! check_with_custom "$n" "$tmpf"; then rm -f "$tmpf"; echo "NOT saved: the configuration does not validate."; return 1; fi
  mkdir -p "$CUSTOM_DIR"
  target="$CUSTOM_DIR/$n"; [ -f "$CUSTOM_DIR/$n.disabled" ] && target="$CUSTOM_DIR/$n.disabled"
  cp "$tmpf" "$target.new" && mv -f "$target.new" "$target"; rm -f "$tmpf"
  echo "Saved $(basename "$target"); configuration validates."
  if is_running; then cmd_reload; fi
}

cmd_frag_delete() {
  local n=$1
  frag_ok_name "$n" || { echo "Invalid fragment name."; return 1; }
  [ -f "$CUSTOM_DIR/$n" ] || [ -f "$CUSTOM_DIR/$n.disabled" ] || { echo "Fragment not found."; return 1; }
  cfg_load
  if [ -f "$CUSTOM_DIR/$n" ] && ! check_with_custom "$n" ""; then
    echo "NOT deleted: other configuration still depends on it (see errors above)."; return 1
  fi
  rm -f "$CUSTOM_DIR/$n" "$CUSTOM_DIR/$n.disabled"
  echo "Deleted $n."
  if is_running; then cmd_reload; fi
}

cmd_frag_toggle() {
  local n=$1
  frag_ok_name "$n" || { echo "Invalid fragment name."; return 1; }
  cfg_load
  if [ -f "$CUSTOM_DIR/$n" ]; then
    if ! check_with_custom "$n" ""; then echo "NOT disabled: other configuration depends on it."; return 1; fi
    mv -f "$CUSTOM_DIR/$n" "$CUSTOM_DIR/$n.disabled"; echo "Disabled $n."
  elif [ -f "$CUSTOM_DIR/$n.disabled" ]; then
    if ! check_with_custom "$n" "$CUSTOM_DIR/$n.disabled"; then echo "NOT enabled: it does not validate."; return 1; fi
    mv -f "$CUSTOM_DIR/$n.disabled" "$CUSTOM_DIR/$n"; echo "Enabled $n."
  else
    echo "Fragment not found."; return 1
  fi
  if is_running; then cmd_reload; fi
}

# --- log sources (sources.conf) -----------------------------------------------
cmd_sources_get() { [ -r "$SOURCES_FILE" ] && cat "$SOURCES_FILE"; return 0; }

cmd_sources_save() {
  local tmpf rows
  mkdir -p "$RUNDIR"
  tmpf=$(mktemp "$RUNDIR/sources.XXXXXX") || return 1
  head -c 65536 | tr -d '\r' | sed '/^[[:space:]]*$/d' > "$tmpf"
  rows=$(wc -l < "$tmpf")
  if [ "$rows" -gt 100 ]; then rm -f "$tmpf"; echo "Too many sources (max 100)."; return 1; fi
  cfg_load
  if ! ( SOURCES_FILE=$tmpf; validate_generated "$RUNDIR/conf.check" ); then
    rm -f "$tmpf"; echo "NOT saved."; return 1
  fi
  mkdir -p "$BOOT"
  cp "$tmpf" "$SOURCES_FILE.new" && mv -f "$SOURCES_FILE.new" "$SOURCES_FILE"; rm -f "$tmpf"
  echo "Saved $rows log source(s); configuration validates."
  if is_running; then cmd_reload; fi
}

# --- secrets ------------------------------------------------------------------
# Stored on flash ($SECRET_STORE) and mirrored into RAM for Alloy (see common.sh).
cmd_secret_set() {
  local n=$1 val
  valid_secret_name "$n" || { echo "Unknown secret."; return 1; }
  val=$(head -c $((MAX_SECRET_BYTES + 1)))
  if [ -z "$val" ]; then echo "Empty value; nothing saved."; return 1; fi
  if [ "${#val}" -gt "$MAX_SECRET_BYTES" ]; then echo "Value too long."; return 1; fi
  if [[ $val == *$'\n'* ]]; then echo "Value must be a single line."; return 1; fi
  ( umask 077; mkdir -p "$SECRET_STORE" \
    && printf '%s' "$val" > "$SECRET_STORE/$n.tmp" && mv -f "$SECRET_STORE/$n.tmp" "$SECRET_STORE/$n" ) \
    || { echo "Could not write the secret to $SECRET_STORE."; return 1; }
  chmod 600 "$SECRET_STORE/$n" 2>/dev/null
  sync_secrets
  echo "Secret '$n' saved. Restart Alloy to use it."
}

cmd_secret_clear() {
  local n=$1
  valid_secret_name "$n" || { echo "Unknown secret."; return 1; }
  rm -f "$SECRET_STORE/$n"
  sync_secrets
  echo "Secret '$n' cleared."
}

cmd_secret_status() {
  local n first=1
  printf '{'
  for n in $SECRET_NAMES; do
    [ $first -eq 1 ] || printf ','
    first=0
    if [ -s "$SECRET_STORE/$n" ]; then printf '"%s":true' "$n"; else printf '"%s":false' "$n"; fi
  done
  printf '}\n'
}
