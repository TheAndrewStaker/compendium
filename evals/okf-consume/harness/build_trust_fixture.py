#!/usr/bin/env python3
"""Build fixture-trust/: the search-eval fixture plus OKF v0.3 trust and freshness fields.

The repo fixture (tests/search-eval/wiki) carries no `verified`, `stale_after` or `generated`
fields, so it cannot exercise trust/freshness questions. This script copies it and writes the
fields the way compendium stores them natively (KNOWLEDGE.md conventions): `timestamp: X`
becomes `generated: {by: "process:compendium", at: "X"}`, and the TRUST table below adds
`verified` events and `stale_after`. Page bodies are not changed. `wiki.config.json` adds
`initiatives/` to the export's content_dirs so the OKF bundle covers every non-journal page.

Usage: build_trust_fixture.py SOURCE_WIKI DEST_DIR
Ground truth (as of 2026-12-02) was computed by upstream scan.py on the copy and its export
(results/l2-ground-truth-scan-*.txt); the comments here give the intended tier/freshness.
"""
import json
import re
import shutil
import sys
from pathlib import Path

# path: (verified events [(by, at)], stale_after or None)
TRUST = {
    "concepts/release-train.md": ([("human:ada", "2026-09-01")], "2027-03-01"),       # human-reviewed, fresh
    "concepts/service-level-objectives.md": ([("human:ben", "2026-07-10")], "2026-10-01"),  # human-reviewed, STALE
    "concepts/error-budget.md": ([("process:lint-ci", "2026-07-05")], None),          # machine-confirmed
    "concepts/feature-flags.md": ([], None),                                           # unverified
    "concepts/on-call-rotation.md": ([("human:cy", "2026-09-02")], "2027-01-01"),     # human-reviewed, fresh
    "concepts/code-review.md": ([("human:ada", "2026-03-01")], None),                 # verified only before last change
    "entities/orrery-api.md": ([("human:ben", "2026-06-01")], "2026-09-30"),          # before change, STALE
    "entities/billing-service.md": ([("team:payments", "2026-05-01")], "2026-11-01"),  # machine-confirmed, STALE
    "entities/build-farm.md": ([("process:ci-inventory", "2026-11-01")], None),       # machine-confirmed
    "entities/orrery-web.md": ([], None),
    "reference/runbook-database-failover.md": ([("human:cy", "2026-09-03")], "2026-11-05"),  # human-reviewed, STALE
    "reference/local-dev-setup.md": ([], "2026-07-20"),                               # unverified, STALE
    "reference/glossary.md": ([], None),
    "decisions/2026-03-adopt-postgres.md": ([("human:ada", "2026-03-02")], None),     # human-reviewed
    "decisions/2026-05-drop-legacy-sync.md": ([], None),
    "analyses/2026-08-latency-investigation.md": ([("process:compendium", "2026-08-28")], None),
    "initiatives/cooldown-2026-winter.md": ([], "2026-12-31"),
}

TIMESTAMP = re.compile(r"(?m)^timestamp:[ \t]*(\S+)[ \t]*$")


def main():
    src, dest = Path(sys.argv[1]), Path(sys.argv[2])
    if dest.exists():
        shutil.rmtree(dest)
    shutil.copytree(src, dest)
    for page in sorted(dest.rglob("*.md")):
        rel = page.relative_to(dest).as_posix()
        text = page.read_text(encoding="utf-8")
        if not text.startswith("---\n"):
            continue
        end = text.index("\n---", 4)
        fm, rest = text[4:end], text[end:]
        fm = TIMESTAMP.sub(lambda m: f'generated: {{by: "process:compendium", at: "{m.group(1)}"}}', fm)
        events, stale = TRUST.get(rel, ([], None))
        if events:
            fm += "\nverified:\n" + "".join(f'  - {{by: "{by}", at: "{at}"}}\n' for by, at in events).rstrip("\n")
        if stale:
            fm += f'\nstale_after: "{stale}"'
        page.write_bytes(("---\n" + fm + rest).encode("utf-8"))
    config = {"content_dirs": ["entities/", "concepts/", "notes/", "analyses/", "decisions/",
                               "reference/", "initiatives/"]}
    (dest / "wiki.config.json").write_bytes((json.dumps(config, indent=2) + "\n").encode("utf-8"))
    print(f"wrote {dest}")


if __name__ == "__main__":
    main()
