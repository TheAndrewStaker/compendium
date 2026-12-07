#!/usr/bin/env python3
"""Narrow secret screen: high-confidence key material only, in ADDED lines only.

Rules (each a specific, low-false-positive shape; no JWT or generic-prefix rule):
  private-key         a PEM private key header
  github-token        a ghp_/gho_/ghs_ token or a github_pat_ token
  anthropic-key       an sk-ant- key
  aws-access-key-id   AKIA followed by 16 upper-case letters or digits

`findings(lines)` yields (rule, line number) and never the matching text, so a refusal can print
the rule and the place without repeating the secret. Used by the commit gate (lint.py, staged
additions) and by stage-source.py (the source before it is copied, and its source-ref). A manual
run scans files: `secretscreen.py <file>...` prints `SECRET <rule> <file>:<line>`.
"""
import re
import sys

RULES = (
    ("private-key", re.compile(r"-----BEGIN (?:[A-Z]+ )*PRIVATE KEY(?: BLOCK)?-----")),
    ("github-token", re.compile(
        r"(?<![A-Za-z0-9_])(?:gh[pos]_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{22,})")),
    ("anthropic-key", re.compile(r"(?<![A-Za-z0-9_-])sk-ant-[A-Za-z0-9_-]{20,}")),
    ("aws-access-key-id", re.compile(r"(?<![A-Z0-9])AKIA[0-9A-Z]{16}(?![A-Z0-9])")),
)


def findings(lines, start=1):
    """(rule, line number) for each rule that matches each line; numbers count from `start`."""
    for n, line in enumerate(lines, start):
        for name, rx in RULES:
            if rx.search(line):
                yield name, n


def scan_text(text):
    return list(findings(text.splitlines()))


def added_lines(diff):
    """(path, line number, text) for each added line of a `git diff -U0` output."""
    path, n = None, 0
    for raw in diff.splitlines():
        if raw.startswith("+++ "):
            p = raw[4:]
            path = None if p == "/dev/null" else (p[2:] if p.startswith("b/") else p)
        elif raw.startswith("@@"):
            m = re.search(r"\+(\d+)", raw)
            n = int(m.group(1)) if m else 0
        elif raw.startswith("+") and path is not None:
            yield path, n, raw[1:]
            n += 1


def diff_findings(diff):
    """(rule, path, line number) for every added line in a diff that matches a rule."""
    out = []
    for path, n, text in added_lines(diff):
        for name, _ in findings([text]):
            out.append((name, path, n))
    return out


def main(argv):
    rc = 0
    for f in argv[1:]:
        with open(f, encoding="utf-8", errors="replace") as fh:
            for rule, n in scan_text(fh.read()):
                print(f"SECRET {rule} {f}:{n}")
                rc = 1
    return rc


if __name__ == "__main__":
    sys.exit(main(sys.argv))
