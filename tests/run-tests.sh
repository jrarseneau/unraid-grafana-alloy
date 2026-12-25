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
# A throwaway container that logs continuously, so the docker-log path is tested without depending on the host.
DOCKER_TEST=""
cleanup_docker() { docker rm -f alloy-plugin-test >/dev/null 2>&1; }
if docker info >/dev/null 2>&1; then
  cleanup_docker
  if docker run -d --name alloy-plugin-test busybox sh -c 'while true; do echo docker-test-line-$RANDOM; sleep 1; done' >/dev/null 2>&1; then DOCKER_TEST=1; trap cleanup_docker EXIT; fi
fi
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
nocheck "quote in log paths rejected"             v 'SYSTEM_LOG_PATHS=/var/log/a"b'
check  "spaces in log paths allowed (Plex-style)"  v 'SYSTEM_LOG_PATHS=/mnt/user/appdata/plex/Library/Application Support/Plex Media Server/Logs/*.log'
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
        with open(sb + "/loki-posts.log", "a") as f: f.write("%s auth=%s org=%s\n" % (self.path, self.headers.get("Authorization", "-"), self.headers.get("X-Scope-OrgID", "-")))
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
sleep 12
python3 -I "$HERE/tests/decode_bodies.py" "$SB/loki-bodies.bin" > "$SB/loki-decoded.txt" 2>&1
BODIES="$SB/loki-decoded.txt"
! grep -q DECODE-ERROR "$BODIES" && ok "push bodies decode (snappy+protobuf)" || bad "push body decode error"
[ -s "$BODIES" ] && ok "mock Loki received pushes ($(wc -l < "$SB/loki-posts.log") POSTs)" || bad "no pushes received"
grep -q '/loki/api/v1/push' "$SB/loki-posts.log" 2>/dev/null && ok "pushes hit /loki/api/v1/push" || bad "wrong push path"
grep -aq 'plugin-test-line' "$BODIES" && ok "system log line shipped" || bad "system log line missing"
grep -aq 'job="file"' "$BODIES" && grep -aq 'service_name="system"' "$BODIES" && grep -aq 'site="home"' "$BODIES" && ok "system stream labels: job=file, service_name=system, site" || bad "system labels missing"
grep -aq -- '^log_file$' "$BODIES" && grep -aq -- '^fake$' "$BODIES" && ! grep -aq 'log_file="fake"' "$BODIES" && ok "log_file is structured metadata, not a label" || bad "log_file not structured metadata"
! grep -aq 'filename="' "$BODIES" && grep -aq -- '^filename$' "$BODIES" && ok "filename is structured metadata, not a stream label (no stream per rotated/dated file)" || bad "filename still a label"
grep -aq 'host="testhost"' "$BODIES" && ok "host external label present" || bad "host label missing"
grep -aq 'plugin-syslog-test' "$BODIES" && ok "syslog listener message shipped" || bad "syslog message missing"
grep -aq 'host="udm-test"' "$BODIES" && grep -aq 'app="sshd"' "$BODIES" && grep -aq 'job="syslog"' "$BODIES" && grep -aq 'service_name="syslog"' "$BODIES" && ! grep -aq 'source_host=' "$BODIES" && ok "syslog: host=<sender>, app, job=syslog, service_name=syslog (sender beats the local host label)" || bad "syslog labels missing"
if [ -n "$DOCKER_TEST" ]; then
  grep -aq 'container="alloy-plugin-test"' "$BODIES" && grep -aq 'job="docker"' "$BODIES" && grep -aq 'service_name="alloy-plugin-test"' "$BODIES" && grep -aq 'docker-test-line' "$BODIES" && ok "docker logs shipped with container/service_name/job labels" || bad "docker logs missing"
! grep -aq 'image="busybox"' "$BODIES" && grep -aq -- '^busybox$' "$BODIES" && ok "image is structured metadata, not a stream label (no stream churn on updates)" || bad "image still a label or missing"
else echo "  SKIP  docker logs (no usable docker)"; fi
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
  METRICS_URL=http://127.0.0.1:3199/api/v1/write SYSTEM_METRICS=yes SYSTEM_METRICS_JOB=custom_node SCRAPE_INTERVAL=15s
check "preset config starts"                       "$RC" restart
grep -q "\"__path__\" = \"$PL/\*\"" "$SB/run/conf/20-system-logs.alloy" && ok "a glob in SYSTEM_LOG_PATHS stays a glob in the generated config (not expanded by the shell)" || bad "glob was expanded at generation time"
touch "$PL/created-after-start.log"; echo "late-file-content-OK" >> "$PL/created-after-start.log"
sleep 28
python3 -I "$HERE/tests/decode_bodies.py" "$SB/loki-bodies.bin" > "$SB/preset-decoded.txt" 2>&1
D="$SB/preset-decoded.txt"
grep -aq 'hostname="testhost"' "$D"            && ok "custom host label name (hostname)"        || bad "hostname label missing"
grep -aq 'namespace="unraid"' "$D"             && ok "extra label namespace=unraid"             || bad "namespace label missing"
grep -aq 'job="unraid/system"' "$D"            && ok "custom system job label"                  || bad "system job missing"
grep -aq -- '^nginx$' "$D" && grep -aq -- '^syslog$' "$D" && ! grep -aq 'log_file="' "$D" && ok "log_file (structured metadata) derived per file from a glob" || bad "per-file log_file metadata missing"
grep -aq 'late-file-content-OK' "$D" && ok "a file created after start is picked up by the glob" || bad "glob did not pick up a new file"
grep -aq 'nginx-log-content-OK' "$D" && grep -aq 'plain-syslog-content-OK' "$D" && ok "glob files shipped from start of file (tail_from_end=no)" || bad "glob content missing"
! grep -aq 'MUST-NOT' "$D"                     && ok "rotated/gz/btmp files excluded by regex"  || bad "excluded file content leaked"
[ -z "$DOCKER_TEST" ] || { grep -aq 'job="docker/containers"' "$D" && ok "custom docker job label" || bad "docker job missing"; }
if [ -n "$DOCKER_TEST" ]; then
grep -aq 'app="alloy-plugin-test"' "$D"        && ok "docker app label"                         || bad "app label missing"
grep -aq 'image="' "$D"                        && ok "docker image label"                       || bad "image label missing"
fi
grep -q '/api/v1/write' "$SB/loki-posts.log"   && ok "metrics remote_write posted"              || bad "no metrics push"
grep -aq 'alloy' "$SB/loki-bodies.bin" && ok "self-metrics job=alloy is pushed (missing series = dead agent)" || bad "no alloy self-metrics"
grep -aq 'custom_node' "$D" && ! grep -aq 'integrations/unix' "$D" && ok "metrics job label is the configured one (not integrations/unix)" || bad "metrics job label wrong: $(grep -a -o 'integrations/[a-z]*' "$D" | sort -u | tr '\n' ' ')"
grep -q 'grafana-alloy\[\.\]log' "$SB/run/conf/20-system-logs.alloy" && ok "the plugin's own log is always excluded from shipping" || bad "own log not excluded"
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

echo "== 6. secrets, auth/tenant/TLS, fragment manager, log sources"
SECD="$SB/boot/secrets"; SECR="$SB/run/secrets"
printf 'p@ss' | "$RC" secret-set loki-password >/dev/null && ok "secret-set stores a secret" || bad "secret-set failed"
[ -s "$SECD/loki-password" ] && ok "secret persisted in the flash store (boot/secrets)" || bad "secret not in flash store"
[ "$(stat -c %a "$SECR/loki-password")" = 600 ] && [ "$(stat -c %a "$SECR")" = 700 ] && ok "RAM copy for Alloy: file mode 600, dir 700" || bad "RAM secret permissions wrong"
[ "$(cat "$SECD/loki-password")" = 'p@ss' ] && ok "secret stored exactly (no trailing newline)" || bad "secret content wrong"
setcfg "${BASE[@]}"; "$RC" secret-status | grep -q '"loki-password":true' && "$RC" secret-status | grep -q '"loki-token":false' && ok "secret-status reports set/unset" || bad "secret-status wrong"
nocheck "unknown secret name rejected"            bash -c "printf x | '$RC' secret-set evil-name"
nocheck "path-traversal secret name rejected"     bash -c "printf x | '$RC' secret-set ../../etc/passwd"
nocheck "multi-line secret rejected"              bash -c "printf 'a\nb' | '$RC' secret-set loki-token"
nocheck "oversize secret rejected"                bash -c "head -c 5000 /dev/zero | tr '\0' a | '$RC' secret-set loki-token"
[ ! -e "$SECD/loki-token" ] && ok "rejected secrets leave no file" || bad "rejected secret left a file"
nocheck "bearer auth without token refused"       gen LOKI_AUTH=bearer
nocheck "basic auth without user refused"         gen LOKI_AUTH=basic
check  "basic auth config validates"              gen LOKI_AUTH=basic LOKI_USER=bob LOKI_TENANT=lab
grep -q "password_file = \"$SECR/loki-password\"" "$SB/gen/00-base.alloy" && ! grep -q 'p@ss' "$SB/gen/00-base.alloy" && ! grep -q "$SB/boot/secrets" "$SB/gen/00-base.alloy" && ok "generated config points at the RAM copy, never the value or the flash path" || bad "secret path/value wrong in generated config"
printf 'tok123' | "$RC" secret-set loki-token >/dev/null
check  "bearer auth config validates"             gen LOKI_AUTH=bearer
check  "tenant + TLS skip + CA file validate"     gen LOKI_TENANT=t1 LOKI_TLS_SKIP_VERIFY=yes LOKI_CA_FILE=/etc/ssl/certs/ca-certificates.crt
printf 'mpass' | "$RC" secret-set metrics-password >/dev/null; printf 'mtok' | "$RC" secret-set metrics-token >/dev/null
check  "metrics basic auth + tenant validate"     gen METRICS_URL=http://m:8428/api/v1/write METRICS_AUTH=basic METRICS_USER=u METRICS_TENANT=mt SYSTEM_METRICS=yes
nocheck "metrics bearer w/o token refused (after clear)" bash -c "'$RC' secret-clear metrics-token >/dev/null; . '$SRC/scripts/common.sh'; ALLOY_SKIP_ARRAY=1; cp '$SRC/default.cfg' '$CFGF'; printf 'LOKI_URL=\"http://x:3100/loki/api/v1/push\"\nMETRICS_URL=\"http://m/api/v1/write\"\nMETRICS_AUTH=\"bearer\"\n' >> '$CFGF'; '$SRC/scripts/genconfig.sh' '$SB/gen2'"
printf 'mtok' | "$RC" secret-set metrics-token >/dev/null
"$RC" secret-clear metrics-token >/dev/null; [ ! -e "$SECD/metrics-token" ] && [ ! -e "$SECR/metrics-token" ] && ok "secret-clear removes flash and RAM copies" || bad "secret-clear left a copy"
printf 'mtok' | "$RC" secret-set metrics-token >/dev/null

# ---- fragment manager (backend) ----
setcfg "${BASE[@]}"
FOK='loki.process "frag_ok" {
  forward_to = [loki.write.default.receiver]
  stage.static_labels { values = { a = "b" } }
}'
printf '%s\n' "$FOK" | "$RC" frag-save ok.alloy >/dev/null && [ -f "$SB/boot/custom/ok.alloy" ] && ok "valid fragment saved" || bad "valid fragment not saved"
printf 'loki.write "x" { bogus = 1 }\n' | "$RC" frag-save bad.alloy >/dev/null 2>&1; [ ! -f "$SB/boot/custom/bad.alloy" ] && ok "invalid fragment NOT written" || bad "invalid fragment was written"
printf 'loki.write "x" { bogus = 1 }\n' | "$RC" frag-save bad.alloy 2>&1 | grep -q 'unrecognized attribute' && ok "validation error is shown to the user" || bad "validation error not surfaced"
nocheck "traversal in fragment name rejected"     bash -c "printf '%s' '$FOK' | '$RC' frag-save ../evil.alloy"
nocheck "non-.alloy fragment name rejected"       bash -c "printf '%s' '$FOK' | '$RC' frag-save evil.sh"
nocheck "empty fragment rejected"                 bash -c "printf '' | '$RC' frag-save empty.alloy"
nocheck "oversize fragment rejected"              bash -c "head -c 300000 /dev/zero | tr '\0' ' ' | '$RC' frag-save big.alloy"
"$RC" frag-list | grep -q $'^ok.alloy\tenabled\t' && ok "frag-list shows enabled fragment" || bad "frag-list missing fragment"
"$RC" frag-get ok.alloy | grep -q 'frag_ok' && ok "frag-get returns content" || bad "frag-get failed"
check "disable fragment"                           "$RC" frag-toggle ok.alloy
[ -f "$SB/boot/custom/ok.alloy.disabled" ] && [ ! -f "$SB/boot/custom/ok.alloy" ] && ok "disabled fragment renamed, not loaded" || bad "disable state wrong"
gen >/dev/null 2>&1; ! ls "$SB/gen" | grep -q custom-ok && ok "disabled fragment not in generated config" || bad "disabled fragment still loaded"
check "re-enable fragment"                         "$RC" frag-toggle ok.alloy
# dependency protection
printf '%s\n' 'loki.process "dep_a" {
  forward_to = [loki.write.default.receiver]
}' | "$RC" frag-save dep-a.alloy >/dev/null
printf '%s\n' 'loki.source.file "dep_b" {
  targets    = []
  forward_to = [loki.process.dep_a.receiver]
}' | "$RC" frag-save dep-b.alloy >/dev/null
nocheck "deleting a fragment others depend on is refused" "$RC" frag-delete dep-a.alloy
[ -f "$SB/boot/custom/dep-a.alloy" ] && ok "dependency still present after refused delete" || bad "dependency deleted anyway"
nocheck "disabling a fragment others depend on is refused" "$RC" frag-toggle dep-a.alloy
check "deleting dependents first then dependency works" bash -c "'$RC' frag-delete dep-b.alloy && '$RC' frag-delete dep-a.alloy"
check "delete ok.alloy"                            "$RC" frag-delete ok.alloy
[ -z "$("$RC" frag-list)" ] && ok "no fragments left" || bad "fragments left over"

# ---- log sources (backend) ----
SRCD="$SB/srcdir"; mkdir -p "$SRCD"
echo "nzb-line-OK" > "$SRCD/nzbget-1.log"; echo "rotated-MUST-NOT-SHIP" > "$SRCD/nzbget-1.log.1"; echo "ghost-MUST-NOT-SHIP" > "$SRCD/ghost.log"
mkdir -p "$SRCD/Application Support/Plex Media Server"; echo "spaced-path-line-OK" > "$SRCD/Application Support/Plex Media Server/plex.log"
ROWS="nzbget;$SRCD/nzbget-*;apps/nzbget;app=nzbget,container=nzbget;.+[.][0-9]+;yes;0;yes
ghost;$SRCD/ghost.log;apps/ghost;;;yes;0;no
plex;$SRCD/Application Support/Plex Media Server/*.log;apps/plex;app=plex;;yes;0;yes"
printf '%s\n' "$ROWS" | "$RC" sources-save >/dev/null && ok "valid sources saved" || bad "valid sources not saved"
"$RC" sources-get | grep -q '^nzbget;' && ok "sources-get returns rows" || bad "sources-get failed"
BEFORE=$(md5sum < "$SB/boot/sources.conf")
for badrow in 'Bad Name;/x;j;;;yes;0;yes' 'a;relative/path;j;;;yes;0;yes' 'a;/x;j;job=evil;;yes;0;yes' 'a;/x;j;__path__=x;;yes;0;yes' 'a;/x;j;;a"b;yes;0;yes' 'a;/x;j;;;maybe;0;yes' 'a;/x;j;;;yes;abc;yes' 'a;/x;j;;;yes;0'; do
  printf '%s\n' "$badrow" | "$RC" sources-save >/dev/null 2>&1 && bad "bad source row accepted: $badrow" || ok "bad source row rejected: ${badrow:0:28}"
done
printf '%s\n%s\n' 'dup;/x/a.log;j;;;yes;0;yes' 'dup;/x/b.log;j;;;yes;0;yes' | "$RC" sources-save >/dev/null 2>&1 && bad "duplicate source name accepted" || ok "duplicate source name rejected"
[ "$BEFORE" = "$(md5sum < "$SB/boot/sources.conf")" ] && ok "rejected saves left sources.conf untouched" || bad "sources.conf changed by a rejected save"

# ---- end-to-end: auth headers + sources + metrics auth ----
rm -f "$SB/loki-bodies.bin" "$SB/loki-posts.log"; : > "$SB/grafana-alloy.log"
setcfg "${BASE[@]}" HOST_LABEL=authhost LOKI_AUTH=basic LOKI_USER=bob LOKI_TENANT=lab DOCKER_LOGS=no SYSTEM_LOGS=no \
  METRICS_URL=http://127.0.0.1:3199/api/v1/write METRICS_AUTH=bearer METRICS_TENANT=mt SYSTEM_METRICS=yes SCRAPE_INTERVAL=15s
printf 'tok123' | "$RC" secret-set metrics-token >/dev/null
check "start with auth + sources"                  "$RC" restart
sleep 26
B64=$(printf 'bob:p@ss' | base64)
grep -q "/loki/api/v1/push auth=Basic $B64 org=lab" "$SB/loki-posts.log" && ok "Loki push carries Basic auth and X-Scope-OrgID" || bad "Loki auth/tenant headers wrong: $(sort -u "$SB/loki-posts.log" | head -3 | tr '\n' '|')"
grep -q "/api/v1/write auth=Bearer tok123 org=mt" "$SB/loki-posts.log" && ok "metrics push carries Bearer token and tenant header" || bad "metrics auth headers wrong: $(sort -u "$SB/loki-posts.log" | head -3 | tr '\n' '|')"
python3 -I "$HERE/tests/decode_bodies.py" "$SB/loki-bodies.bin" > "$SB/auth-decoded.txt" 2>&1
A="$SB/auth-decoded.txt"
grep -aq 'app="nzbget"' "$A" && grep -aq 'container="nzbget"' "$A" && grep -aq 'job="apps/nzbget"' "$A" && ok "source row labels applied (app, container, job)" || bad "source labels missing"
grep -aq 'nzb-line-OK' "$A" && ok "source file shipped" || bad "source file content missing"
grep -aq 'spaced-path-line-OK' "$A" && grep -aq 'app="plex"' "$A" && ok "a path containing spaces works (Plex-style)" || bad "path with spaces not shipped"
grep -aq -- '^nzbget-1$' "$A" && ! grep -aq 'log_file="' "$A" && ok "source log_file (structured metadata) derived from the real file name" || bad "source log_file missing"
! grep -aq 'MUST-NOT-SHIP' "$A" && ok "source exclude regex and disabled rows respected" || bad "excluded/disabled source content shipped"
grep -aq 'authhost' "$A" && ok "host label set" || bad "host label missing"
"$RC" stop >/dev/null 2>&1
rm -f "$SB/boot/sources.conf"

echo "== 7. Alloy auto-update (fake GitHub releases)"
GH="$SB/gh"; mkdir -p "$GH/api" "$GH/dl"
python3 -I -m http.server 3198 --bind 127.0.0.1 --directory "$GH" >/dev/null 2>&1 &
GHPID=$!; sleep 1
export ALLOY_UPDATE_API=http://127.0.0.1:3198/api/latest.json ALLOY_UPDATE_DL=http://127.0.0.1:3198/dl ALLOY_UPDATE_HEALTH_TIMEOUT=8 ALLOY_NOTIFY="$SB/notify.sh"
printf '#!/bin/bash\necho "$@" >> "%s/notify.log"\n' "$SB" > "$SB/notify.sh"; chmod +x "$SB/notify.sh"
REALBIN="$ALLOY_TEST_BIN"
mkrel() { python3 -I "$HERE/tests/mkrelease.py" "$GH" "$@" "$REALBIN" >/dev/null; }   # tag kind days  (+flags after)
mkrel_() { local tag=$1 kind=$2 days=$3; shift 3; python3 -I "$HERE/tests/mkrelease.py" "$GH" "$tag" "$kind" "$days" "$REALBIN" "$@" >/dev/null; }
export ALLOY_BIN="$SB/ubin/alloy"; mkdir -p "$SB/ubin"
rm -f "$SB/boot/version.override.env" "$SB/boot/packages/"*.zip
UPD="$SRC/scripts/update-alloy.sh"
upd_says() { local out; out=$("$UPD" --apply 2>&1); printf '%s' "$out" | grep -q "$1"; }   # runs the updater AND checks what it said
setcfg "${BASE[@]}" DOCKER_LOGS=no SYSTEM_LOGS=no
"$SRC/scripts/install-binary.sh" >/dev/null 2>&1
ver_now() { "$ALLOY_BIN" --version 2>/dev/null | head -1 | sed -n 's/.*version v\([0-9][0-9.]*\).*/\1/p'; }
ready() { curl -fsS -m 2 http://127.0.0.1:12399/-/ready >/dev/null 2>&1; }
check "baseline: pinned binary installed"             test "$(ver_now)" = "$BINVER"
check "baseline: alloy started"                       "$RC" start
check "baseline: alloy ready"                         ready
P0=$(cat "$SB/alloy.pid")

mkrel_ v1.99.0 ok 10
setcfg "${BASE[@]}" DOCKER_LOGS=no SYSTEM_LOGS=no AUTO_UPDATE=no
out=$("$UPD" --apply 2>&1); [ -z "$out" ] && [ "$(ver_now)" = "$BINVER" ] && ok "--apply does nothing while auto-update is off" || bad "updated/acted although AUTO_UPDATE=no: $out"
"$UPD" --check 2>&1 | grep -q 'Update available: v1.99.0' && ok "--check reports the newer release" || bad "--check did not report the release"
[ "$(ver_now)" = "$BINVER" ] && ok "--check changes nothing" || bad "--check modified the binary"
setcfg "${BASE[@]}" DOCKER_LOGS=no SYSTEM_LOGS=no AUTO_UPDATE=yes AUTO_UPDATE_DELAY_DAYS=30
"$UPD" --apply 2>&1 | grep -q 'waiting' && [ "$(ver_now)" = "$BINVER" ] && ok "release younger than the waiting period is held back" || bad "waiting period not honoured"

setcfg "${BASE[@]}" DOCKER_LOGS=no SYSTEM_LOGS=no AUTO_UPDATE=yes AUTO_UPDATE_DELAY_DAYS=7
check "auto-update applies a verified, validated, healthy release" "$UPD" --apply
[ "$(ver_now)" = "1.99.0" ] && ok "binary is now v1.99.0" || bad "binary version after update: $(ver_now)"
! ls -l /proc/$(cat "$SB/alloy.pid")/fd 2>/dev/null | grep -q 'alloy.lock' && ok "update lock is not leaked into the Alloy process" || bad "Alloy inherited the update lock"
ready && ok "alloy is ready on the new binary" || bad "alloy not ready after update"
[ "$(cat "$SB/alloy.pid")" != "$P0" ] && ok "alloy was restarted onto the new binary" || bad "alloy was not restarted"
grep -q '^ALLOY_VERSION=1.99.0' "$SB/boot/version.override.env" && ok "override written on flash so a reboot keeps the new version" || bad "override missing"
[ "$(ls "$SB/boot/packages" | grep -c .)" = 1 ] && [ -f "$SB/boot/packages/alloy-1.99.0-linux-amd64.zip" ] && ok "only the current package is cached on flash" || bad "package cache wrong: $(ls "$SB/boot/packages" | tr '\n' ' ')"
( . "$SRC/scripts/common.sh"; [ "$(pinned_version)" = "1.99.0" ] ) && ok "pinned_version follows the override" || bad "pinned_version ignores the override"
grep -q 'Alloy updated' "$SB/notify.log" && ok "success notification sent" || bad "no success notification"
sed -i 's/^ALLOY_VERSION=.*/ALLOY_VERSION=1.100.0/' "$SB/version.env"
( . "$SRC/scripts/common.sh"; [ "$(pinned_version)" = "1.100.0" ] ) && ok "a newer plugin pin beats an older override" || bad "old override held back a newer plugin pin"
sed -i "s/^ALLOY_VERSION=.*/ALLOY_VERSION=$BINVER/" "$SB/version.env"
( . "$SRC/scripts/common.sh"; [ "$(pinned_version)" = "1.99.0" ] ) && ok "override wins again once the plugin pin is older" || bad "override ignored"

mkrel_ v1.99.1 ok 10 --bad-sha
upd_says 'SHA256 mismatch' && [ "$(ver_now)" = "1.99.0" ] && ok "wrong SHA256 refused, binary unchanged" || bad "bad checksum not refused (ver=$(ver_now))"
mkrel_ v1.99.2 badvalidate 10
upd_says 'rejects the current configuration' && [ "$(ver_now)" = "1.99.0" ] && ok "release that rejects the current config is not installed" || bad "validation gate failed (ver=$(ver_now))"
mkrel_ v1.99.3 wrongver 10
upd_says 'reports v9.9.9' && [ "$(ver_now)" = "1.99.0" ] && ok "binary reporting the wrong version refused" || bad "version check failed (ver=$(ver_now))"
P1=$(cat "$SB/alloy.pid")
mkrel_ v1.99.4 neverready 10
out=$("$UPD" --apply 2>&1); rc_upd=$?
[ "$rc_upd" != 0 ] && printf '%s' "$out" | grep -q 'rolled back' && [ "$(ver_now)" = "1.99.0" ] && ok "unhealthy release rolled back to the previous binary" || bad "rollback failed (rc=$rc_upd ver=$(ver_now) out=${out:0:120})"
ready && ok "alloy is running and ready again after the rollback" || bad "alloy not ready after rollback"
grep -q '^ALLOY_VERSION=1.99.0' "$SB/boot/version.override.env" && ok "previous override restored after rollback" || bad "override lost in rollback"
[ ! -f "$SB/boot/packages/alloy-1.99.4-linux-amd64.zip" ] && [ -f "$SB/boot/packages/alloy-1.99.0-linux-amd64.zip" ] && ok "rollback keeps the good package, drops the bad one" || bad "package cache wrong after rollback"
grep -q 'rolled back' "$SB/notify.log" && ok "rollback notification sent" || bad "no rollback notification"
python3 -I "$HERE/tests/mkrelease.py" "$GH" v2.0.0 ok 10 "$REALBIN" >/dev/null
upd_says 'major version' && [ "$(ver_now)" = "1.99.0" ] && ok "new major version is never installed automatically" || bad "major gate failed (ver=$(ver_now))"
mkrel_ v1.99.0 ok 10
upd_says 'up to date' && ok "same version reports up to date" || bad "up-to-date not reported"
mkrel_ v1.99.9 ok 10 --prerelease
upd_says 'pre-release' && [ "$(ver_now)" = "1.99.0" ] && ok "pre-releases ignored" || bad "pre-release gate failed (ver=$(ver_now))"

# cron management
CRONF="$SB/boot/autoupdate.cron"
setcfg "${BASE[@]}" DOCKER_LOGS=no SYSTEM_LOGS=no AUTO_UPDATE=yes
"$SRC/scripts/apply.sh" >/dev/null 2>&1
grep -q 'update-alloy.sh --apply' "$CRONF" 2>/dev/null && grep -Eq '^[0-9]+ [345] \* \* \*' "$CRONF" && ok "Apply schedules the daily check (cron file written)" || bad "cron file missing/wrong"
setcfg "${BASE[@]}" DOCKER_LOGS=no SYSTEM_LOGS=no AUTO_UPDATE=no
"$SRC/scripts/apply.sh" >/dev/null 2>&1
[ ! -e "$CRONF" ] && ok "turning auto-update off removes the schedule" || bad "cron file left behind"

# GUI path: update-now runs in the background and reports through update-status
mkrel_ v1.99.5 ok 0
"$RC" start >/dev/null 2>&1
setcfg "${BASE[@]}" DOCKER_LOGS=no SYSTEM_LOGS=no AUTO_UPDATE=no
"$RC" update-now | grep -q 'Update started' && ok "update-now starts in the background" || bad "update-now did not start"
for i in $(seq 1 60); do "$RC" update-status | grep -q '"updating":false' && break; sleep 1; done
"$RC" update-status | grep -q 'Updated Alloy v1.99.0 -> v1.99.5' && [ "$(ver_now)" = "1.99.5" ] && ok "update-now ignores the auto-update setting and the waiting period; status reports the result" || bad "update-now result wrong: $("$RC" update-status)"
"$RC" update-status | grep -Eq '^\{"updating":(true|false),"last_check":[0-9]+,"result":"[^"\\]*"\}$' && ok "update-status is valid JSON" || bad "update-status malformed"
"$RC" stop >/dev/null 2>&1
kill $GHPID 2>/dev/null
export ALLOY_BIN="$ALLOY_TEST_BIN"; unset ALLOY_UPDATE_API ALLOY_UPDATE_DL ALLOY_UPDATE_HEALTH_TIMEOUT ALLOY_NOTIFY

echo "== 8. Loki outage: retry forever vs default (shortened backoff)"
RT="$SB/retry"; mkdir -p "$RT/logs"
python3 -I - "$SB" <<'PY' &
import sys, http.server, os
sb = sys.argv[1]
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        self.send_response(200); self.end_headers(); self.wfile.write(b"ready")
    def do_POST(self):
        n = int(self.headers.get("Content-Length", 0)); body = self.rfile.read(n)
        if os.path.exists(sb + "/retry/down"):
            self.send_response(503); self.end_headers(); return
        with open(sb + "/retry/bodies.bin", "ab") as f: f.write(body + b"\n--END--\n")
        self.send_response(204); self.end_headers()
http.server.ThreadingHTTPServer(("127.0.0.1", 3197), H).serve_forever()
PY
RMOCK=$!; sleep 1
run_outage() { # <label> <sed script applied to generated 00-base.alloy>
  local lab=$1 sedscr=$2
  rm -rf "$RT"/data-"$lab" "$RT"/conf-"$lab" "$RT"/bodies.bin "$RT"/logs/*; touch "$RT/down"
  setcfg "${BASE[@]}" LOKI_URL=http://127.0.0.1:3197/loki/api/v1/push DOCKER_LOGS=no SYSTEM_LOGS=yes "SYSTEM_LOG_PATHS=$RT/logs/*.log" SYSTEM_TAIL_FROM_END=no HTTP_LISTEN=127.0.0.1:12397
  "$SRC/scripts/genconfig.sh" "$RT/conf-$lab" >/dev/null
  sed -i "$sedscr" "$RT/conf-$lab/00-base.alloy"
  echo "outage-line-$lab" > "$RT/logs/a.log"
  "$ALLOY_TEST_BIN" run "$RT/conf-$lab" --storage.path="$RT/data-$lab" --server.http.listen-addr=127.0.0.1:12397 --disable-reporting >"$RT/alloy-$lab.log" 2>&1 &
  local ap=$!
  sleep 12          # outage lasts far longer than the (shortened) retry budget
  rm -f "$RT/down"  # Loki comes back
  sleep 14
  kill $ap 2>/dev/null; wait $ap 2>/dev/null
  python3 -I "$HERE/tests/decode_bodies.py" "$RT/bodies.bin" 2>/dev/null | grep -aq "outage-line-$lab"
}
# shorten backoff so the test takes seconds, not 9 minutes
SHORT='s/max_backoff_retries = 0/max_backoff_period = "1s"\n    min_backoff_period = "200ms"\n    max_backoff_retries = 0/'
CTRL='s/max_backoff_retries = 0/max_backoff_period = "1s"\n    min_backoff_period = "200ms"\n    max_backoff_retries = 5/'
run_outage control "$CTRL"  && bad "control (finite retries) unexpectedly delivered after the outage" || ok "control: with finite retries the batch is dropped during a long outage (the default behaviour we are fixing)"
run_outage fixed "$SHORT"   && ok "retry forever: the line sent during the outage is delivered once Loki is back" || bad "retry forever did not deliver after the outage"
kill $RMOCK 2>/dev/null

kill $MOCK 2>/dev/null
"$RC" stop >/dev/null 2>&1

echo
echo "RESULT: $PASS passed, $FAIL failed   (sandbox: $SB)"
[ "$FAIL" -eq 0 ]
