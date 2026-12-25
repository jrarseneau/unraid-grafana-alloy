#!/usr/bin/env python3
"""Build alloy.plg from src/. Usage: build.py [--version YYYY.MM.DD]"""
import base64, os, sys, datetime

ROOT = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(ROOT, "src")
EM = "/usr/local/emhttp/plugins/alloy"

ALLOY_VERSION = "1.23.0"
ALLOY_SHA256 = "4f29754be839b01d336fc5cc1432a78f8e8c1dc6b827cc92d9f5adfcea5a7863"
ALLOY_URL_BASE = f"https://github.com/grafana/alloy/releases/download/v{ALLOY_VERSION}"

version = datetime.date.today().strftime("%Y.%m.%d")
if "--version" in sys.argv:
    version = sys.argv[sys.argv.index("--version") + 1]

CHANGES = f"""###{version}
- Rebuilt as a full plugin with a WebGUI settings page (Settings > Utilities > Grafana Alloy)
- Pinned Alloy v{ALLOY_VERSION} with SHA256 check; zip cached on flash, boot never needs the network
- Starts on the docker_started/started events, stops on stopping_svcs
- Config generated from settings; custom fragments in /boot/config/plugins/alloy/custom/
- Position data stored in appdata, not RAM"""

INSTALL = r"""#!/bin/bash
E=/usr/local/emhttp/plugins/alloy
B=/boot/config/plugins/alloy
mkdir -p "$B/custom" "$B/packages" "$E/images"
if [ -f /tmp/alloy-icon.b64 ]; then base64 -d /tmp/alloy-icon.b64 > "$E/images/alloy.png"; rm -f /tmp/alloy-icon.b64; fi
chmod 755 "$E"/scripts/* "$E"/event/*
ln -sf "$E/scripts/rc.alloy" /etc/rc.d/rc.alloy
ln -sf "$E/scripts/rc.alloy" /usr/local/sbin/rc.alloy
. "$E/scripts/common.sh"
before=$(installed_version)
echo "==> Installing Grafana Alloy binary (pinned v$(pinned_version))"
"$E/scripts/install-binary.sh" || echo "WARNING: binary not installed yet; it is fetched when Alloy first starts."
after=$(installed_version)
cfg_load
if [ "$(cfg SERVICE)" = yes ] && array_started; then
  if is_running; then
    [ "$before" != "$after" ] && /etc/rc.d/rc.alloy restart
  else
    /etc/rc.d/rc.alloy start
  fi
fi
ls "$B"/*.alloy >/dev/null 2>&1 && echo "NOTE: legacy fragments in $B/*.alloy are ignored; move any you still need to $B/custom/"
echo "==> Grafana Alloy plugin installed. Configure it under Settings > Utilities > Grafana Alloy."
"""

REMOVE = r"""#!/bin/bash
[ -x /etc/rc.d/rc.alloy ] && /etc/rc.d/rc.alloy stop
rm -f /etc/rc.d/rc.alloy /usr/local/sbin/rc.alloy /usr/local/bin/alloy /etc/logrotate.d/alloy
rm -rf /usr/local/emhttp/plugins/alloy /var/lib/alloy
echo "Alloy plugin removed. Settings and cached package kept in /boot/config/plugins/alloy/"
"""

LOGROTATE = """/var/log/alloy.log {
  size 5M
  rotate 2
  copytruncate
  missingok
  notifempty
}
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
    return f"<FILE {attrs}>\n<INLINE>{cdata(content.rstrip())}</INLINE>\n</FILE>\n"


def main():
    out = ["<?xml version='1.0' standalone='yes'?>\n\n",
           f'<PLUGIN name="alloy" author="jrlab" version="{version}" min="7.0.0" icon="alloy.png" '
           f'support="https://github.com/grafana/alloy">\n\n',
           f"<CHANGES>\n{CHANGES}\n</CHANGES>\n\n"]
    out.append(file_entry(f"{EM}/version.env", VERSION_ENV, "0644"))

    for dirpath, _, names in sorted(os.walk(SRC)):
        for n in sorted(names):
            full = os.path.join(dirpath, n)
            rel = "/" + os.path.relpath(full, SRC)
            mode = "0755" if "/scripts/" in rel or "/event/" in rel else "0644"
            with open(full) as fh:
                out.append(file_entry(rel, fh.read(), mode))

    out.append(file_entry("/etc/logrotate.d/alloy", LOGROTATE, "0644"))
    with open(os.path.join(ROOT, "assets", "alloy.png"), "rb") as fh:
        b64 = base64.b64encode(fh.read()).decode()
    out.append(file_entry("/tmp/alloy-icon.b64", b64))
    out.append(file_entry("/tmp/alloy-install.sh", INSTALL, run="/bin/bash"))
    out.append(file_entry("/tmp/alloy-remove.sh", REMOVE, run="/bin/bash", method="remove"))
    out.append("</PLUGIN>\n")

    dest = os.path.join(ROOT, "alloy.plg")
    with open(dest, "w") as fh:
        fh.write("".join(out))
    print(f"wrote {dest} ({os.path.getsize(dest)} bytes, version {version})")


if __name__ == "__main__":
    main()
