#!/usr/bin/env python3
"""Vendored-engine integrity. A wiki carries its own copy of the deterministic engine so a
bare clone works with no plugin installed; nothing kept the copy honest.

Three failures, each of which has happened:

  VENDOR-MISSING   a file the manifest promises is absent. lint.sh then calls a script that
                   is not there, and the summary prints "?" for its counter rather than
                   failing, so a check silently does nothing.
  VENDOR-MODIFIED  a vendored file differs from the manifest hash. Either a local edit worth
                   upstreaming, or a partial refresh.
  VENDOR-STALE     the manifest records an older plugin version than the installed plugin.
                   Advisory: a wiki is allowed to lag, but not silently.
With the plugin reachable (CLAUDE_PLUGIN_ROOT, or `plugin_root` in wiki.config.json), each file
is also compared by content, since a version string does not move with every commit:
  VENDOR-BEHIND    the plugin's copy changed (or the plugin vendors a file the wiki lacks) and
                   the wiki's copy is still the vendored one: refresh with wiki-vendor --install.
  VENDOR-AHEAD     the wiki's copy was edited and differs from the plugin: upstream the edit to
                   the plugin, then refresh.

Extension payloads (<wiki>/.wiki/ext/<name>/, vendored by their add-on's setup) carry their own
VENDOR.manifest, paths relative to that directory; this checks them too:
  EXT-MODIFIED     a payload file differs from its manifest (or is missing). Refresh it with
                   the add-on's setup; fix an edit in the add-on, never in the wiki.

No manifest at all is not an error. A wiki predating vendoring, or one that deliberately
runs the plugin directly, has nothing to check.

Advisory, always exits 0. Standalone: python3 hooks/vendor-check.py [WIKI_ROOT]
Ends with: VENDOR=<missing>/<modified>/<stale|behind|drift|ok|->
"""
import glob
import hashlib
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import wikilib


def ext_payloads(kb):
    """EXT-MODIFIED lines for every .wiki/ext/<name>/ payload; returns the count."""
    n = 0
    for man in sorted(glob.glob(os.path.join(kb, ".wiki", "ext", "*", "VENDOR.manifest"))):
        d = os.path.dirname(man)
        name = os.path.basename(d)
        with open(man, encoding="utf-8") as fh:
            for line in fh:
                parts = line.strip().split(None, 1)
                if len(parts) != 2 or len(parts[0]) != 64:
                    continue
                if sha(os.path.join(d, parts[1])) != parts[0]:
                    print(f"  EXT-MODIFIED .wiki/ext/{name}/{parts[1]} (refresh with the "
                          f"add-on's setup; edit the add-on, not the wiki)")
                    n += 1
    return n


def sha(p):
    """CRLF read as LF, as wiki-vendor hashes: a core.autocrlf checkout is not a local edit."""
    try:
        with open(p, "rb") as fh:
            return hashlib.sha256(fh.read().replace(b"\r\n", b"\n")).hexdigest()
    except OSError:
        return None


KB = wikilib.resolve_root(sys.argv[1] if len(sys.argv) > 1 else None)
ext_modified = ext_payloads(KB)
path = os.path.join(KB, "hooks", "VENDOR.manifest")
if not os.path.isfile(path):
    print(f"VENDOR=0/{ext_modified}/drift" if ext_modified else "VENDOR=-")
    sys.exit(0)

declared_version = "0"
entries = []
with open(path, encoding="utf-8") as fh:
    for line in fh:
        line = line.strip()
        if line.startswith("#") or not line:
            continue
        if line.startswith("version "):
            declared_version = line.split(None, 1)[1]
            continue
        parts = line.split(None, 1)
        if len(parts) == 2:
            entries.append((parts[0], parts[1].strip()))

missing, modified = 0, ext_modified
for want_hash, rel in entries:
    got = sha(os.path.join(KB, rel))
    if got is None:
        print(f"  VENDOR-MISSING {rel} (the manifest promises it; a checker that calls it "
              f"will report '?' instead of failing)")
        missing += 1
    elif got != want_hash:
        print(f"  VENDOR-MODIFIED {rel}")
        modified += 1

# The plugin is only reachable when installed. A bare clone skips this half.
stale = False
behind = 0
plugin_root = os.environ.get("CLAUDE_PLUGIN_ROOT") or wikilib.load_config(KB).get("plugin_root")
if plugin_root:
    plugin_root = os.path.expanduser(plugin_root)
    pj = os.path.join(plugin_root, ".claude-plugin", "plugin.json")
    try:
        with open(pj, encoding="utf-8") as fh:
            live = json.load(fh).get("version", "0")
        if live != declared_version:
            print(f"  VENDOR-STALE vendored from {declared_version}, plugin is {live} "
                  f"(refresh: bin/wiki-vendor --install {KB})")
            stale = True
    except (OSError, ValueError):
        plugin_root = None
if plugin_root:
    known = {rel for _, rel in entries}
    upstream = []
    try:
        with open(os.path.join(plugin_root, "hooks", "VENDOR.manifest"), encoding="utf-8") as fh:
            for line in fh:
                parts = line.split()
                if len(parts) == 2 and not line.startswith(("#", "version ")):
                    upstream.append(parts[1])
    except OSError:
        pass
    for rel in upstream:
        if rel not in known and os.path.isfile(os.path.join(plugin_root, rel)):
            print(f"  VENDOR-BEHIND {rel} (the plugin vendors it; this wiki has no copy)")
            behind += 1
    for want_hash, rel in entries:
        up = sha(os.path.join(plugin_root, rel))
        got = sha(os.path.join(KB, rel))
        if up is None or got is None or up == got:
            continue
        if got == want_hash:
            print(f"  VENDOR-BEHIND {rel} (the plugin's copy changed)")
            behind += 1
        else:
            print(f"  VENDOR-AHEAD {rel} (edited here; upstream it to {plugin_root}, then refresh)")
    if behind:
        print(f"  refresh: {plugin_root}/bin/wiki-vendor --install {KB}")

state = "stale" if stale else ("drift" if (missing or modified) else ("behind" if behind else "ok"))
print(f"VENDOR={missing}/{modified}/{state}")
