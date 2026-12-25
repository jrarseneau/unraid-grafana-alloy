#!/usr/bin/env python3
"""Create a fake Alloy GitHub release for the update tests.

usage: mkrelease.py <root> <tag> <kind> <days_ago> <real_binary> [--bad-sha] [--prerelease]

  kind: ok         behaves exactly like the real binary but reports <tag> as its version
        badvalidate `validate` fails (a release that rejects the current config)
        neverready  `run` stays alive but never serves /-/ready (an unhealthy release)
        wrongver    reports a different version than its tag

Writes  <root>/api/latest.json  and  <root>/dl/<tag>/{alloy-linux-amd64.zip,SHA256SUMS}.
"""
import hashlib, io, json, os, stat, sys, time, zipfile

root, tag, kind, days_ago, real = sys.argv[1:6]
bad_sha = "--bad-sha" in sys.argv
prerelease = "--prerelease" in sys.argv
ver = tag.lstrip("v")
shown = "9.9.9" if kind == "wrongver" else ver

body = f'''#!/bin/bash
REAL="{real}"
case "$1" in
  --version) echo "alloy, version v{shown} (branch: HEAD, revision: fake)"; exit 0 ;;
'''
if kind == "badvalidate":
    body += '  validate) echo "Error: fake release rejects this config"; exit 1 ;;\n'
if kind == "neverready":
    body += '  run) exec sleep 300 ;;\n'
body += '''esac
exec "$REAL" "$@"
'''

buf = io.BytesIO()
with zipfile.ZipFile(buf, "w", zipfile.ZIP_DEFLATED) as z:
    info = zipfile.ZipInfo("alloy-linux-amd64")
    info.external_attr = (stat.S_IFREG | 0o755) << 16
    z.writestr(info, body)
data = buf.getvalue()

d = os.path.join(root, "dl", tag)
os.makedirs(d, exist_ok=True)
open(os.path.join(d, "alloy-linux-amd64.zip"), "wb").write(data)
sha = "0" * 64 if bad_sha else hashlib.sha256(data).hexdigest()
open(os.path.join(d, "SHA256SUMS"), "w").write(f"{sha}  alloy-linux-amd64.zip\n")

os.makedirs(os.path.join(root, "api"), exist_ok=True)
pub = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() - float(days_ago) * 86400))
json.dump({"tag_name": tag, "prerelease": prerelease, "draft": False, "published_at": pub},
          open(os.path.join(root, "api", "latest.json"), "w"), indent=2)
print(f"fake release {tag} kind={kind} published {days_ago}d ago")
