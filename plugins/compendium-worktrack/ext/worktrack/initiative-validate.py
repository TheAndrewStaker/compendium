#!/usr/bin/env python3
"""Worktrack fm-validate step (extension contract v1): what `wiki-fm set` may write.

stdin:  {"root", "rel", "old_fm", "pre_fm", "new_fm", "updates"}  (see core hooks/ext.py)
stdout: {"updates": {...}, "block": "..."}

- Refuses an edit to a board initiative (initiatives/, type: initiative, board not false) that
  would introduce an initiative_schema violation, or that touches a field already in
  violation. A violation the page already had in a field this edit does not touch is left to
  the commit gate. The page as it was before this edit (pre_fm) is the transition baseline,
  so a done page cannot shed its verify in a later call, and activation counts this page.
- Stamps `next_set` (today) when `next` changes, or `next_checked` when the same text is set
  again (a re-verification), unless the caller set either itself.
"""
import datetime
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import worktracklib as wikilib  # noqa: E402


def main():
    p = json.loads(sys.stdin.read() or "{}")
    kb, rel = p.get("root") or "", p.get("rel") or ""
    pre, new, upd = p.get("pre_fm") or "", p.get("new_fm") or "", p.get("updates") or {}
    out = {}

    if upd.get("next") and "next_set" not in upd and "next_checked" not in upd:
        today = datetime.date.today().isoformat()
        if wikilib.frontmatter_value(pre, "next") == wikilib.frontmatter_value(new, "next"):
            out["updates"] = {"next_checked": today}
        else:
            out["updates"] = {"next_set": today, "next_checked": ""}

    schema = wikilib.load_config(kb).get("initiative_schema") or {}
    if schema and rel.startswith("initiatives/") \
            and wikilib.frontmatter_value(new, "type") == "initiative" \
            and wikilib.frontmatter_value(new, "board") != "false":
        n_active = wikilib.active_count(kb, extra={rel: new}) if schema.get("active_max") else None
        # As the gate sees it: a page that was not a board initiative is entering the board.
        prev = pre if wikilib.frontmatter_value(pre, "type") == "initiative" \
            and wikilib.frontmatter_value(pre, "board") != "false" else ""
        before = set(wikilib.initiative_issues(schema, pre))
        bad = [i for i in wikilib.initiative_issues(schema, new, prev, n_active)
               if i not in before or i[0] in upd]
        cap = schema.get("queue_max") or 0
        owner, _ = wikilib.queue_owner(schema)
        if cap and (wikilib.frontmatter_value(new, "waiting_on") or "none") == owner \
                and (wikilib.frontmatter_value(pre, "waiting_on") or "none") != owner:
            total = wikilib.queue_count(kb, owner, extra={rel: new})
            if total > cap:
                bad.append(("waiting_on", f"makes the {owner} queue {total} items > {cap} cap "
                            "(queue_max); clear one first"))
        if bad:
            out["block"] = "\n".join([f"  {field}: {msg}" for field, msg in bad] + [
                "Shorten or correct and rerun. Depth belongs in the page body as a dated log entry."])
    print(json.dumps(out))
    return 0


if __name__ == "__main__":
    sys.exit(main())
