#!/usr/bin/env bash
#
# test-retro-signals.sh: offline test of retro-signals.py on made-up transcripts and a
# stubbed Loopable API on the loopback interface. Run by plugin/hooks/test.sh, so by
# guards.yml and release.yml. No real network, no model, nothing outside a temporary folder.
#
#   plugin/scripts/test-retro-signals.sh        prints `ok`/`FAIL` lines and a count

set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RS="$HERE/retro-signals.py"
T="$(mktemp -d)"
SRV=""
trap '[ -n "$SRV" ] && kill "$SRV" 2>/dev/null; rm -rf "$T"' EXIT
fail=0; n=0
ok()  { n=$((n+1)); echo "ok   $1"; }
bad() { n=$((n+1)); echo "FAIL $1" >&2; fail=1; }

REPO="$T/repo"; P="$T/projects"
mkdir -p "$REPO" "$P"
SLUG="$(printf '%s' "$REPO" | sed 's/[^A-Za-z0-9]/-/g')"
mkdir -p "$P/$SLUG" "$P/$SLUG--loopable-worktrees-x"
printf 'project: proj-1\n' > "$REPO/.loopable.yaml"

line() { python3 -I - "$@" <<'PY'
import json,sys
kind,ts,cwd,payload=sys.argv[1:5]
print(json.dumps({"type":kind,"timestamp":ts,"cwd":cwd,"agentSetting":(sys.argv[5] if len(sys.argv)>5 else None),"message":{"content":json.loads(payload)}}))
PY
}
# the output of a failing test run: well past 200 characters, as real ones are
LONG="$(printf 'not ok 1 - a failing assertion in a test file %.0s' 1 2 3 4 5 6)"
fail3() { # three failing runs of one command, ids f1..f3
  for i in 1 2 3; do
    line assistant "2026-01-01T09:5$i:00Z" "$REPO" "[{\"type\":\"tool_use\",\"id\":\"f$i\",\"name\":\"Bash\",\"input\":{\"command\":\"npm test\"}}]" loopable:driver
    line user "2026-01-01T09:5$i:01Z" "$REPO" "[{\"type\":\"tool_result\",\"tool_use_id\":\"f$i\",\"content\":\"Exit code 1\\n$LONG\"}]" loopable:driver
  done
}
{
  line user 2026-01-01T09:00:00Z "$REPO" '"Follow lane a"' loopable:driver
  line assistant 2026-01-01T09:01:00Z "$REPO" '[{"type":"text","text":"Three questions for you."}]' loopable:driver
  line user 2026-01-01T09:02:00Z "$REPO" '"can you use the question dialog"' loopable:driver
  line user 2026-01-01T09:03:00Z "$REPO" '"<teammate-message from=\"verifier\">verify: fail</teammate-message>"' loopable:driver
  line assistant 2026-01-01T09:04:00Z "$REPO" '[{"type":"tool_use","id":"u1","name":"Bash","input":{"command":"git clean -fd"}}]' loopable:driver
  line user 2026-01-01T09:04:01Z "$REPO" '[{"type":"tool_result","tool_use_id":"u1","content":"Permission for this action was denied by the Claude Code auto mode classifier. Reason: [Destructive or Unwanted Actions]."}]' loopable:driver
  line assistant 2026-01-01T09:05:00Z "$REPO" '[{"type":"tool_use","id":"u2","name":"Bash","input":{"command":"shellcheck x.sh"}}]' loopable:driver
  line user 2026-01-01T09:05:01Z "$REPO" '[{"type":"tool_result","tool_use_id":"u2","content":"Exit code 127\n/bin/bash: line 1: shellcheck: command not found"}]' loopable:driver
  fail3
  # a Read of a file that holds the words is not a command that was not found
  line assistant 2026-01-01T09:30:00Z "$REPO" '[{"type":"tool_use","id":"rd1","name":"Read","input":{"file_path":"/x/test.sh"}}]' loopable:driver
  line user 2026-01-01T09:30:01Z "$REPO" '[{"type":"tool_result","tool_use_id":"rd1","content":"1\tbash: notathing: command not found"}]' loopable:driver
  for i in 1 2; do
    line assistant "2025-12-31T09:0$i:00Z" "$REPO" "[{\"type\":\"tool_use\",\"id\":\"o$i\",\"name\":\"Bash\",\"input\":{\"command\":\"make slow\"}}]" loopable:driver
    line user "2025-12-31T09:0$i:01Z" "$REPO" "[{\"type\":\"tool_result\",\"tool_use_id\":\"o$i\",\"content\":\"Exit code 2\\n$LONG\"}]" loopable:driver
  done
  line assistant "2026-01-01T09:59:00Z" "$REPO" '[{"type":"tool_use","id":"o3","name":"Bash","input":{"command":"make slow"}}]' loopable:driver
  line user "2026-01-01T09:59:01Z" "$REPO" '[{"type":"tool_result","tool_use_id":"o3","content":"Exit code 2\nboom"}]' loopable:driver
} > "$P/$SLUG/aaaaaaaa-driver.jsonl"
{
  line user 2026-01-01T11:00:00Z "$REPO/w" '"Build item 7"' loopable:builder
  line user 2026-01-01T11:01:00Z "$REPO/w" '"a builder is not talked to as a lead"' loopable:builder
} > "$P/$SLUG--loopable-worktrees-x/bbbbbbbb-builder.jsonl"

# The stubbed API: sessions and the messages of three inboxes, as the routes answer them.
cat > "$T/stub.py" <<'PY'
import json, sys
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import urlparse, parse_qs
SESSIONS = [
  {"id": "s-fail", "item_id": "item-7", "item_title": "Seven", "verdict": "fail", "verdict_reason": "criterion 2 not met",
   "head_sha": "abc", "opened_at": "2026-01-01T08:00:00", "closed_at": "2026-01-01T09:41:00"},
  {"id": "s-pass", "item_id": "item-8", "verdict": "pass", "opened_at": "2026-01-01T08:00:00", "closed_at": "2026-01-01T09:42:00"},
  {"id": "s-old", "item_id": "item-9", "verdict": "fail", "opened_at": "2025-06-01T08:00:00", "closed_at": "2025-06-01T09:00:00"},
]
def m(seq, type_, to_role, **kw):
    d = {"seq": seq, "id": "m%d" % seq, "type": type_, "to_role": to_role, "from_role": kw.pop("from_role", "driver"),
         "item_id": "item-7", "lane": "lane-a", "round": None, "fields": {}, "text": "", "at": "2026-01-01T10:00:00"}
    d.update(kw); return d
# Rounds as production records them. The driver labels an amendment with the round it
# ANSWERS (item-7: "Amendment 1" carries round 1 and starts round 2) or, with a new assign,
# with the round it STARTS (item-11); both are in the record, so the script counts the rounds
# from the reports and never from the label.
def rep(seq, type_, item, rnd, head, at, **kw):
    frm = {"build_report": "builder", "verify_report": "verifier", "review_report": "reviewer"}[type_]
    return m(seq, type_, "driver", from_role=frm, item_id=item, round=rnd, head_sha=head, at=at, **kw)
MSGS = {
  "builder": [
    m(1, "assign", "builder", round=1, head_sha="base", text="first round", at="2026-01-01T09:00:00"),
    m(2, "amendment", "builder", round=1, head_sha="abc", text="Amendment 1: verifier not_met criterion 3 (limit=500)", at="2026-01-01T10:00:00"),
    m(3, "amendment", "builder", round=2, head_sha="def", text="Amendment 2: take origin/main in", at="2026-01-01T10:30:00"),
    # item-9: all of it before the window
    m(20, "assign", "builder", item_id="item-9", round=1, text="old first", at="2025-06-01T08:00:00"),
    m(22, "amendment", "builder", item_id="item-9", round=1, head_sha="o1", text="too old", at="2025-06-01T10:00:00"),
    # item-11: the other convention, an amendment then an assign that starts round 2
    m(30, "assign", "builder", item_id="item-11", round=1, text="build eleven", at="2026-01-01T08:00:00"),
    m(33, "amendment", "builder", item_id="item-11", round=2, head_sha="e1", text="Amendment 1: Required check red: test/a.test.mjs", at="2026-01-01T10:05:00"),
    m(35, "assign", "builder", item_id="item-11", round=2, head_sha="e1", text="round 2, fix amendment 1 and nothing else", at="2026-01-01T10:05:01"),
    # item-12: its first fix round was before the window, so the one inside it is round 3
    m(42, "amendment", "builder", item_id="item-12", round=1, head_sha="t1", text="Amendment 1: yesterday's", at="2025-12-31T10:00:00"),
    m(45, "amendment", "builder", item_id="item-12", round=2, head_sha="t2", text="Amendment 2: today's", at="2026-01-01T10:10:00"),
    # item-13: a note sent before the first report starts no round
    m(50, "assign", "builder", item_id="item-13", round=1, text="build thirteen", at="2026-01-01T08:00:00"),
    m(51, "amendment", "builder", item_id="item-13", round=1, text="Driver's note on the guards", at="2026-01-01T08:01:00"),
    # item-14: the driver amends on the reviewer's hold while the verifier still runs, then
    # again with the verifier's fail: one fix round, answered by one build at a new head
    m(60, "assign", "builder", item_id="item-14", round=1, text="build fourteen", at="2026-01-01T08:00:00"),
    m(62, "amendment", "builder", item_id="item-14", round=1, head_sha="f1", text="Amendment 1: reviewer hold", at="2026-01-01T10:01:00"),
    m(64, "amendment", "builder", item_id="item-14", round=1, head_sha="f1", text="Amendment 2: verifier fail", at="2026-01-01T10:03:00"),
  ],
  "masterbuilder": [m(5, "escalate", "masterbuilder", round=4, head_sha="ghi", text="three rounds, hand it over", at="2026-01-01T11:00:00"),
                    m(9, "answer", "masterbuilder", text="an answer to a running master builder", at="2026-01-01T11:05:00")],
  "driver": [
    rep(10, "build_report", "item-7", 1, "abc", "2026-01-01T09:20:00", text="built"),
    rep(7, "verify_report", "item-7", 1, "abc", "2026-01-01T09:30:00", fields={"verdict": "fail"}, text="same head as the session close"),
    rep(11, "build_report", "item-7", 2, "def", "2026-01-01T10:20:00", text="fix round 1"),
    rep(6, "verify_report", "item-7", 2, "def", "2026-01-01T10:25:00", fields={"verdict": "not_run"}, text="no browser"),
    rep(12, "build_report", "item-7", 3, "ghi", "2026-01-01T10:50:00", text="fix round 2"),
    rep(13, "review_report", "item-7", 3, "ghi", "2026-01-01T10:55:00", text="hold"),
    rep(21, "build_report", "item-9", 1, "o1", "2025-06-01T09:00:00", text="old build"),
    rep(31, "build_report", "item-11", 1, "e1", "2026-01-01T09:00:00", text="built eleven"),
    rep(32, "verify_report", "item-11", 1, "e1", "2026-01-01T09:10:00", fields={"verdict": "pass"}, text="pass"),
    # a build report the driver relayed late, for the head the round answers: still one round
    rep(34, "build_report", "item-11", 1, "e1", "2026-01-01T10:05:00.500", text="relayed late"),
    rep(61, "build_report", "item-14", 1, "f1", "2026-01-01T09:00:00", text="built fourteen"),
    rep(63, "review_report", "item-14", 1, "f1", "2026-01-01T10:00:30", text="hold"),
    rep(65, "verify_report", "item-14", 1, "f1", "2026-01-01T10:02:00", text="late verdict for the answered head", fields={"verdict": "fail"}),
    rep(66, "build_report", "item-14", 2, "f2", "2026-01-01T10:30:00", text="fix"),
    rep(40, "build_report", "item-12", 1, "t1", "2025-12-31T09:00:00", text="built twelve"),
    rep(41, "review_report", "item-12", 1, "t1", "2025-12-31T09:30:00", text="hold"),
    rep(43, "build_report", "item-12", 2, "t2", "2025-12-31T11:00:00", text="fix round 1"),
    rep(44, "review_report", "item-12", 2, "t2", "2025-12-31T11:30:00", text="hold"),
  ],
}
import os
FAIL_ROLE = os.environ.get("FAIL_ROLE")
# CUT: how many messages an answer carries before the API cuts it for its size, saying `more` (617).
# Without it the stub is today's API, which says nothing of more.
CUT = int(os.environ.get("CUT", "0"))
class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        u = urlparse(self.path); q = parse_qs(u.query)
        if self.headers.get("Authorization") != "Bearer tok":
            self.send_response(401); self.end_headers(); return
        if u.path == "/agent/projects/proj-1/sessions": body = {"sessions": SESSIONS}
        elif u.path == "/agent/projects/proj-1/messages":
            if int(q.get("limit", ["200"])[0]) > 100 or (FAIL_ROLE and q["to_role"][0] == FAIL_ROLE):
                self.send_response(500); self.end_headers(); self.wfile.write(b"internal error"); return
            rows = sorted((x for x in MSGS.get(q["to_role"][0], []) if x["seq"] > int(q.get("after", ["0"])[0])),
                          key=lambda x: x["seq"])
            more = bool(CUT) and len(rows) > CUT
            if CUT: rows = rows[:CUT]
            body = {"messages": rows, "cursor": rows[-1]["seq"] if rows else 0}
            if CUT: body["more"] = more
        else: self.send_response(404); self.end_headers(); return
        data = json.dumps(body).encode()
        self.send_response(200); self.send_header("Content-Type", "application/json"); self.end_headers(); self.wfile.write(data)
srv = HTTPServer(("127.0.0.1", 0), H)
print(srv.server_address[1], flush=True)
srv.serve_forever()
PY
python3 -I "$T/stub.py" > "$T/port" &
SRV=$!
for _ in $(seq 50); do [ -s "$T/port" ] && break; sleep 0.1; done
PORT="$(cat "$T/port")"
printf 'tok' > "$T/token"
export LOOPABLE_TOKEN_FILE="$T/token"; unset LOOPABLE_TOKEN
export LOOPABLE_MAX_TIME=5

WIN=(--since 2026-01-01T00:00 --until 2026-01-02T00:00)
OUT="$T/out.jsonl"
LOOPABLE_API_URL="http://127.0.0.1:$PORT" python3 -I "$RS" --repo "$REPO" --projects "$P" "${WIN[@]}" --out "$OUT" 2> "$T/err"
[ $? -eq 0 ] && ok "exits 0" || { bad "exit code"; cat "$T/err" >&2; }
has() { python3 -I - "$1" "$2" <<'PY'
import json,sys
rows=[json.loads(l) for l in open(sys.argv[1])]
sys.exit(0 if any(eval(sys.argv[2],{"g":g}) for g in rows) else 1)
PY
}
keys=1
for k in type role lane item round at quote; do
  python3 -I - "$OUT" "$k" <<'PY' || { bad "every line has $k"; keys=0; }
import json,sys
sys.exit(0 if all(sys.argv[2] in json.loads(l) for l in open(sys.argv[1])) else 1)
PY
done; [ "$keys" = 1 ] && ok "every line carries type, role, lane, item, round, at and quote"
has "$OUT" "g['type']=='said' and 'question dialog' in g['quote'] and g['role']=='driver'" && ok "the person's words to a driver are a signal" || bad "said"
has "$OUT" "g['type']=='said' and ('teammate' in g['quote'] or g['quote'].startswith('Follow lane') or 'builder is not' in g['quote'])" \
  && bad "an agent message, the first prompt or a builder's prompt is not the person" || ok "an agent message, the first prompt and a builder's prompt are not said"
has "$OUT" "g['type']=='refusal' and g['reason'].startswith('Destructive') and 'git clean' in g['quote']" && ok "a refusal with its reason and command" || bad "refusal"
has "$OUT" "g['type']=='not_found' and 'shellcheck' in g['quote']" && ok "a command not found" || bad "not_found"
[ "$(python3 -I -c 'import json,sys;print(sum(1 for l in open(sys.argv[1]) if json.loads(l)["type"]=="not_found"))' "$OUT")" = 1 ] && ok "only a Bash result is a command not found, a Read holding the words is not" || bad "not_found only for Bash"
has "$OUT" "g['type']=='repeat' and g['times']==3 and g['quote']=='npm test'" && ok "a command failing three times in one session" || bad "repeat"
has "$OUT" "g['type']=='verdict' and g['source']=='session' and g['item']=='item-7' and g['verdict']=='fail' and 'criterion 2' in g['quote']" && ok "a session closed fail, from Loopable" || bad "session verdict"
has "$OUT" "g['type']=='verdict' and g['verdict']=='pass'" && bad "a pass is not a signal" || ok "a pass is not a signal"
has "$OUT" "g['type']=='verdict' and g['at'].startswith('2025')" && bad "outside the window" || ok "a session outside the window is left out"
has "$OUT" "g['type']=='verdict' and g['source']=='message' and g['verdict']=='not_run'" && ok "a verify_report not_run, from the thread" || bad "message verdict"
[ "$(python3 -I -c 'import json,sys;print(sum(1 for l in open(sys.argv[1]) if json.loads(l)["type"]=="verdict"))' "$OUT")" = 3 ] && ok "a verify_report for the head a session already closed is not counted twice (item-7 once, item-14's late fail, the not_run)" || bad "verdict dedup"
has "$OUT" "g['type']=='round' and g['item']=='item-7' and g['round']==2 and g['labelled']==[1] and g['amendment'].startswith('Amendment 1:')" \
  && ok "an amendment labelled with the round it answers starts the next: Amendment 1 is round 2" || bad "first fix round, labelled with the round it answers"
has "$OUT" "g['type']=='round' and g['item']=='item-7' and g['round']==3 and g['amendment'].startswith('Amendment 2:')" \
  && ok "Amendment 2 is round 3, not one lower" || bad "second fix round"
has "$OUT" "g['type']=='round' and g['item']=='item-7' and g['round']==4 and g['kinds']==['escalate'] and 'hand it over' in g['amendment']" \
  && ok "the escalation to the master builder starts round 4" || bad "master builder's round"
has "$OUT" "g['type']=='round' and g['item']=='item-11' and g['round']==2 and g['kinds']==['amendment','assign'] and 'Required check red' in g['amendment']" \
  && ok "an amendment labelled with the round it starts, and its assign, are one round 2 with the amendment's words" || bad "round, other convention"
has "$OUT" "g['type']=='round' and g['item']=='item-12' and g['round']==3 and 'today' in g['amendment']" \
  && ok "a round is numbered from the record before the window too" || bad "round numbered from history"
has "$OUT" "g['type']=='round' and g['item']=='item-14' and g['round']==2 and g['kinds']==['amendment','amendment'] and 'reviewer hold' in g['amendment']" \
  && ok "a verdict for the head the amendment answers does not end the round: item-14 is one round 2" || bad "late verdict splits a round"
[ "$(python3 -I -c 'import json,sys;print(sum(1 for l in open(sys.argv[1]) if json.loads(l)["type"]=="round" and json.loads(l)["item"]=="item-14"))' "$OUT")" = 1 ] \
  && ok "build abc, review abc, amendment abc, verify abc, amendment abc, build def writes one round signal" || bad "item-14 round count"
has "$OUT" "g['type']=='round' and g['item'] in ('item-9','item-13')" \
  && bad "an old round and a note before the first report are not rounds" || ok "an old round and a note before the first report are not rounds"
[ "$(python3 -I -c 'import json,sys;print(sum(1 for l in open(sys.argv[1]) if json.loads(l)["type"]=="round"))' "$OUT")" = 6 ] \
  && ok "six rounds after the first, one per round, a late report and an assign joining theirs" || bad "round count"
has "$OUT" "g['type']=='escalation' and g['round']==4 and g['lane']=='lane-a'" && ok "an escalation to the master builder" || bad "escalation"
[ "$(python3 -I -c 'import json,sys;print(sum(1 for l in open(sys.argv[1]) if json.loads(l)["type"]=="escalation"))' "$OUT")" = 1 ] && ok "an answer to a master builder is not an escalation" || bad "escalation count"
has "$OUT" "g['type']=='repeat' and g['quote']=='make slow'" && bad "failures before the window are not counted" || ok "failures before the window are not counted"
grep -q "Loopable read failed" "$T/err" && bad "against a stub that refuses a page over 100, no read failed" || ok "against a stub that refuses a page over 100, no read failed"

# Loopable unreachable: nothing listens on port 9, and the transcript signals are still listed.
LOOPABLE_API_URL="http://127.0.0.1:9" python3 -I "$RS" --repo "$REPO" --projects "$P" "${WIN[@]}" --out "$T/down.jsonl" 2> "$T/down.err"
[ $? -eq 0 ] && ok "Loopable down: still exits 0" || bad "down exit"
grep -q "Loopable unreachable" "$T/down.err" && ok "Loopable down: says so" || bad "down message"
has "$T/down.jsonl" "g['type']=='refusal'" && ! has "$T/down.jsonl" "g['type'] in ('verdict','round','escalation')" && ok "Loopable down: the transcript signals only" || bad "down signals"
# One inbox failing keeps what was read: the sessions and the other inboxes are still listed.
kill "$SRV" 2>/dev/null; SRV=""
FAIL_ROLE=masterbuilder python3 -I "$T/stub.py" > "$T/port2" &
SRV=$!
for _ in $(seq 50); do [ -s "$T/port2" ] && break; sleep 0.1; done
LOOPABLE_API_URL="http://127.0.0.1:$(cat "$T/port2")" python3 -I "$RS" --repo "$REPO" --projects "$P" "${WIN[@]}" --out "$T/part.jsonl" 2> "$T/part.err"
grep -q "what was read is kept" "$T/part.err" && ! grep -q "Loopable unreachable" "$T/part.err" && ok "a failed page is said and not unreachable" || bad "partial message"
has "$T/part.jsonl" "g['type']=='verdict' and g['source']=='session'" && has "$T/part.jsonl" "g['type']=='round'" && ! has "$T/part.jsonl" "g['type']=='escalation'" && ok "a failed page keeps what was read" || bad "partial keeps"
# The driver's inbox failing says the rounds may be short, and still lists the other inboxes.
kill "$SRV" 2>/dev/null; SRV=""
FAIL_ROLE=driver python3 -I "$T/stub.py" > "$T/port3" &
SRV=$!
for _ in $(seq 50); do [ -s "$T/port3" ] && break; sleep 0.1; done
LOOPABLE_API_URL="http://127.0.0.1:$(cat "$T/port3")" python3 -I "$RS" --repo "$REPO" --projects "$P" "${WIN[@]}" --out "$T/drv.jsonl" 2> "$T/drv.err"
grep -q "rounds are counted from the reports in the driver's inbox" "$T/drv.err" && ok "a failed driver inbox warns that rounds are counted from its reports" || bad "driver inbox warning"
has "$T/drv.jsonl" "g['type']=='escalation'" && ok "a failed driver inbox keeps the other inboxes" || bad "driver inbox partial keeps"
# A page cut for its size is short and not the end: the same signals as from whole pages (617).
kill "$SRV" 2>/dev/null; SRV=""
CUT=3 python3 -I "$T/stub.py" > "$T/port4" &
SRV=$!
for _ in $(seq 50); do [ -s "$T/port4" ] && break; sleep 0.1; done
LOOPABLE_API_URL="http://127.0.0.1:$(cat "$T/port4")" python3 -I "$RS" --repo "$REPO" --projects "$P" "${WIN[@]}" --out "$T/cut.jsonl" 2> "$T/cut.err"
cmp -s "$OUT" "$T/cut.jsonl" && ok "pages cut for their size are read to the end: the same signals" || bad "cut pages lose signals"
[ "$(grep '^loopable:' "$T/cut.err")" = "$(grep '^loopable:' "$T/err")" ] && ok "pages cut for their size: the same count of messages" || bad "cut pages lose messages"
# no token is the same
LOOPABLE_TOKEN_FILE="$T/none" LOOPABLE_API_URL="http://127.0.0.1:$PORT" python3 -I "$RS" --repo "$REPO" --projects "$P" "${WIN[@]}" --out "$T/notok.jsonl" 2> "$T/notok.err"
grep -q "no token" "$T/notok.err" && ok "no token: says so" || bad "no token message"

# A window with no session and no message: exit 2 with a line.
LOOPABLE_API_URL="http://127.0.0.1:$PORT" python3 -I "$RS" --repo "$REPO" --projects "$P" --since 2027-01-01T00:00 --until 2027-01-02T00:00 >/dev/null 2> "$T/empty.err"
[ $? -eq 2 ] && grep -q "no session and no message" "$T/empty.err" && ok "empty window: exit 2 and a line" || bad "empty window"
python3 -I "$RS" --bogus >/dev/null 2>&1; [ $? -eq 2 ] && ok "usage error: exit 2" || bad "usage exit"
[ "$(ls "$REPO" -A)" = ".loopable.yaml" ] && ok "writes nothing in the checkout" || bad "wrote in checkout"

echo "$n checks"
exit $fail
