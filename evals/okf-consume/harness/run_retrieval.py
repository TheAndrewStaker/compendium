#!/usr/bin/env python3
"""Level-1 retrieval eval: compendium wiki-query vs. an emulation of okf-consume's locate step.

okf-consume (skills/okf-consume/SKILL.md, step 2) is an agent procedure, not a ranker. To find
concepts it prescribes EITHER `scan.py <root>` (frontmatter listing; filters --type/--tag/--grep/
--stale/...) OR an index.md walk (root index.md, then the index.md of related directories; a
directory without one -> list files and read each frontmatter), then "look for other concepts on
the same topic, for example with scan.py --grep". It gives no ranking. We emulate three
deterministic agent policies, all of which call the real upstream scan.py (python -I):

  okf-phrase : scan.py --grep "<whole query>" (literal, case-insensitive substring). Order = scan
               order (path). The literal reading of the tool.
  okf-terms  : one scan.py --grep per content word (stopwords dropped, crude suffix strip so
               "deployed" greps "deploy"). Rank by number of distinct words matched, tie-break by
               words matched in title+description (what the scan listing shows), then path.
  okf-index  : index walk over every directory (generous: a real agent opens only "related"
               ones). Candidate text = index link text (or title+description when the directory
               has no index.md) + directory name. Rank by words matched there, then by okf-terms
               score as the follow-up grep.

Limits: a real agent judges relevance semantically from titles/descriptions and can reformulate
greps with synonyms; these emulations cannot, so they UNDER-estimate okf-consume on paraphrases
and are a lower bound. They are also generous in one way: every directory is walked.

compendium: plugins/compendium/bin/wiki-query --limit 5 (same as bin/wiki-eval).

Corpora (built fresh in --work, never in the repo, because wiki-query writes catalog.tsv into its
root and only indexes git-tracked files, so each corpus is `git init` + `git add`, no commit):
  W     : copy of tests/search-eval/wiki (the working wiki)
  Bdef  : `wiki-okf export W` with default content_dirs (drops initiatives/ and journal/)
  Bfull : export with initiatives/ added via wiki.config.json (drops journal/ only)

Usage: run_retrieval.py --plugin-root DIR --scan SCAN_PY --work DIR --out DIR
"""
import argparse
import json
import re
import shutil
import subprocess
import sys
from pathlib import Path

K = 5
STOP = set("""a an the and or of to in on at for by with from is are was were be been do does did
how what why who whom which when where this that these those it its my our your we i me you they
them their there here can could should would will shall may might must not no yes if then than so
about over under into out up down each per get got have has had just very too also all any some
""".split())
SUFFIXES = ("ing", "ed", "es", "s")


def stem(word):
    for suf in SUFFIXES:
        if word.endswith(suf) and len(word) - len(suf) >= 4:
            return word[: -len(suf)]
    return word


def terms(query):
    out = []
    for w in re.findall(r"[a-z0-9]+", query.lower()):
        if len(w) < 3 or w in STOP:
            continue
        s = stem(w)
        if s not in out:
            out.append(s)
    return out


def run(cmd, cwd=None):
    done = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, encoding="utf-8")
    if done.returncode:
        raise SystemExit(f"command failed ({done.returncode}): {cmd}\n{done.stderr}")
    return done.stdout


def git_track(root):
    run(["git", "init", "-q"], cwd=root)
    run(["git", "add", "-A"], cwd=root)


class Okf:
    def __init__(self, scan, root):
        self.scan, self.root, self.cache = scan, root, {}
        listing = self.call()
        self.concepts = listing["concepts"]
        self.by_id = {c["id"]: c for c in self.concepts}

    def call(self, *extra):
        out = run([sys.executable, "-I", str(self.scan), str(self.root), "--now",
                   "2026-12-02T00:00:00Z", "--json", *extra])
        return json.loads(out)

    def grep(self, text):
        if text not in self.cache:
            self.cache[text] = [c["path"] for c in self.call("--grep", text)["concepts"]]
        return self.cache[text]

    def phrase(self, query):
        return self.grep(query.lower())[:K]

    def term_scores(self, query):
        ts = terms(query)
        hits = {}
        for t in ts:
            for p in self.grep(t):
                hits.setdefault(p, set()).add(t)
        meta = {}
        for c in self.concepts:
            shown = f"{c['title']} {c.get('description') or ''}".lower()
            meta[c["path"]] = sum(t in shown for t in ts)
        return ts, hits, meta

    def terms_rank(self, query):
        ts, hits, meta = self.term_scores(query)
        ranked = sorted(hits, key=lambda p: (-len(hits[p]), -meta[p], p))
        return ranked[:K]

    def index_candidates(self):
        """(path, shown text) for every concept reachable by the index walk."""
        concept_paths = {c["path"] for c in self.concepts}
        shown = {}
        dirs = sorted({Path(p).parent.as_posix() for p in concept_paths})
        for d in dirs:
            ddir = self.root / d if d != "." else self.root
            index = ddir / "index.md"
            if index.is_file():
                for text, href in re.findall(r"\[([^\]]+)\]\(([^)]+)\)", index.read_text(encoding="utf-8")):
                    rel = (Path(d) / href).as_posix().lstrip("./") if d != "." else href
                    if rel in concept_paths:
                        shown[rel] = f"{text} {d}"
            for p in concept_paths:
                if Path(p).parent.as_posix() == d and p not in shown:
                    c = next(c for c in self.concepts if c["path"] == p)
                    if index.is_file():
                        continue  # listed nowhere in its directory's index: the walk misses it
                    shown[p] = f"{c['title']} {c.get('description') or ''} {d}"
        return shown

    def index_rank(self, query):
        ts, hits, _ = self.term_scores(query)
        shown = self.index_candidates()
        score = {p: sum(t in txt.lower() for t in ts) for p, txt in shown.items()}
        pool = {p for p in score if score[p]} | set(hits)
        ranked = sorted(pool, key=lambda p: (-score.get(p, 0), -len(hits.get(p, ())), p))
        return ranked[:K]


def compendium_rank(plugin, root, query):
    out = run([sys.executable, str(plugin / "plugins/compendium/bin/wiki-query"), "--root", str(root),
               "--limit", str(K), "--json", *query.split()])
    return [r["path"] for r in json.loads(out)["results"]]


def score(results, cases):
    rows = []
    for case in cases:
        top = results[case["id"]]
        rank = next((i + 1 for i, p in enumerate(top) if p in case["expected"]), None)
        rows.append((case, rank))
    n = len(rows)
    rec = sum(r is not None for _, r in rows) / n
    mrr = sum(1 / r for _, r in rows if r) / n
    return rec, mrr, rows


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--plugin-root", required=True, type=Path)
    ap.add_argument("--scan", required=True, type=Path)
    ap.add_argument("--work", required=True, type=Path)
    ap.add_argument("--out", required=True, type=Path)
    a = ap.parse_args()
    plugin, work = a.plugin_root.resolve(), a.work.resolve()
    here = Path(__file__).resolve().parent.parent
    fixture = plugin / "tests/search-eval/wiki"
    okf_bin = plugin / "plugins/compendium/bin/wiki-okf"

    if work.exists():
        shutil.rmtree(work)
    work.mkdir(parents=True)
    W = work / "W"
    shutil.copytree(fixture, W)
    Wfull = work / "Wfull"
    shutil.copytree(fixture, Wfull)
    (Wfull / "wiki.config.json").write_text(json.dumps({"content_dirs": [
        "entities/", "concepts/", "notes/", "analyses/", "decisions/", "reference/", "initiatives/"]}))
    run([sys.executable, str(okf_bin), "export", str(W), str(work / "Bdef")])
    run([sys.executable, str(okf_bin), "export", str(Wfull), str(work / "Bfull")])
    for root in (W, work / "Bdef", work / "Bfull"):
        git_track(root)

    base = json.loads((plugin / "tests/search-eval/cases.json").read_text(encoding="utf-8"))
    extra = json.loads((here / "cases/paraphrase-extra.json").read_text(encoding="utf-8"))
    sets = {"base24": base, "base+para32": base + extra, "paraphrase-all12":
            [c for c in base + extra if c["category"] == "paraphrase"]}

    systems = {}
    for cname in ("W", "Bdef", "Bfull"):
        root = work / cname
        okf = Okf(a.scan, root)
        systems[f"compendium@{cname}"] = lambda q, r=root: compendium_rank(plugin, r, q)
        systems[f"okf-phrase@{cname}"] = okf.phrase
        systems[f"okf-terms@{cname}"] = okf.terms_rank
        systems[f"okf-index@{cname}"] = okf.index_rank

    all_cases = base + extra
    raw = {name: {c["id"]: fn(c["query"]) for c in all_cases} for name, fn in systems.items()}

    a.out.mkdir(parents=True, exist_ok=True)
    lines = [f"k={K}; MRR is MRR@{K} (0 when the expected page is not in the top {K})", ""]
    lines.append(f"{'system':28} " + " ".join(f"{s:>22}" for s in sets))
    summary = {}
    for name in systems:
        cells = []
        for sname, cases in sets.items():
            rec, mrr, _ = score(raw[name], cases)
            summary.setdefault(name, {})[sname] = {"recall_at_5": round(rec, 3), "mrr_at_5": round(mrr, 3)}
            cells.append(f"R={rec:.3f} MRR={mrr:.3f}")
        lines.append(f"{name:28} " + " ".join(f"{c:>22}" for c in cells))
    lines.append("")
    for name in systems:
        _, _, rows = score(raw[name], all_cases)
        misses = [c["id"] for c, r in rows if r is None]
        lines.append(f"{name} misses ({len(misses)}): {', '.join(misses)}")
    text = "\n".join(lines) + "\n"
    (a.out / "retrieval-summary.txt").write_text(text, encoding="utf-8")
    (a.out / "retrieval.json").write_text(json.dumps({
        "k": K, "summary": summary,
        "cases": [{"id": c["id"], "query": c["query"], "category": c["category"],
                   "expected": c["expected"], "terms": terms(c["query"]),
                   "top5": {n: raw[n][c["id"]] for n in systems}} for c in all_cases]},
        indent=1), encoding="utf-8")
    print(text)


if __name__ == "__main__":
    main()
