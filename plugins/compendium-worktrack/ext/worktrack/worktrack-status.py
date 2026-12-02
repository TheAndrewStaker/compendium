#!/usr/bin/env python3
"""Worktrack session-context step (extension contract v1, phase session-context).

Moved out of core's session-status.sh. Prints one JSON object {"context", "warn"}:
  - context: active initiatives whose generated.at (legacy timestamp:) is older than 7 days
    (capped at 3), and,
    after a compaction or /clear, where this wiki files what the user asked for;
  - warn: standing aims (config `aims`) whose carrier is finished or parked, or whose
    reviewed: date is past reflect_nudge_days.
Reads the SessionStart payload on stdin. Silent ({}-free, no output) when nothing applies.

Standalone: printf '<SessionStart json>' | worktrack-status.py [WIKI_ROOT]
"""
import datetime
import json
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import worktracklib as wikilib  # noqa: E402

CAP = 3


def stale_initiatives(kb, today):
    out = []
    # Statuses the owner marked unranked (initiative_schema.unranked_statuses) are never stale.
    unranked = tuple((wikilib.load_config(kb).get("initiative_schema") or {})
                     .get("unranked_statuses") or ())
    for f in wikilib.git_files(kb):
        if not f.startswith("initiatives/") or os.path.basename(f) == "index.md":
            continue
        m = re.match(r"^---\n(.*?)\n---", wikilib.read(kb, f), re.S)
        if not m:
            continue
        fm = m.group(1)
        if wikilib.frontmatter_value(fm, "type") != "initiative":
            continue
        if wikilib.frontmatter_value(fm, "board") == "false":
            continue
        if wikilib.frontmatter_value(fm, "assignment_status") in ("done", "parked") + unranked:
            continue
        ts = wikilib.changed_on(fm)
        try:
            age = (today - datetime.date.fromisoformat(ts)).days
        except (TypeError, ValueError):
            continue
        if age > 7:
            out.append((age, f))
    out.sort(reverse=True)
    if not out:
        return ""
    line = "; ".join(f"{f} ({a}d)" for a, f in out[:CAP])
    if len(out) > CAP:
        line += f"; +{len(out) - CAP} more"
    return f"(initiatives stale >7d: {line} -- wiki-fm stamp them on real edits.)"


def aims_warn(kb, cfg, today):
    aims, _ = wikilib.parse_aims(kb, cfg)
    nudge = cfg.get("reflect_nudge_days") or 0
    out = []
    for a in aims:
        if a["superseded"]:
            continue
        age = (today - datetime.date.fromisoformat(a["reviewed"])).days
        if a["carrier_status"] in ("done", "parked"):
            out.append(f"{a['id']} carrier is {a['carrier_status']}")
        elif nudge and age > nudge:
            out.append(f"{a['id']} unreviewed {age}d")
    if not out:
        return ""
    return "standing aims: " + "; ".join(out[:4]) + (f"; +{len(out) - 4} more" if len(out) > 4 else "")


def main():
    kb = wikilib.resolve_root(sys.argv[1] if len(sys.argv) > 1 else None)
    cfg = wikilib.load_config(kb)
    today = datetime.date.today()
    try:
        payload = json.loads(sys.stdin.read() or "{}")
    except ValueError:
        payload = {}
    context, warn = [], []
    s = stale_initiatives(kb, today)
    if s:
        context.append(s)
    if isinstance(payload, dict) and payload.get("source") in ("compact", "clear"):
        owner = wikilib.queue_owner(cfg.get("initiative_schema"))[0] or "owner"
        context.append("(Where to file what the user asked for: an initiative's frontmatter or "
                       "log when one owns it, else a dated bullet in "
                       f"open-asks/{owner}.md shaped '- [ ] YYYY-MM-DD · <who asked, or self> · "
                       "text (source link)'.)")
    try:
        a = aims_warn(kb, cfg, today)
    except Exception:
        a = ""
    if a:
        warn.append(a)
    res = {}
    if context:
        res["context"] = "\n\n".join(context)
    if warn:
        res["warn"] = " | ".join(warn)
    if res:
        print(json.dumps(res))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception:
        sys.exit(0)
