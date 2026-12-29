#!/usr/bin/env python3
"""retro-signals.py: the moments in a project's recent agent work that may teach something.

It judges nothing and changes nothing: which signals matter, which step caused each and
what the lesson is are the reader's to decide (skills/retro/SKILL.md). One JSON line per
signal, each with type, role, lane, item, round, at and quote.

From LOOPABLE (the agent token, the routes an agent token already reads):
  verdict     a session closed `fail` or `not_run` (sessions), or a verify_report
              message whose verdict is one of them
  round       a build round after the first, with its amendment: an amendment, assign or
              escalate to the builder or the master builder once the item has a report,
              numbered by counting the item's rounds in the record, never by the message's
              own round label (drivers write either the round answered or the one started;
              `labelled` keeps what they wrote)
  escalation  an escalate message (messages)

From the LOCAL TRANSCRIPTS of this checkout and its worktrees, only for what Loopable
does not hold:
  said        what the person typed to a marshal or a driver after its first prompt
  refusal     a command the permission check refused
  not_found   a command that was not there (exit 127)
  repeat      the same command failing three or more times in one session

With Loopable unreachable (no token, no answer, a refusal) it says so on stderr and still
lists the transcript signals. Python 3 standard library only.

Usage: retro-signals.py [--repo <checkout>] [--project <id>] [--since <ISO>] [--until <ISO>]
                        [--hours <n>] [--out <file>] [--projects <dir>]
Default: the current checkout, the project of its .loopable.yaml, the last 48 hours,
signals to stdout, a summary to stderr. Exits 0, or 2 on a usage error or when no
session and no message matched the window.
"""

import argparse
import collections
import datetime
import glob
import json
import os
import re
import subprocess
import sys
import urllib.error
import urllib.request

REFUSED = re.compile(
    r"denied by the Claude Code auto mode classifier|denied by a built-in Claude Code safety check"
)
REASON = re.compile(r"Reason: \[([^\]]+)\]")
# Claude Code writes a failed Bash result as "Exit code N" on the FIRST line, then the output.
NOT_FOUND = re.compile(r"^Exit code 127\b|: command not found", re.I | re.M)
EXIT = re.compile(r"^Exit code (\d+)")
MACHINE = re.compile(
    r"\s*(<pasted_content[^>]*>\s*)?(<(hc|task-notification|teammate-message|system-reminder|command-|local-command)"
    r"|This session is being continued|\[Request interrupted|Caveat:)")
CTRL = re.compile(r"[\x00-\x08\x0b-\x1f\x7f]")
BAD = ("fail", "not_run")
INBOXES = ("builder", "masterbuilder", "driver")
PAGE = 100  # production answers a 500 to a page of 500 rows of the driver inbox


def clip(text, n):
    text = CTRL.sub(" ", " ".join(str(text).split()))
    return text if len(text) <= n else text[: n - 1] + "…"


def slug(path):
    return re.sub(r"[^A-Za-z0-9]", "-", path)


def when(text):
    """A timestamp as an aware UTC datetime, or None. The server's offsetless ones are UTC."""
    if not text or not isinstance(text, str):
        return None
    try:
        d = datetime.datetime.fromisoformat(text.strip().replace("Z", "+00:00"))
    except ValueError:
        return None
    if d.tzinfo is None:
        d = d.replace(tzinfo=datetime.timezone.utc)
    return d.astimezone(datetime.timezone.utc)


def stamp(d):
    return d.strftime("%Y-%m-%dT%H:%M")


# ------------------------------------------------------------------ Loopable --

class Unreachable(Exception):
    pass


def token():
    if os.environ.get("LOOPABLE_TOKEN"):
        return os.environ["LOOPABLE_TOKEN"].strip()
    path = os.environ.get("LOOPABLE_TOKEN_FILE") or os.path.expanduser("~/.config/loopable/token")
    try:
        return "".join(open(path).read().split())
    except OSError:
        return ""


def get(path, tok):
    base = os.environ.get("LOOPABLE_API_URL", "https://api.loopable.ai").rstrip("/")
    req = urllib.request.Request(base + path, headers={"Authorization": "Bearer " + tok})
    try:
        with urllib.request.urlopen(req, timeout=float(os.environ.get("LOOPABLE_MAX_TIME", "30"))) as r:
            return json.loads(r.read().decode("utf-8", "replace"))
    except urllib.error.HTTPError as e:
        raise Unreachable("Loopable answered %s on %s" % (e.code, path.split("?")[0]))
    except (urllib.error.URLError, OSError, ValueError) as e:
        raise Unreachable("Loopable did not answer (%s)" % clip(getattr(e, "reason", e), 80))


def project_of(repo):
    try:
        for line in open(os.path.join(repo, ".loopable.yaml"), errors="replace"):
            m = re.match(r"project:\s*(\S+)", line)
            if m:
                return m.group(1)
    except OSError:
        pass
    return None


def loopable_signals(project, since, until):
    """(signals, sessions in the window, messages in the window, problems). Raises Unreachable
    when there is no token or project, or when nothing at all could be read; a read that fails
    after others succeeded is a line in problems, and what was read is kept."""
    tok = token()
    if not tok:
        raise Unreachable("no token (LOOPABLE_TOKEN or ~/.config/loopable/token)")
    if not project:
        raise Unreachable("no project (--project, or project: in .loopable.yaml)")
    out, sessions, messages, problems, reads = [], 0, 0, [], 0
    seen_heads, seen_msgs = set(), set()

    try:
        session_rows = get("/agent/projects/%s/sessions" % project, tok).get("sessions") or []
        reads += 1
    except Unreachable as e:
        session_rows = []
        problems.append("sessions: %s" % e)
    for s in session_rows:
        opened, closed = when(s.get("opened_at")), when(s.get("closed_at"))
        if not any(t and since <= t <= until for t in (opened, closed)):
            continue
        sessions += 1
        if closed and since <= closed <= until and s.get("verdict") in BAD:
            seen_heads.add((s.get("item_id"), s.get("head_sha")))
            out.append({"type": "verdict", "source": "session", "role": "verifier", "lane": None,
                        "item": s.get("item_id"), "item_title": s.get("item_title"), "round": None,
                        "at": stamp(closed), "session": s.get("id"), "verdict": s.get("verdict"),
                        "head": s.get("head_sha"),
                        "quote": clip(s.get("verdict_reason") or s.get("summary") or s.get("verdict"), 700)})

    every = []  # every message read, of every time: a round is numbered from the item's whole record
    for role in INBOXES:
        after, limit = 0, PAGE
        while True:
            try:
                r = get("/agent/projects/%s/messages?to_role=%s&after=%d&limit=%d" % (project, role, after, limit), tok)
            except Unreachable as e:
                # production answered a 500 to a page of 500: ask for fewer rows before giving up
                if limit > 10 and "answered 5" in str(e):
                    limit //= 2
                    continue
                problems.append("messages to %s after %d: %s" % (role, after, e))
                if role == "driver":
                    problems.append("rounds are counted from the reports in the driver's inbox, "
                                    "so fewer rounds than ran may be listed")
                break
            reads += 1
            rows = r.get("messages") or []
            for m in rows:
                at = when(m.get("at"))
                if not at or m.get("id") in seen_msgs:
                    continue
                seen_msgs.add(m.get("id"))
                every.append((at, m))
                if not (since <= at <= until):
                    continue
                messages += 1
                fields = m.get("fields") if isinstance(m.get("fields"), dict) else {}
                base = {"role": m.get("from_role"), "lane": m.get("lane"), "item": m.get("item_id"),
                        "round": m.get("round"), "at": stamp(at), "message": m.get("id")}
                text = clip(m.get("text") or "", 700)
                kind = m.get("type")
                if kind == "escalate":
                    out.append(dict(base, type="escalation", quote=text or clip(kind, 40)))
                elif kind == "verify_report" and fields.get("verdict") in BAD:
                    if (m.get("item_id"), m.get("head_sha")) not in seen_heads:
                        out.append(dict(base, type="verdict", source="message", verdict=fields["verdict"],
                                        head=m.get("head_sha"), quote=text))
            nxt = r.get("cursor")
            # a page the API cut for its size is short, says `more`, and is not the end (617)
            if (len(rows) < limit and r.get("more") is not True) or not isinstance(nxt, int) or nxt <= after:
                break
            after = nxt
    if not reads:
        raise Unreachable("; ".join(problems))
    out.extend(build_rounds(every, since, until))
    return out, sessions, messages, problems


REPORTS = ("build_report", "verify_report", "review_report")
STARTS = ("amendment", "assign", "escalate")


def build_rounds(every, since, until):
    """The build rounds after the first, numbered from the record and not from the label the
    driver put on a message: drivers label an amendment with the round it answers or with the
    round it starts, and both are in production's record.

    Per item, in the order they were sent: a message that sends the implementer back to work
    (an amendment, an assign or an escalate, to the builder or the master builder) starts the
    next round once the item has a report (built, verified or reviewed). Messages with no new
    build report and no new verify or review report between them (an amendment and its assign,
    two amendments before a ship) are one round. A message before the item's first report
    starts nothing: it is the first round's assign or a note to it."""
    out, state = [], {}
    for at, m in sorted(every, key=lambda x: (x[0], x[1].get("seq") or 0)):
        item, kind = m.get("item_id"), m.get("type")
        if not item:
            continue
        s = state.setdefault(item, {"built": False, "cur": None, "fresh": False})
        if kind in REPORTS:
            s["built"] = True
            cur = s["cur"]
            # a report at a new head ends the open round, a build or a verdict alike; one
            # relayed late for the head the round answers does not
            if cur and m.get("head_sha") != cur["answers"]:
                s["fresh"] = True
            continue
        if kind not in STARTS or m.get("to_role") not in ("builder", "masterbuilder") or not s["built"]:
            continue
        cur = s["cur"]
        if not cur or s["fresh"]:
            cur = {"type": "round", "role": m.get("from_role"), "lane": m.get("lane"), "item": item,
                   "round": (cur["round"] if cur else 1) + 1, "at": stamp(at), "message": m.get("id"),
                   "answers": m.get("head_sha"), "in_window": since <= at <= until,
                   "messages": [], "kinds": [], "labelled": [], "texts": []}
            s["cur"], s["fresh"] = cur, False
            out.append(cur)
        cur["messages"].append(m.get("id"))
        cur["kinds"].append(kind)
        cur["labelled"].append(m.get("round"))
        cur["texts"].append((kind, m.get("text") or ""))
    keep = []
    for g in out:
        texts = g.pop("texts")
        # an amendment says why the round happened; an assign or an escalate only starts it
        why = [t for k, t in texts if k == "amendment"] or [t for _, t in texts]
        g["amendment"] = clip(" | ".join(why), 700)
        g["quote"] = clip("round %d: %s" % (g["round"], " + ".join(g["kinds"])), 80)
        if g.pop("in_window"):
            keep.append(g)
    return keep


# ---------------------------------------------------------------- transcripts --

def parts(content):
    if isinstance(content, str):
        return [("text", content)]
    out = []
    for x in content or []:
        if not isinstance(x, dict):
            continue
        t = x.get("type")
        if t == "text":
            out.append(("text", x.get("text", "")))
        elif t == "tool_use":
            out.append(("use", x))
        elif t == "tool_result":
            c = x.get("content")
            body = c if isinstance(c, str) else " ".join(
                y.get("text", "") for y in c or [] if isinstance(y, dict))
            out.append(("result", (x.get("tool_use_id"), body)))
    return out


def call_line(use):
    i = use.get("input") or {}
    what = i.get("command") or i.get("file_path") or i.get("prompt") or i.get("pattern") or json.dumps(i)
    kind = use.get("name", "?")
    if kind in ("Agent", "Task"):
        kind = "Agent(%s)" % (i.get("subagent_type") or "?")
    return "%s: %s" % (kind, clip(what, 170))


def read(path, since, until):
    """One transcript as a list of items in order, or None when it is outside the window."""
    items, role, cwd, first, t0, t1 = [], None, None, None, None, None
    try:
        handle = open(path, errors="replace")
    except OSError:
        return None
    with handle:
        for line in handle:
            try:
                d = json.loads(line)
            except ValueError:
                continue
            ts = when(d.get("timestamp"))
            if ts:
                t0, t1 = t0 or ts, ts
            cwd = cwd or d.get("cwd")
            role = role or d.get("agentSetting")
            kind = d.get("type")
            if kind not in ("user", "assistant") or d.get("isSidechain"):
                continue
            for p, payload in parts((d.get("message") or {}).get("content")):
                if kind == "user" and p == "text":
                    if first is None:
                        first = payload
                    items.append({"k": "user", "ts": ts, "text": payload})
                elif kind == "assistant" and p == "text" and payload.strip():
                    items.append({"k": "says", "ts": ts, "text": payload})
                elif p == "use":
                    items.append({"k": "use", "ts": ts, "id": payload.get("id"), "use": payload,
                                  "line": call_line(payload)})
                elif p == "result":
                    items.append({"k": "result", "ts": ts, "id": payload[0], "text": payload[1]})
    if not items or not t1 or t1 < since or t0 > until:
        return None
    role = role.split(":")[-1] if role else "other"
    return {"id": os.path.basename(path)[:8], "role": role, "first": first or "", "t0": t0, "items": items}


def around(items, i, before=6, after=5):
    def lines(rng):
        out = []
        for j in rng:
            it = items[j]
            if it["k"] == "use":
                out.append(it["line"])
            elif it["k"] == "says":
                out.append("says: " + clip(it["text"], 200))
            elif it["k"] == "user" and not MACHINE.match(it["text"]):
                out.append("person: " + clip(it["text"], 200))
        return out
    return (lines(range(max(0, i - 40), i))[-before:],
            lines(range(i + 1, min(len(items), i + 40)))[:after])


def transcript_signals(s, since, until):
    items, out = s["items"], []
    uses = {it["id"]: it for it in items if it["k"] == "use"}
    lead = s["role"] in ("marshal", "driver")
    fails = collections.defaultdict(list)
    seen_first = False

    def emit(i, kind, quote, **more):
        ts = items[i]["ts"]
        if not ts or not (since <= ts <= until):
            return
        before, after = around(items, i)
        out.append(dict({"type": kind, "source": "transcript", "role": s["role"], "lane": None,
                         "item": None, "round": None, "at": stamp(ts), "session": s["id"],
                         "quote": quote, "before": before, "after": after}, **more))

    for i, it in enumerate(items):
        if it["k"] == "user":
            text = it["text"].strip()
            if not seen_first:
                seen_first = True
                continue
            if lead and text and not MACHINE.match(text) and len(text) <= 1500:
                emit(i, "said", clip(text, 700))
        elif it["k"] == "result":
            use = uses.get(it["id"])
            cmd = clip((use or {}).get("line", ""), 260)
            body = it["text"] or ""
            head = body[:700]
            if REFUSED.search(head):
                r = REASON.search(head)
                emit(i, "refusal", cmd, reason=r.group(1) if r else "safety check")
            elif use and use["use"].get("name") == "Bash" and NOT_FOUND.search(body[:700]):
                emit(i, "not_found", cmd, output=clip(body[-300:], 260))
            code = EXIT.match(body)
            if use and use["use"].get("name") == "Bash" and code and code.group(1) != "0" \
                    and it["ts"] and since <= it["ts"] <= until:
                fails[clip(use["use"].get("input", {}).get("command", ""), 90)].append(i)
    for key, where in fails.items():
        if len(where) >= 3:
            emit(where[-1], "repeat", key, times=len(where))
    return out


def main():
    ap = argparse.ArgumentParser(add_help=True, description=__doc__.split("\n\n")[0])
    ap.add_argument("--repo")
    ap.add_argument("--project")
    ap.add_argument("--since")
    ap.add_argument("--until")
    ap.add_argument("--hours", type=float, default=48)
    ap.add_argument("--out")
    ap.add_argument("--projects", default=os.path.expanduser("~/.claude/projects"))
    try:
        a = ap.parse_args()
    except SystemExit as e:
        sys.exit(0 if e.code == 0 else 2)
    repo = a.repo
    if not repo:
        try:
            common = subprocess.run(["git", "rev-parse", "--path-format=absolute", "--git-common-dir"],
                                    capture_output=True, text=True, check=True).stdout.strip()
            repo = os.path.dirname(common)
        except (OSError, subprocess.CalledProcessError):
            print("retro-signals: not in a git checkout; pass --repo", file=sys.stderr)
            sys.exit(2)
    repo = os.path.abspath(repo)
    now = datetime.datetime.now(datetime.timezone.utc)
    until = when(a.until) if a.until else now
    since = when(a.since) if a.since else now - datetime.timedelta(hours=a.hours)
    if not since or not until:
        print("retro-signals: --since and --until are ISO times", file=sys.stderr)
        sys.exit(2)

    found, n_sessions, n_messages, transcripts = [], 0, 0, []
    try:
        found, n_sessions, n_messages, problems = loopable_signals(a.project or project_of(repo), since, until)
        for p in problems:
            print("retro-signals: Loopable read failed, what was read is kept: %s" % p, file=sys.stderr)
    except Unreachable as e:
        print("retro-signals: Loopable unreachable: %s; rounds, verdicts and escalations are NOT listed, "
              "only what the local transcripts hold" % e, file=sys.stderr)

    files = [f for pat in (slug(repo), slug(repo) + "--*")
             for f in glob.glob(os.path.join(a.projects, pat, "*.jsonl"))]
    transcripts = [s for s in (read(f, since, until) for f in files) if s]
    for s in transcripts:
        found.extend(transcript_signals(s, since, until))

    if not (transcripts or n_sessions or n_messages):
        print("retro-signals: no session and no message of %s between %s and %s"
              % (repo, since.strftime("%Y-%m-%dT%H:%M:%SZ"), until.strftime("%Y-%m-%dT%H:%M:%SZ")),
              file=sys.stderr)
        sys.exit(2)

    found.sort(key=lambda g: g["at"])
    for n, g in enumerate(found, 1):
        g["n"] = n
    out = open(a.out, "w") if a.out else sys.stdout
    for g in found:
        out.write(json.dumps(g, ensure_ascii=False) + "\n")
    if a.out:
        out.close()

    kinds = collections.Counter(g["type"] for g in found)
    roles = collections.Counter(s["role"] for s in transcripts)
    print("loopable: %d sessions, %d messages in the window" % (n_sessions, n_messages), file=sys.stderr)
    print("transcripts: %d %s" % (len(transcripts), dict(roles)), file=sys.stderr)
    print("signals: %d %s" % (len(found), dict(kinds)), file=sys.stderr)
    rounds = collections.Counter(g["item"] for g in found if g["type"] == "round" and g.get("item"))
    if rounds:
        print("item rounds after the first: %s" % dict(rounds), file=sys.stderr)
    reasons = collections.Counter(g.get("reason") for g in found if g["type"] == "refusal")
    if reasons:
        print("refusals by reason: %s" % dict(reasons), file=sys.stderr)


if __name__ == "__main__":
    main()
