#!/usr/bin/env python3
"""Stop-hook log guard: the one deterministic check that work left a trace in the wiki.

Worktrack extension step (contract v1, phase `stop`, payload on stdin). It replays the
session's transcript (the Stop payload's transcript_path, plus any subagent transcripts beside
it) and prints {"context": reason} when at least log_guard.min_work `work` events follow the
last `log` event; prints nothing otherwise. Core delivers the context as Stop
additionalContext, so Claude continues without a hook error (never on a continuation, so a
stop chain reports at most once). Off unless log_guard.enabled is true. Silent on any error.

Reading the transcript replaces the old PostToolUse recorder: no per-tool-call hook, no
state file, and nothing to clear at SessionEnd.

Events:
  work  a command from log_guard.work_commands (`git commit`, `gh pr create`, ...) run against
        a directory outside the wiki; or, with work_writes, a file write outside the wiki
  log   a Write/Edit under log_guard.log_dirs other than an index page, a command from
        log_guard.log_commands that did not fail, or a visible Bash write to an initiatives/
        page
A shell command is split into segments on unquoted &&, ||, ;, | and newlines, heredoc bodies
kept apart from the command that reads them, and each segment is tokenized, so a commit
string inside a grep, a quoted string or a heredoc is not a commit, a page write is one the
segment's own command makes (a redirect, an in-place editor, or an interpreter whose script
writes the page), `git -C <dir> commit` is judged
by <dir>, and a `cd` earlier in the same command moves the directory later segments are
judged in. A command whose output says "nothing to commit", or that was interrupted, is not
work; a log command whose output carries its own error prefix is not a log.

Standalone: printf '{"transcript_path":"..."}' | log-guard.py [WIKI_ROOT] [--events]
(--events prints the kind of each event it read, one per line, instead of the verdict.)
"""
import glob
import json
import os
import re
import shlex
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import worktracklib as wikilib  # noqa: E402

WRITE_TOOLS = ("Write", "Edit", "MultiEdit", "NotebookEdit")
GIT_VALUE_FLAGS = {"-C", "-c", "--git-dir", "--work-tree", "--namespace", "--exec-path"}
NOT_WORK_MARKERS = ("nothing to commit", "nothing added to commit")
INTERPRETERS = {"bash", "sh", "zsh", "python3", "python"}
ASSIGN = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=")


def inside(path, root):
    path, root = os.path.normcase(path), os.path.normcase(root).rstrip("\\/")
    return path == root or path.startswith(root + os.sep) or path.startswith(root + "/")


def resolve(path, cur):
    path = os.path.expanduser(os.path.expandvars(path.strip("'\"")))
    return os.path.realpath(path if os.path.isabs(path) else os.path.join(cur, path))


HEREDOC = re.compile(r"<<(-?)[ \t]*(?:'([^'\n]*)'|\"([^\"\n]*)\"|([^\s;&|<>()]+))")


def split_shell(cmd):
    """[(text, body)]: the command's segments split on unquoted &&, ||, ;, | and newlines,
    with each heredoc's body taken out of the text and returned as body."""
    out, cur, body, pending = [], [], [], []
    quote, i, n = None, 0, len(cmd)

    def flush():
        text = "".join(cur).strip()
        if text:
            out.append((text, "\n".join(body)))
        cur.clear()
        body.clear()

    while i < n:
        ch = cmd[i]
        if quote:
            cur.append(ch)
            if ch == "\\" and quote == '"' and i + 1 < n:
                cur.append(cmd[i + 1])
                i += 1
            elif ch == quote:
                quote = None
            i += 1
            continue
        if ch in "'\"":
            quote = ch
        elif ch == "\\" and i + 1 < n:
            cur.append(ch + cmd[i + 1])
            i += 2
            continue
        elif ch == "#" and (not cur or cur[-1][-1:].isspace()):
            while i < n and cmd[i] != "\n":
                i += 1
            continue
        elif cmd.startswith("<<", i) and not cmd.startswith("<<<", i):
            m = HEREDOC.match(cmd, i)
            if m:
                pending.append((m.group(2) or m.group(3) or m.group(4), m.group(1) == "-"))
                cur.append(m.group(0))
                i = m.end()
                continue
        elif ch == "\n":
            lines = cmd[i + 1:].split("\n")
            used = 0
            for delim, tabs in pending:
                taken = []
                while used < len(lines):
                    line = lines[used]
                    used += 1
                    if (line.lstrip("\t") if tabs else line) == delim:
                        break
                    taken.append(line)
                body.append("\n".join(taken))
            if pending:
                i += 1 + sum(len(x) + 1 for x in lines[:used])
                pending.clear()
                flush()
                continue
            flush()
            i += 1
            continue
        elif ch in ";|&" and (ch != "&" or cmd.startswith("&&", i)):
            if ch == "|" and i > 0 and cmd[i - 1] == ">":
                cur.append(ch)
                i += 1
                continue
            flush()
            i += 2 if cmd.startswith(("&&", "||"), i) else 1
            continue
        cur.append(ch)
        i += 1
    flush()
    return out


def segments(cmd):
    """(tokens, text, heredoc body) for each segment of a shell command."""
    for text, body in split_shell(cmd):
        try:
            toks = shlex.split(text)
        except ValueError:
            toks = text.split()
        while toks and (ASSIGN.match(toks[0]) or toks[0] == "env" and len(toks) > 1):
            toks = toks[1:]          # VAR=value git commit, env VAR=value git commit
        if toks:
            yield toks, text, body


SCRIPT_RUNNERS = INTERPRETERS | {"perl", "ruby", "node"}
WRITERS = {"tee", "mv", "cp", "install", "dd"}


def page_write(toks, text, body, rel):
    """True when this segment's own command writes `rel`: a redirect to it, an in-place
    editor or copy naming it, or an interpreter whose script (heredoc or argument) writes it
    and names it as a whole string literal (a markdown link to it inside text is not a path)."""
    if re.search(r">>?\s*['\"]?[^\s'\"]*" + re.escape(rel), text):
        return True
    name = os.path.splitext(os.path.basename(toks[0]))[0]
    if name in WRITERS or name == "sed" and any(t == "-i" or t.startswith("-i") for t in toks[1:]):
        return rel in text
    if name in SCRIPT_RUNNERS:
        script = body + "\n" + text
        return bool(re.search(r"['\"][^'\"\s]*" + re.escape(rel) + r"['\"]", script)) \
            and wikilib.bash_writes(script, rel)
    return False


def is_git(tok):
    return tok == "git" or tok.endswith("/git") or os.path.basename(tok).lower() == "git.exe"


def git_call(toks):
    """(subcommand, -C or --work-tree target) when the segment runs git, else (None, None)."""
    if not toks or not is_git(toks[0]):
        return None, None
    i, target = 1, None
    while i < len(toks) and toks[i].startswith("-"):
        if toks[i] in GIT_VALUE_FLAGS:
            if toks[i] in ("-C", "--work-tree") and i + 1 < len(toks):
                target = toks[i + 1]
            i += 2
        else:
            if toks[i].startswith("--work-tree="):
                target = toks[i].split("=", 1)[1]
            i += 1
    return (toks[i] if i < len(toks) else None), target


def matches(entry, toks):
    """The tool name when a work_commands or log_commands entry matches a tokenized
    segment (an interpreter in front of a script is skipped), else None."""
    want = entry.split()
    if not want:
        return None
    if want[0] == "git":
        sub, _ = git_call(toks)
        return "git" if (sub == want[1] if len(want) > 1 else sub is not None) else None
    # Skip an interpreter and the wiki-python.sh launcher, as in the documented
    # `bash "<wiki>/hooks/wiki-python.sh" "<wiki>/bin/wiki-fm" set ...`.
    j = 0
    while j < len(toks) - 1 and (
            os.path.splitext(os.path.basename(toks[j]))[0] in INTERPRETERS
            or os.path.basename(toks[j]) == "wiki-python.sh"):
        j += 1
    name = os.path.basename(toks[j]).split(".")[0]
    if name == want[0] and [os.path.basename(t) for t in toks[j + 1:j + len(want)]] == want[1:]:
        return name
    return None


def classify_bash(cmd, cwd, kb_real, conf, text, interrupted):
    cur = os.path.realpath(cwd or os.getcwd())
    events = []
    for toks, seg, body in segments(cmd):
        if toks[0] in ("cd", "pushd"):
            cur = resolve(toks[1], cur) if len(toks) > 1 else os.path.expanduser("~")
            continue
        name = next((n for n in (matches(e, toks) for e in conf["log_commands"]) if n), None)
        if name:
            # the tool's own error prefix on a line of its output means it did not log
            # (a note such as "validation skipped" is not a failure: the write happened)
            if re.search(r"(?m)^" + re.escape(name) + r":(?! validation skipped)", text):
                continue
            events.append(("log", " ".join(toks)[:120]))
            continue
        for tok in sorted(set(re.findall(r"[\w./~-]*initiatives/[\w.-]+\.md", seg + "\n" + body))):
            if os.path.basename(tok) != "index.md" and page_write(toks, seg, body, tok):
                events.append(("log", tok))
                break
        else:
            if interrupted or any(m in text for m in NOT_WORK_MARKERS):
                continue
            for entry in conf["work_commands"]:
                if not matches(entry, toks):
                    continue
                _, target = git_call(toks) if entry.startswith("git") else (None, None)
                where = resolve(target, cur) if target else cur
                if not inside(where, kb_real):
                    events.append(("work", " ".join(toks)[:120]))
                break
    return events


def classify(name, inp, cwd, result, kb, conf):
    """[(kind, detail)] for one tool call; result is (output text, interrupted, failed).
    A failed call never counts as a log write; a failed command can still be work."""
    kb_real = os.path.realpath(kb)
    failed = len(result) > 2 and result[2]
    if name in WRITE_TOOLS and failed:
        return []
    if name in WRITE_TOOLS:
        p = inp.get("file_path") or inp.get("notebook_path") or ""
        if not p:
            return []
        real = os.path.realpath(os.path.expanduser(p))
        if inside(real, kb_real):
            rel = os.path.relpath(real, kb_real).replace(os.sep, "/")
            if rel.startswith(tuple(conf["log_dirs"])) and os.path.basename(rel) != "index.md":
                return [("log", rel)]
            return []
        if conf["work_writes"] and not real.startswith(tuple(conf["ignore_write_prefixes"])):
            return [("work", real)]
        return []
    if name != "Bash":
        return []
    events = classify_bash(inp.get("command") or "", cwd, kb_real, conf, result[0], result[1])
    return [e for e in events if e[0] != "log"] if failed else events


def _result(entry, block):
    """(output text, interrupted, failed) for a tool_result, from the richest form present."""
    failed = bool(block.get("is_error"))
    tur = entry.get("toolUseResult")
    if isinstance(tur, dict) and ("stdout" in tur or "stderr" in tur):
        return ("\n".join(str(tur.get(k) or "") for k in ("stdout", "stderr")),
                bool(tur.get("interrupted")), failed)
    c = block.get("content")
    if isinstance(c, list):
        c = "\n".join(str(x.get("text") or "") for x in c if isinstance(x, dict))
    return (str(c or ""), False, failed)


def transcript_files(tp):
    """The session transcript plus its subagents' (<session>/subagents/*.jsonl)."""
    files = [tp] + sorted(glob.glob(os.path.join(os.path.splitext(tp)[0], "subagents", "*.jsonl")))
    return [f for f in files if os.path.isfile(f)]


def events_from(files, kb, conf):
    """[(kind, detail)] for every tool call in the transcripts, in time order."""
    out, order = [], 0
    for path in files:
        calls, results, seq = {}, {}, []
        with open(path, encoding="utf-8", errors="replace") as fh:
            for n, line in enumerate(fh):
                if '"tool_use"' not in line and '"tool_result"' not in line:
                    continue
                try:
                    e = json.loads(line)
                except ValueError:
                    continue
                content = (e.get("message") or {}).get("content")
                if not isinstance(content, list):
                    continue
                for c in content:
                    if not isinstance(c, dict):
                        continue
                    if c.get("type") == "tool_use":
                        cid = c.get("id") or f"{path}:{n}:{len(seq)}"
                        calls[cid] = (e.get("timestamp") or "", c.get("name") or "",
                                      c.get("input") or {}, e.get("cwd"))
                        seq.append(cid)
                    elif c.get("type") == "tool_result":
                        results[c.get("tool_use_id")] = _result(e, c)
        for cid in seq:
            ts, name, inp, cwd = calls[cid]
            for kind, detail in classify(name, inp, cwd, results.get(cid, ("", False, False)), kb, conf):
                out.append((ts, order, kind, detail))
                order += 1
    out.sort(key=lambda x: (x[0], x[1]))
    return [(k, d) for _, _, k, d in out]


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    kb = wikilib.resolve_root(args[0] if args else None)
    conf = wikilib.log_guard_config(wikilib.load_config(kb))
    if not conf.get("enabled"):
        return 0
    try:
        payload = json.load(sys.stdin)
    except (ValueError, OSError):
        return 0
    tp = str(payload.get("transcript_path") or "")
    if not tp or not os.path.isfile(tp):
        return 0
    events = events_from(transcript_files(tp), kb, conf)
    if "--events" in sys.argv:  # diagnostics and tests: one event kind per line
        for kind, _ in events:
            print(kind)
        return 0
    pending = []
    for kind, detail in events:
        if kind == "log":
            pending = []
        else:
            pending.append(detail)
    if len(pending) < max(1, int(conf.get("min_work") or 1)):
        return 0
    shown = "; ".join(pending[-5:])
    log_dirs = ", ".join(conf["log_dirs"])
    print(json.dumps({"context": "\n".join([
        f"wiki: {len(pending)} work event(s) since this session last wrote to the wiki's "
        f"{log_dirs}: {shown}",
        "Before stopping, record where the work stands, with one of:",
        f"  bash \"{kb}/hooks/wiki-python.sh\" \"{kb}/bin/wiki-fm\" set \"{kb}/initiatives/<page>.md\""
        " next=\"<what is true and open now>\" (add verify=, or waiting_on=/ask= when blocked)",
        f"  bash \"{kb}/.wiki/ext/worktrack/journal-append.sh\" \"{kb}\""
        " \"HH:MM · <slug> · <what happened>\"",
    ])}))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception:
        sys.exit(0)
