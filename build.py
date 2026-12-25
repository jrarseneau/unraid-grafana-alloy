#!/usr/bin/env python3
"""Build grafana-alloy.plg from src/.

Usage: build.py [--version YYYY.MM.DD] [--out PATH]
"""
import base64, hashlib, os, sys, datetime

ROOT = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(ROOT, "src")

PLUGIN = "grafana-alloy"
REPO = "jrarseneau/unraid-grafana-alloy"
PLUGIN_URL = f"https://raw.githubusercontent.com/{REPO}/main/{PLUGIN}.plg"
SUPPORT_URL = f"https://github.com/{REPO}/issues"
EM = f"/usr/local/emhttp/plugins/{PLUGIN}"
BOOT = f"/boot/config/plugins/{PLUGIN}"
RC = f"/etc/rc.d/rc.{PLUGIN}"

ALLOY_VERSION = "1.23.0"
ALLOY_SHA256 = "4f29754be839b01d336fc5cc1432a78f8e8c1dc6b827cc92d9f5adfcea5a7863"
ALLOY_URL_BASE = f"https://github.com/grafana/alloy/releases/download/v{ALLOY_VERSION}"


def arg(name, default):
    return sys.argv[sys.argv.index(name) + 1] if name in sys.argv else default


version = arg("--version", datetime.date.today().strftime("%Y.%m.%d"))
out_path = arg("--out", os.path.join(ROOT, f"{PLUGIN}.plg"))


def read_changes():
    p = os.path.join(ROOT, "CHANGES.md")
    return open(p).read().strip() if os.path.exists(p) else f"###{version}\n- Initial release"


INSTALL = f"""#!/bin/bash
E={EM}
B={BOOT}
mkdir -p "$B/custom" "$B/packages" "$E/images"
if [ -f /tmp/{PLUGIN}-icon.b64 ]; then base64 -d /tmp/{PLUGIN}-icon.b64 > "$E/images/{PLUGIN}.png"; rm -f /tmp/{PLUGIN}-icon.b64; fi
chmod 755 "$E"/scripts/* "$E"/event/*
ln -sf "$E/scripts/rc.{PLUGIN}" {RC}
ln -sf "$E/scripts/rc.{PLUGIN}" /usr/local/sbin/rc.{PLUGIN}
. "$E/scripts/common.sh"
before=$(installed_version)
echo "==> Installing Grafana Alloy binary (pinned v$(pinned_version))"
"$E/scripts/install-binary.sh" || echo "WARNING: binary not installed yet; it is fetched when Alloy first starts."
after=$(installed_version)
cfg_load
manage_cron
if [ "$(cfg SERVICE)" = yes ] && array_started; then
  if is_running; then
    [ "$before" != "$after" ] && {RC} restart
  else
    {RC} start
  fi
fi
echo "==> Grafana Alloy (community) installed. Configure it under Settings > Utilities > Grafana Alloy."
"""

REMOVE = f"""#!/bin/bash
[ -x {RC} ] && {RC} stop
rm -f {RC} /usr/local/sbin/rc.{PLUGIN} /usr/local/bin/alloy /etc/logrotate.d/{PLUGIN} {BOOT}/autoupdate.cron
command -v update_cron >/dev/null 2>&1 && update_cron >/dev/null 2>&1
rm -rf {EM} /var/lib/{PLUGIN}
echo "Grafana Alloy plugin removed. Settings, custom fragments and the cached package are kept in {BOOT}/"
"""

LOGROTATE = f"""/var/log/{PLUGIN}.log {{
  size 5M
  rotate 2
  copytruncate
  missingok
  notifempty
}}
"""

VERSION_ENV = f"""ALLOY_VERSION={ALLOY_VERSION}
ALLOY_SHA256={ALLOY_SHA256}
ALLOY_URL_BASE={ALLOY_URL_BASE}"""


def cdata(text):
    assert not text.startswith(("\n", " ")), "INLINE content is trimmed"
    return "<![CDATA[" + text.replace("]]>", "]]]]><![CDATA[>") + "]]>"


def file_entry(name, content, mode=None, run=None, method=None):
    attrs = f'Name="{name}"'
    if mode:
        attrs += f' Mode="{mode}"'
    if run:
        attrs += f' Run="{run}"'
    if method:
        attrs += f' Method="{method}"'
    body = content.rstrip()
    # Unraid's plugin manager NEVER overwrites an existing file unless the entry carries a
    # checksum that no longer matches (then it deletes and recreates it). Without <MD5>,
    # a plugin update would silently keep the old files. It writes trim(INLINE) + "\n".
    md5 = hashlib.md5((body + "\n").encode()).hexdigest()
    return f"<FILE {attrs}>\n<INLINE>{cdata(body)}</INLINE>\n<MD5>{md5}</MD5>\n</FILE>\n"


def main():
    out = ["<?xml version='1.0' standalone='yes'?>\n\n",
           f'<PLUGIN name="{PLUGIN}" author="jrarseneau" version="{version}" min="7.0.0" '
           f'icon="{PLUGIN}.png" pluginURL="{PLUGIN_URL}" support="{SUPPORT_URL}">\n\n',
           f"<CHANGES>\n{read_changes()}\n</CHANGES>\n\n"]
    out.append(file_entry(f"{EM}/version.env", VERSION_ENV, "0644"))

    for dirpath, _, names in sorted(os.walk(SRC)):
        for n in sorted(names):
            full = os.path.join(dirpath, n)
            rel = "/" + os.path.relpath(full, SRC)
            mode = "0755" if "/scripts/" in rel or "/event/" in rel else "0644"
            with open(full) as fh:
                out.append(file_entry(rel, fh.read(), mode))

    out.append(file_entry(f"/etc/logrotate.d/{PLUGIN}", LOGROTATE, "0644"))
    with open(os.path.join(ROOT, "assets", f"{PLUGIN}.png"), "rb") as fh:
        b64 = base64.b64encode(fh.read()).decode()
    out.append(file_entry(f"/tmp/{PLUGIN}-icon.b64", b64))
    out.append(file_entry(f"/tmp/{PLUGIN}-install.sh", INSTALL, run="/bin/bash"))
    out.append(file_entry(f"/tmp/{PLUGIN}-remove.sh", REMOVE, run="/bin/bash", method="remove"))
    out.append("</PLUGIN>\n")

    with open(out_path, "w") as fh:
        fh.write("".join(out))
    print(f"wrote {out_path} ({os.path.getsize(out_path)} bytes, version {version})")


if __name__ == "__main__":
    main()
