#!/usr/bin/env python3
"""Harness adapter: the one place that knows how each agent harness talks to a hook.

The hook bodies (auto-commit.py, session-status.py) speak Claude Code's contract: a snake_case
JSON payload on stdin; `hookSpecificOutput` / `systemMessage` JSON on stdout; exit 2 with the
reason on stderr to block a Stop. Codex shares that contract closely enough to be handled inside
the bodies (auto-commit.py exits 0 on a Codex payload). Antigravity CLI does not, so its calls are
translated here, at the process boundary, and the bodies stay single-contract:

  in:  camelCase payload (hookEventName, transcriptPath, conversationId, continuationActive)
       -> the snake_case keys the bodies read; nothing else is passed through, so a key that
       means something else to a body (Codex's `model`) can never leak in.
  out: SessionStart additionalContext -> {"injectSteps":[{"systemMessage":{"systemMessage":..}}]}
       Stop exit 2 + stderr          -> {"decision":"continue","reason":..} and exit 0, because
                                         Antigravity fails open on any non-zero exit: an exit 2
                                         there would let the turn end with the wiki uncommitted.
       Stop notes (no block)         -> {} on stdout, the note on stderr: Stop output is only
                                         decision + reason, so there is no non-blocking channel.

Detection: COMPENDIUM_HARNESS (tests, or a manifest that sets it), else the payload's shape:
`hookEventName` or `conversationId` is Antigravity; anything else is left to the body.
"""
import io
import json
import os
import sys

HARNESSES = ("claude", "codex", "antigravity")
ACTIVE = None       # the harness run() detected, for a body whose budget depends on it
# Antigravity payload key -> the key the hook bodies read
KEYMAP = {
    "hookEventName": "hook_event_name",
    "transcriptPath": "transcript_path",
    "conversationId": "session_id",
    "continuationActive": "stop_hook_active",
    "cwd": "cwd",
    "source": "source",
}


def detect(raw, env=None):
    env = os.environ if env is None else env
    forced = (env.get("COMPENDIUM_HARNESS") or "").strip().lower()
    if forced in HARNESSES:
        return forced
    # The payload's shape wins: a snake_case payload is Claude Code's or Codex's even when an
    # Antigravity variable leaked into the environment (claude started from an agy shell).
    if '"turn_id"' in raw or env.get("CODEX_THREAD_ID"):
        return "codex"
    if any(k in raw for k in ('"hook_event_name"', '"session_id"', '"transcript_path"')):
        return "claude"
    if '"hookEventName"' in raw or '"conversationId"' in raw:
        return "antigravity"
    # Early agy builds sent payloads without hookEventName; only then does the env decide.
    return "antigravity" if env.get("ANTIGRAVITY_CONVERSATION_ID") else "claude"


def normalize(raw):
    """An Antigravity payload as the snake_case payload the bodies read."""
    try:
        d = json.loads(raw) if raw.strip() else {}
    except ValueError:
        d = {}
    if not isinstance(d, dict):
        d = {}
    out = {snake: d[camel] for camel, snake in KEYMAP.items() if camel in d}
    if isinstance(out.get("transcript_path"), str):     # the docs' own examples use ~/.gemini/...
        out["transcript_path"] = os.path.expanduser(out["transcript_path"])
    active = out.get("stop_hook_active") is True
    # Only a turn that ended on its own (NO_TOOL_CALL) may be sent back to fix the wiki: forcing a
    # continuation after USER_CANCELED, an ERROR or a MAX_* limit would override the user or loop.
    reason = d.get("terminationReason")
    if reason and reason != "NO_TOOL_CALL":
        active = True
    if "stop_hook_active" in out or reason:
        out["stop_hook_active"] = active
    return json.dumps(out)


def _json(text):
    try:
        v = json.loads(text) if text.strip() else None
    except ValueError:
        return None
    return v if isinstance(v, dict) else None


def render(event, rc, out, err):
    """Translate a body's (rc, stdout, stderr) into Antigravity's contract: (rc, stdout, stderr)."""
    body = _json(out)
    if event == "SessionStart":
        ctx = ((body or {}).get("hookSpecificOutput") or {}).get("additionalContext") or ""
        if (body or {}).get("systemMessage"):          # warnings: no separate channel there
            ctx = (ctx + "\n\n" if ctx else "") + body["systemMessage"]
        if not ctx:
            return 0, "", err
        return 0, json.dumps({"injectSteps": [{"systemMessage": {"systemMessage": ctx}}]}), err
    # Stop
    if rc == 2:
        reason = err.strip() or "wiki: the commit gate failed; run the wiki lint"
        return 0, json.dumps({"decision": "continue", "reason": reason}), ""
    # Antigravity's Stop output is only decision + reason, and reason reaches the agent only with
    # "continue": a non-blocking note has no channel there. It goes to stderr (the hook log) so it
    # is not lost; `{}` lets the turn end. Any other non-zero exit is a hook failure, not a block:
    # Antigravity fails open on it anyway, so it is reported the same way.
    parts = [err.rstrip("\n")] if err.strip() else []
    if body:
        ctx = (body.get("hookSpecificOutput") or {}).get("additionalContext")
        if ctx:
            parts.append(ctx)
        if body.get("systemMessage"):
            parts.append(body["systemMessage"])
    return 0, "{}", ("\n".join(parts) + "\n") if parts else ""


def run(main, event):
    """Run a hook body under the harness that called it. `event` is the body's event when the
    payload does not say (session-status.py: SessionStart; auto-commit.py: Stop)."""
    raw = (sys.stdin.buffer.read().decode("utf-8", "replace")
           if not sys.stdin.isatty() else "")
    global ACTIVE
    ACTIVE = detect(raw)
    if ACTIVE != "antigravity":
        sys.stdin = io.TextIOWrapper(io.BytesIO(raw.encode("utf-8")), encoding="utf-8")
        return main()
    norm = normalize(raw)
    event = json.loads(norm).get("hook_event_name") or event
    real_out, real_err = sys.stdout, sys.stderr
    sys.stdin = io.TextIOWrapper(io.BytesIO(norm.encode("utf-8")), encoding="utf-8")
    sys.stdout, sys.stderr = io.StringIO(), io.StringIO()
    try:
        try:
            rc = main()
        except SystemExit as e:
            rc = e.code if isinstance(e.code, int) else (0 if e.code is None else 1)
        out, err = sys.stdout.getvalue(), sys.stderr.getvalue()
    finally:
        sys.stdout, sys.stderr = real_out, real_err
    rc, out, err = render(event, rc or 0, out, err)
    if out:
        real_out.write(out + "\n")
    if err:
        real_err.write(err)
    return rc
