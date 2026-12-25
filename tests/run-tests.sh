#!/bin/bash
# Off-box tests for the Alloy plugin scripts. Needs the real Alloy binary:
#   ALLOY_TEST_BIN=/path/to/alloy-linux-amd64  ALLOY_TEST_ZIP=/path/to/alloy-linux-amd64.zip
# Uses a scratch sandbox; touches nothing outside it.
set -u
HERE=$(cd "$(dirname "$0")/.." && pwd)
SRC="$HERE/src/usr/local/emhttp/plugins/grafana-alloy"
: "${ALLOY_TEST_BIN:?set ALLOY_TEST_BIN}"; : "${ALLOY_TEST_ZIP:?set ALLOY_TEST_ZIP}"
SB=$(mktemp -d "${TMPDIR:-/tmp}/alloy-sb.XXXXXX")
PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); echo "  PASS  $*"; }
bad()  { FAIL=$((FAIL+1)); echo "  FAIL  $*"; }
check(){ local d=$1; shift; if "$@" >/dev/null 2>&1; then ok "$d"; else bad "$d"; fi; }
nocheck(){ local d=$1; shift; if "$@" >/dev/null 2>&1; then bad "$d"; else ok "$d"; fi; }

mkdir -p "$SB"/{boot/custom,boot/packages,run,data,dl,bin}
BINVER=$("$ALLOY_TEST_BIN" --version | head -1 | sed -n 's/.*version v\([0-9][0-9.]*\).*/\1/p')
ZSHA=$(sha256sum "$ALLOY_TEST_ZIP" | awk '{print $1}')
cp "$ALLOY_TEST_ZIP" "$SB/dl/alloy-linux-amd64.zip"
cat > "$SB/version.env" <<EOF
ALLOY_VERSION=$BINVER
ALLOY_SHA256=$ZSHA
ALLOY_URL_BASE=file://$SB/dl
EOF
export ALLOY_EMHTTP="$SRC" ALLOY_BOOT="$SB/boot" ALLOY_RUNDIR="$SB/run" ALLOY_PIDFILE="$SB/alloy.pid" \
  ALLOY_LOCK="$SB/alloy.lock" ALLOY_LOGFILE="$SB/grafana-alloy.log" ALLOY_VERSION_ENV="$SB/version.env" \
  ALLOY_SKIP_ARRAY=1 ALLOY_BIN="$ALLOY_TEST_BIN" ALLOY_PKG="$SB/boot/packages"
RC="$SRC/scripts/rc.grafana-alloy"
CFGF="$SB/boot/grafana-alloy.cfg"
setcfg() { # key=value ...  (writes a full cfg from defaults + overrides)
  cp "$SRC/default.cfg" "$CFGF"
  local kv; for kv in "$@"; do
    local k=${kv%%=*} v=${kv#*=}
    sed -i "/^$k=/d" "$CFGF"; printf '%s="%s"\n' "$k" "$v" >> "$CFGF"
  done
}
# Test host runs rootless Docker; point the plugin at its socket (the plugin default is /var/run/docker.sock).
[ -S "/run/user/$(id -u)/docker.sock" ] && export ALLOY_DOCKER_SOCK="/run/user/$(id -u)/docker.sock"
BASE=(SERVICE=yes LOKI_URL=http://127.0.0.1:3199/loki/api/v1/push HTTP_LISTEN=127.0.0.1:12399 DATA_DIR="$SB/data")

echo "== 1. settings validation"
. "$SRC/scripts/common.sh"
v() { setcfg "${BASE[@]}" "$@"; cfg_load; validate_cfg strict; }
check  "defaults + LOKI_URL valid"                v
nocheck "empty LOKI_URL rejected (strict)"        v LOKI_URL=
nocheck "quote injection in LOKI_URL rejected"    v 'LOKI_URL=http://x";evil="'
nocheck "shell metachar in HOST_LABEL rejected"   v 'HOST_LABEL=a$(id)b'
nocheck "newline-ish / space in log paths"        v 'SYSTEM_LOG_PATHS=/var/log/a b'
nocheck "relative DATA_DIR rejected"              v DATA_DIR=data
nocheck "DATA_DIR with .. rejected"               v DATA_DIR=/mnt/../etc
nocheck "bad yes/no rejected"                     v DOCKER_LOGS=maybe
nocheck "bad exclude regex chars rejected"        v 'DOCKER_EXCLUDE=a"b'
nocheck "metrics on without URL rejected"         v SYSTEM_METRICS=yes
check  "metrics on with URL valid"                v SYSTEM_METRICS=yes METRICS_URL=http://127.0.0.1:8428/api/v1/write
# cfg parser must never execute values
setcfg "${BASE[@]}" 'HOST_LABEL=$(touch '"$SB"'/PWNED)'; cfg_load
[ ! -e "$SB/PWNED" ] && ok "cfg parser does not execute values" || bad "cfg parser executed a value"

echo "== 2. generated config validates with the real alloy binary"
gen() { setcfg "${BASE[@]}" "$@"; "$SRC/scripts/genconfig.sh" "$SB/gen" >/dev/null && "$ALLOY_TEST_BIN" validate "$SB/gen" 2>&1; }
check "logs only (docker + system)"        gen
check "docker excluded regex"              gen 'DOCKER_EXCLUDE=jellyfin|plex.*'
check "docker logs off, system only"       gen DOCKER_LOGS=no
check "system logs off, docker only"       gen SYSTEM_LOGS=no
check "multiple log paths + globs"         gen 'SYSTEM_LOG_PATHS=/var/log/syslog,/var/log/nginx/*.log,/var/log/docker.log'
check "syslog udp rfc3164"                 gen SYSLOG_LISTEN=0.0.0.0:514 SYSLOG_PROTO=udp SYSLOG_FORMAT=rfc3164
check "syslog tcp rfc5424"                 gen SYSLOG_LISTEN=0.0.0.0:1514 SYSLOG_PROTO=tcp SYSLOG_FORMAT=rfc5424
check "node metrics"                       gen SYSTEM_METRICS=yes METRICS_URL=http://127.0.0.1:8428/api/v1/write
check "cadvisor metrics"                   gen DOCKER_METRICS=yes METRICS_URL=http://127.0.0.1:8428/api/v1/write
check "everything on"                      gen SYSLOG_LISTEN=0.0.0.0:514 SYSTEM_METRICS=yes DOCKER_METRICS=yes METRICS_URL=http://m:8428/api/v1/write 'DOCKER_EXCLUDE=a|b' LOG_LEVEL=debug SCRAPE_INTERVAL=1m HOST_LABEL=my-host
grep -q 'host = "my-host"' "$SB/gen/00-base.alloy" && ok "HOST_LABEL becomes the host label" || bad "HOST_LABEL not applied"
# custom fragment is picked up and validated
printf 'loki.process "x" {\n  forward_to = [loki.write.default.receiver]\n  stage.static_labels { values = { a = "b" } }\n}\n' > "$SB/boot/custom/ok.alloy"
check "valid custom fragment accepted"     gen
printf 'loki.write "x" { bogus = 1 }\n' > "$SB/boot/custom/bad.alloy"
nocheck "invalid custom fragment rejected" gen
rm -f "$SB/boot/custom/"*.alloy
# negative control: the validator must actually bite
printf 'loki.write "x" { bogus = 1 }\n' > "$SB/bad.alloy"
nocheck "negative control: alloy validate fails on junk" "$ALLOY_TEST_BIN" validate "$SB/bad.alloy"

echo "== 3. install-binary.sh"
export ALLOY_BIN="$SB/bin/alloy"
check  "installs from download (file:// mirror)"  "$SRC/scripts/install-binary.sh"
[ -f "$SB/boot/packages/alloy-$BINVER-linux-amd64.zip" ] && ok "zip cached on flash" || bad "zip not cached"
check  "installed version matches pin"            test "$(installed_version)" = "$BINVER"
mv "$SB/dl" "$SB/dl.off"; rm -f "$ALLOY_BIN"
check  "reinstalls from cache with network gone"  "$SRC/scripts/install-binary.sh"
rm -f "$ALLOY_BIN"; echo junk > "$SB/boot/packages/alloy-$BINVER-linux-amd64.zip"
nocheck "corrupt cache + no network -> fails, no binary" "$SRC/scripts/install-binary.sh"
[ ! -e "$ALLOY_BIN" ] && ok "no half-installed binary left" || bad "binary left behind"
mv "$SB/dl.off" "$SB/dl"
check  "corrupt cache repaired by download"       "$SRC/scripts/install-binary.sh"
rm -f "$ALLOY_BIN" "$SB/boot/packages/"*.zip; sed -i 's/^ALLOY_SHA256=.*/ALLOY_SHA256=deadbeef/' "$SB/version.env"
nocheck "wrong SHA256 refused"                    "$SRC/scripts/install-binary.sh"
sed -i "s/^ALLOY_SHA256=.*/ALLOY_SHA256=$ZSHA/" "$SB/version.env"
export ALLOY_BIN="$ALLOY_TEST_BIN"

echo "== 4. end-to-end: rc.grafana-alloy against a mock Loki"
python3 -I - "$SB" <<'PY' &
import sys, http.server, json
sb = sys.argv[1]
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        self.send_response(200); self.end_headers(); self.wfile.write(b"ready")
    def do_POST(self):
        n = int(self.headers.get("Content-Length", 0)); body = self.rfile.read(n)
        with open(sb + "/loki-bodies.bin", "ab") as f: f.write(body + b"\n--END--\n")
        with open(sb + "/loki-posts.log", "a") as f: f.write(self.path + "\n")
        self.send_response(204); self.end_headers()
http.server.ThreadingHTTPServer(("127.0.0.1", 3199), H).serve_forever()
PY
MOCK=$!; sleep 1
: > "$SB/fake.log"
setcfg "${BASE[@]}" HOST_LABEL=testhost "SYSTEM_LOG_PATHS=$SB/fake.log" SYSLOG_LISTEN=127.0.0.1:5514 DROP_OLDER_HOURS=24
check "start"                                      "$RC" start
check "status --json says running"                 bash -c "'$RC' status --json | grep -q '\"running\":true'"
check "second start is a no-op"                    bash -c "'$RC' start | grep -q 'already running'"
check "UI /-/ready answers"                        curl -fsS http://127.0.0.1:12399/-/ready
check "test cmd reaches mock loki"                 bash -c "'$RC' test | grep -q 'Loki.*200'"
check "validate cmd OK"                            bash -c "'$RC' validate | grep -q 'Config OK'"
check "config cmd prints fragments"                bash -c "'$RC' config | grep -q '00-base.alloy'"
sleep 3
for i in 1 2 3; do echo "plugin-test-line-$i $(date +%s)" >> "$SB/fake.log"; done
python3 -I - <<'PY'
import socket
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.sendto(b"<14>Dec 24 19:00:00 udm-test sshd[1]: plugin-syslog-test", ("127.0.0.1", 5514))
PY
docker ps >/dev/null 2>&1 && docker logs --tail 1 obs-sync >/dev/null 2>&1
sleep 12
python3 -I "$HERE/tests/decode_bodies.py" "$SB/loki-bodies.bin" > "$SB/loki-decoded.txt" 2>&1
BODIES="$SB/loki-decoded.txt"
! grep -q DECODE-ERROR "$BODIES" && ok "push bodies decode (snappy+protobuf)" || bad "push body decode error"
[ -s "$BODIES" ] && ok "mock Loki received pushes ($(wc -l < "$SB/loki-posts.log") POSTs)" || bad "no pushes received"
grep -q '/loki/api/v1/push' "$SB/loki-posts.log" 2>/dev/null && ok "pushes hit /loki/api/v1/push" || bad "wrong push path"
grep -aq 'plugin-test-line' "$BODIES" && ok "system log line shipped" || bad "system log line missing"
grep -aq 'job="system"' "$BODIES" && grep -aq 'log_file="fake"' "$BODIES" && ok "system labels job/log_file present" || bad "system labels missing"
grep -aq 'host="testhost"' "$BODIES" && ok "host external label present" || bad "host label missing"
grep -aq 'plugin-syslog-test' "$BODIES" && ok "syslog listener message shipped" || bad "syslog message missing"
grep -aq 'source_host="udm-test"' "$BODIES" && grep -aq 'app="sshd"' "$BODIES" && grep -aq 'job="syslog"' "$BODIES" && ok "syslog source_host/app/job labels" || bad "syslog labels missing"
if docker ps -q 2>/dev/null | grep -q .; then
  grep -aq 'container="obs-sync"' "$BODIES" && grep -aq 'job="docker"' "$BODIES" && ok "docker logs shipped with container/job labels" || bad "docker logs missing"
else echo "  SKIP  docker (no containers)"; fi
P1=$(cat "$SB/alloy.pid")
check "reload works"                               "$RC" reload
check "still same PID after reload"                test "$(cat "$SB/alloy.pid")" = "$P1"
check "restart"                                    "$RC" restart
check "new PID after restart"                      test "$(cat "$SB/alloy.pid")" != "$P1"
ls "$SB/data" | grep -q . && ok "positions/data written to DATA_DIR" || bad "DATA_DIR empty"
check "stop"                                       "$RC" stop
nocheck "process gone after stop"                  kill -0 "$(cat "$SB/alloy.pid" 2>/dev/null || echo 99999999)"
check "status --json says stopped"                 bash -c "'$RC' status --json | grep -q '\"running\":false'"
# refuses to start with bad settings / bad fragment
setcfg "${BASE[@]}" 'LOKI_URL=not-a-url'
nocheck "start refused on invalid settings"        "$RC" start
setcfg "${BASE[@]}"; printf 'loki.write "x" { bogus = 1 }\n' > "$SB/boot/custom/bad.alloy"
nocheck "start refused on invalid custom fragment" "$RC" start
rm -f "$SB/boot/custom/bad.alloy"
# apply.sh
setcfg "${BASE[@]}" SERVICE=yes
check "apply.sh starts when SERVICE=yes"           "$SRC/scripts/apply.sh"
check "running after apply"                        bash -c "'$RC' status --json | grep -q '\"running\":true'"
setcfg "${BASE[@]}" SERVICE=no
check "apply.sh stops when SERVICE=no"             "$SRC/scripts/apply.sh"
check "stopped after apply"                        bash -c "'$RC' status --json | grep -q '\"running\":false'"
setcfg "${BASE[@]}" SERVICE=yes 'HOST_LABEL=bad label!'
nocheck "apply.sh rejects invalid settings"        "$SRC/scripts/apply.sh"
echo "== 5. recreate the old Stewie-style setup purely from GUI settings"
# glob of log files incl. things the old config excluded; hostname label; namespace; job names; app/image labels
PL="$SB/plog"; mkdir -p "$PL/sub"
echo "plain-syslog-content-OK"   > "$PL/syslog"
echo "nginx-log-content-OK"      > "$PL/nginx.log"
echo "rotated-content-MUST-NOT"  > "$PL/old.log.1"
echo "gz-content-MUST-NOT"       > "$PL/archive.gz"
echo "btmp-content-MUST-NOT"     > "$PL/btmp"
cat > "$SB/boot/custom/legacy-metrics.alloy" <<EOF
prometheus.scrape "legacy" {
  targets         = [{"__address__" = "127.0.0.1:12399"}]
  forward_to      = [prometheus.remote_write.default.receiver]
  scrape_interval = "15s"
  job_name        = "legacy"
}
EOF
rm -f "$SB/loki-bodies.bin" "$SB/loki-posts.log"; : > "$SB/grafana-alloy.log"
setcfg "${BASE[@]}" HOST_LABEL=testhost HOST_LABEL_NAME=hostname EXTRA_LABELS=namespace=unraid \
  "SYSTEM_LOG_PATHS=$PL/*" SYSTEM_JOB=unraid/system 'SYSTEM_EXCLUDE=.+[.](gz|[0-9]+|old|bak)|.*/(btmp|wtmp)' \
  SYSTEM_TAIL_FROM_END=no DOCKER_JOB=docker/containers DOCKER_APP_LABEL=yes DOCKER_IMAGE_LABEL=yes \
  METRICS_URL=http://127.0.0.1:3199/api/v1/write SYSTEM_METRICS=yes SYSTEM_METRICS_JOB=node SCRAPE_INTERVAL=15s
check "preset config starts"                       "$RC" restart
sleep 28
python3 -I "$HERE/tests/decode_bodies.py" "$SB/loki-bodies.bin" > "$SB/preset-decoded.txt" 2>&1
D="$SB/preset-decoded.txt"
grep -aq 'hostname="testhost"' "$D"            && ok "custom host label name (hostname)"        || bad "hostname label missing"
grep -aq 'namespace="unraid"' "$D"             && ok "extra label namespace=unraid"             || bad "namespace label missing"
grep -aq 'job="unraid/system"' "$D"            && ok "custom system job label"                  || bad "system job missing"
grep -aq 'log_file="nginx"' "$D" && grep -aq 'log_file="syslog"' "$D" && ok "log_file derived per file from a glob" || bad "per-file log_file labels missing"
grep -aq 'nginx-log-content-OK' "$D" && grep -aq 'plain-syslog-content-OK' "$D" && ok "glob files shipped from start of file (tail_from_end=no)" || bad "glob content missing"
! grep -aq 'MUST-NOT' "$D"                     && ok "rotated/gz/btmp files excluded by regex"  || bad "excluded file content leaked"
grep -aq 'job="docker/containers"' "$D"        && ok "custom docker job label"                  || bad "docker job missing"
grep -aq 'app="obs-sync"' "$D"                 && ok "docker app label"                         || bad "app label missing"
grep -aq 'image="' "$D"                        && ok "docker image label"                       || bad "image label missing"
grep -q '/api/v1/write' "$SB/loki-posts.log"   && ok "metrics remote_write posted"              || bad "no metrics push"
grep -aq 'job="legacy"\|legacy' "$D"           && ok "custom fragment forwards to prometheus.remote_write.default" || bad "legacy fragment metrics missing"
! grep -qi 'is a directory' "$SB/grafana-alloy.log"    && ok "directories matched by the glob do not error" || bad "directory read error in alloy.log"
"$RC" stop >/dev/null 2>&1
rm -f "$SB/boot/custom/legacy-metrics.alloy"
# built-in component names must not collide with names used in user fragments
printf 'discovery.docker "containers" {\n  host = "unix:///var/run/docker.sock"\n}\nloki.process "docker_logs" {\n  forward_to = [loki.write.default.receiver]\n}\n' > "$SB/boot/custom/oldnames.alloy"
check "old fragment names do not collide with built-ins" gen
rm -f "$SB/boot/custom/oldnames.alloy"
nocheck "HOST_LABEL_NAME starting with digit rejected" v HOST_LABEL_NAME=1host
nocheck "EXTRA_LABELS with quote rejected"             v 'EXTRA_LABELS=a=b"c'
nocheck "SYSTEM_EXCLUDE with backslash rejected"       v 'SYSTEM_EXCLUDE=a\.b'
nocheck "SYSTEM_EXCLUDE with brace rejected"           v 'SYSTEM_EXCLUDE=a{2}'

kill $MOCK 2>/dev/null
"$RC" stop >/dev/null 2>&1

echo
echo "RESULT: $PASS passed, $FAIL failed   (sandbox: $SB)"
[ "$FAIL" -eq 0 ]
