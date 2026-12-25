#!/usr/bin/env python3
"""Static checks on grafana-alloy.plg (run in CI):
  * every INLINE file has an <MD5> equal to md5(trim(INLINE) + "\\n") -- what Unraid writes -- because the plugin
    manager only replaces an existing file when its checksum no longer matches;
  * every file under src/ is in the plg with identical content;
  * the plg carries pluginURL and a version, and the CA wrapper repeats the same URL.
usage: check_plg.py <repo-root>
"""
import hashlib, os, re, sys, xml.etree.ElementTree as ET

root = sys.argv[1]
plg = os.path.join(root, "grafana-alloy.plg")
tree = ET.parse(plg).getroot()
errors = []
files = {}
for f in tree.findall("FILE"):
    name = f.get("Name")
    inline = f.find("INLINE")
    md5 = f.find("MD5")
    if inline is None:
        continue
    want = hashlib.md5((inline.text.strip() + "\n").encode()).hexdigest()
    if md5 is None:
        errors.append(f"{name}: no <MD5> (an update would not replace this file)")
    elif md5.text != want:
        errors.append(f"{name}: <MD5> {md5.text} != md5 of the content Unraid writes ({want})")
    files[name] = inline.text.strip() + "\n"

src = os.path.join(root, "src")
n = 0
for d, _, names in os.walk(src):
    for fn in names:
        rel = "/" + os.path.relpath(os.path.join(d, fn), src)
        n += 1
        if rel not in files:
            errors.append(f"{rel}: in src/ but missing from the plg")
        elif open(os.path.join(d, fn)).read().strip() + "\n" != files[rel]:
            errors.append(f"{rel}: plg content differs from src/ (rebuild)")
if not tree.get("pluginURL") or not tree.get("version"):
    errors.append("plg lacks pluginURL or version")
ca = open(os.path.join(root, "ca", "grafana-alloy.xml")).read()
if f'<PluginURL>{tree.get("pluginURL")}</PluginURL>' not in ca:
    errors.append("CA wrapper PluginURL does not match the plg pluginURL")
print(f"{len(files)} inline files, {n} source files checked, {len(errors)} problem(s)")
for e in errors:
    print("  -", e)
sys.exit(1 if errors else 0)
