#!/usr/bin/env bash
# Stop. One line into the session saying where this stretch of work got to.
#
# WHAT IT IS NOT: a close. Closing `complete` is a CLAIM — a brief revision, a
# HEAD sha, a verifier verdict, every criterion accounted for, screenshots and
# what it cost (S1.3) — and none of that is knowable to a hook watching a
# process end. A hook that closed would either close `error` on every ordinary
# stop, which says the work broke when it did not, or assemble the contract
# out of guesses, which is worse. So the session STAYS OPEN and /loopable:ship
# closes it (S2.5). A session that is still open at the end of a stretch is
# accurate: the work is not finished.
#
# THE KIND IS `result`. S1.2's vocabulary is thought | action | question |
# result | error and there is no `summary` in it; the summary of a stretch of
# work is a result, and inventing a sixth kind for a hook would put a word in
# the schema that no reader knows.
#
# WHAT IT SAYS: the last commit's subject and how many files are still
# uncommitted. NOT the transcript, not the last message, not a model's account
# of itself — the transcript is the session's reasoning, an activity body is
# read by whoever opens the console, and a hook that shipped one into the
# other would be exfiltrating a working process into a shared record. Two
# facts, both read from git, both already visible to anybody with the branch.
#
# It flushes the PostToolUse batch first, so the ordering in the stream is the
# ordering things happened in.
#
# EVERY FAILURE IS A PASS, and silence with it: a Stop hook's stdout is shown,
# so this prints nothing on any path and exits 0.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=/dev/null
. "$HERE/lib.sh"

command -v jq >/dev/null 2>&1 || exit 0
command -v git >/dev/null 2>&1 || exit 0
# The payload is read for two things only, neither a fact about the repository:
# whether this stop is the continuation of one a hook already answered
# (`stop_hook_active`) and which event it is. Reading it also drains the pipe.
INPUT=$(cat 2>/dev/null) || INPUT=""
ACTIVE=$(printf '%s' "$INPUT" | jq -r '.stop_hook_active // false' 2>/dev/null) || ACTIVE=false
EVENT=$(printf '%s' "$INPUT" | jq -r '.hook_event_name // "Stop"' 2>/dev/null) || EVENT=Stop
AGENT_TYPE=$(printf '%s' "$INPUT" | jq -r '.agent_type // ""' 2>/dev/null) || AGENT_TYPE=""
# The stopping session's own transcript (a subagent's is agent_transcript_path),
# read for ONE fact and only by the reminder: the lane its first prompt follows.
TRANSCRIPT=$(printf '%s' "$INPUT" | jq -r 'if .hook_event_name == "SubagentStop" then .agent_transcript_path // "" else .transcript_path // "" end' 2>/dev/null) || TRANSCRIPT=""

REPO=$(loopable_repo) || exit 0
[ -n "$REPO" ] || exit 0

# THE REMINDER (563): a driver that ends its turn with an item of its lane in
# flight and no watch naming it waits on nothing — 14 stalls on 2026-11-28, each
# ended by the marshal's order. Said ONCE to the agent: the stop is held with the
# reason, and the next stop of the same turn arrives with `stop_hook_active` and
# is let through. It is never a refusal of a tool call and never a second hold.
#
# WHO IT IS FOR: a session that follows a lane — the process sits in a checkout
# with NO session of its own while worktrees beside it hold open ones. A person's
# own session on one item (/loopable:start) has its session in its own state
# directory and stays silent. A subagent's stop speaks only for a driver: a
# builder or a verifier is not the one that waits.
#
# IN FLIGHT: a trusted worktree OF THIS SESSION (below) whose state names a session the backlog still
# lists as pending, active or awaiting_input. COVERED: a running watch.sh of THIS session's own whose
# command line names that item (its id, its ref from the branch, its session, or
# its state directory) — a watch on the inbox alone covers none. Anything the
# hook cannot read is silence: an unreachable backlog never holds a stop.
#
# WHOSE WORKTREE, WHOSE WATCH (578). Every worktree of this repository sits under
# the one checkout every driver stops from, so "under this checkout" is every
# worktree. Two facts tell them apart, the first that can be read wins:
#   - THE LANE. A driver follows one (`Follow lane <name>`, the first prompt the
#     marshal or the person gives it), and the backlog says which items each open
#     lane holds. With a lane, a worktree counts when its item is in that lane.
#     This is the one that holds when the drivers are SUBAGENTS of the marshal:
#     they all run inside its one claude process, so a process tells none of them
#     from another. The lane is read from the stopping session's own transcript
#     (`agent_transcript_path` for a subagent), its first prompt only, and goes
#     nowhere but the comparison; the transcript is never read for anything else.
#   - THE OWNER, with no lane: bin/start.sh recorded the claude process that
#     started each worktree (`owner`), and only those equal to this hook's own
#     count — a driver run as its own `claude`. A subagent with no lane counts
#     nothing, since its process is every subagent's. No owner on file, or none
#     to compare, counts nothing: never back to every worktree.
# A watch is this session's own when it descends from this hook's claude process
# and, for a subagent (whose process is shared), when it also names that lane's
# inbox (`--inbox-lane <lane>`, which every driver's watch carries) and is not
# the marshal's (`--role marshal`): the marshal's own watch names `--lane <lane>`
# and `--item <ref>` for the lanes it runs, in the same process, and is no
# driver's cover.
loopable_stop_lane() { # loopable_stop_lane <transcript> -> the lane its first prompt follows
  local t=$1 l
  [ -n "$t" ] && [ -r "$t" ] || return 1
  l=$(head -n 200 "$t" 2>/dev/null | jq -rR 'fromjson? | select(.type == "user" and (.isMeta // false) != true)
      | .message.content | (if type == "string" then . elif type == "array"
          then ([.[]? | select(.type? == "text") | .text] | join(" ")) else "" end)
      | select(. != "") | @json' 2>/dev/null | head -n 1 |
    jq -r 'capture("follow lane (?<l>[A-Za-z0-9._-]+)"; "i").l // empty' 2>/dev/null | sed 's/[.]*$//')
  [[ $l =~ ^[A-Za-z0-9_-][A-Za-z0-9._-]{0,63}$ ]] || return 1
  printf '%s' "$l"
}
# Does an agent name read as the marshal's?
loopable_marshal_name() { case "$1" in marshal|*:marshal|*-marshal) return 0 ;; *) return 1 ;; esac; }
# The agent a transcript records: its first agent-setting record, written near
# the top of a session's file and again on a resume (`claude --resume`, `-c`),
# which carries no --agent on its new command line.
loopable_transcript_agent() { # loopable_transcript_agent <transcript> -> the agent it records
  local t=$1
  [ -n "$t" ] && [ -r "$t" ] || return 1
  head -n 100 "$t" 2>/dev/null | jq -rR 'fromjson? | select(.type == "agent-setting") | .agentSetting // empty' 2>/dev/null | head -n 1
}
# The value an agent's command line gives --agent: argument by argument, never the
# text anywhere in it (a prompt holding "--agent loopable:marshal" is one argument).
# On Linux the arguments are read from /proc exactly; elsewhere from ps, whose
# flattened line is read to the first word that is no option or option value.
loopable_agent_arg() { # loopable_agent_arg <pid> <args from ps> -> the value of --agent
  local q=$1 args=$2 prev="" w
  if [ -z "${LOOPABLE_NO_PROC:-}" ] && [ -r "/proc/$q/cmdline" ]; then
    while IFS= read -r -d '' w; do
      case "$prev" in --agent) printf '%s' "$w"; return 0 ;; esac
      case "$w" in --agent=*) printf '%s' "${w#--agent=}"; return 0 ;; esac
      prev=$w
    done < "/proc/$q/cmdline"
    return 1
  fi
  # (LOOPABLE_NO_PROC=1 forces this path, for the suite.) The words are not globbed,
  # and the scan starts after the word whose basename is claude (it may follow node
  # or bash), so the script path is never taken for the end of the options.
  local seen=0 base
  set -f
  for w in $args; do
    if [ "$seen" = 0 ]; then
      base=${w##*/}; [ "$base" != claude ] || { seen=1; prev=claude; }
      continue
    fi
    case "$prev" in --agent) set +f; printf '%s' "$w"; return 0 ;; esac
    case "$w" in
      --agent=*) set +f; printf '%s' "${w#--agent=}"; return 0 ;;
      -*) ;;
      *) case "$prev" in -*) ;; *) [ "$prev" = claude ] || { set +f; return 1; } ;; esac ;;
    esac
    prev=$w
  done
  set +f
  return 1
}
# Is this session the marshal's? The stop itself names the agent; else the --agent
# its claude process (the nearest ancestor that is claude) was started with, which
# is the live fact; only a command line with no --agent (claude --resume, -c) falls
# back to the agent its transcript records.
loopable_is_marshal() {
  loopable_marshal_name "$AGENT_TYPE" && return 0
  local q=$$ n=0 args b c v=""
  while [ -n "$q" ] && [ "$q" -gt 1 ] 2>/dev/null && [ "$n" -lt 40 ]; do
    args=$(ps -o args= -p "$q" 2>/dev/null) || break
    b=""; c=""; read -r b c _ <<<"$args" || true; b=${b##*/}; c=${c##*/}
    if [ "$b" = claude ] || { [ "$c" = claude ] && case "$b" in node|bash|sh|zsh) true ;; *) false ;; esac; }; then
      v=$(loopable_agent_arg "$q" "$args") || v=""
      break
    fi
    q=$(ps -o ppid= -p "$q" 2>/dev/null | tr -d ' ')
    n=$((n + 1))
  done
  [ -z "$v" ] || { loopable_marshal_name "$v"; return; }
  loopable_marshal_name "$(loopable_transcript_agent "$TRANSCRIPT")"
}
loopable_remind() {
  [ "$ACTIVE" = true ] && return 0
  if [ "$EVENT" = SubagentStop ]; then
    # A driver the marshal starts as a teammate is named driver-<lane>, and that
    # name may be the agent_type its stop carries.
    case "$AGENT_TYPE" in driver|*:driver|*-driver|driver-*) ;; *) return 0 ;; esac
  fi
  [ -z "$(loopable_state session 2>/dev/null)" ] || return 0
  local project open procs names="" w g sid item ref branch cmds cands="" MYOWNER LANE held="" heldany=""
  LANE=$(loopable_stop_lane "$TRANSCRIPT") || LANE=""
  # A subagent with no lane: its claude process is every subagent's, so nothing
  # here says which worktree is its own.
  [ -n "$LANE" ] || [ "$EVENT" != SubagentStop ] || return 0
  MYOWNER=$(loopable_owner) || MYOWNER=""
  # NO SESSION, NO COST: candidates are read from disk first (a trusted worktree
  # beside this checkout holding a well-formed session id), and the backlog is
  # asked only when there is one.
  while IFS= read -r w; do
    [ -n "$w" ] || continue
    [ "$(loopable_resolved "$w")" != "$(loopable_resolved "$REPO")" ] || continue
    # With no lane, only the worktrees this claude process started (`owner`).
    if [ -z "$LANE" ]; then
      [ -n "$MYOWNER" ] || continue
      [ "$(cat "$(git -C "$w" rev-parse --absolute-git-dir 2>/dev/null)/loopable/owner" 2>/dev/null)" = "$MYOWNER" ] || continue
    fi
    loopable_trusted_worktree "$w" "$REPO" || continue
    g=$(git -C "$w" rev-parse --absolute-git-dir 2>/dev/null)/loopable
    sid=$(cat "$g/session" 2>/dev/null) || continue
    loopable_id_ok "$sid" || continue
    cands="${cands}${w}"$'\n'
  done <<WTS
$(git -C "$REPO" worktree list --porcelain 2>/dev/null | sed -n 's/^worktree //p')
WTS
  [ -n "$cands" ] || return 0
  project=$(loopable_project) || return 0
  open=$(loopable_get "/agent/projects/$project/sessions?state=pending,active,awaiting_input" |
    jq -r '.sessions[]?.id' 2>/dev/null) || return 0
  [ -n "$open" ] || return 0
  # With a lane, the items that open lane holds; a lane the backlog does not list
  # (or a read that fails) is silence.
  if [ -n "$LANE" ]; then
    held=$(loopable_get "/agent/projects/$project/lanes?state=open" |
      jq -r --arg l "$LANE" '.lanes[]? | select(((.name // "") | ascii_downcase) == ($l | ascii_downcase)) | .items[]?.item_id // empty' 2>/dev/null) || return 0
    [ -n "$held" ] || return 0
  else
    # A main session that follows no lane and is the MARSHAL (its claude process
    # was started with --agent <...>marshal, or its stop says agent_type marshal)
    # runs the drivers as its subagents: every worktree whose item an open lane
    # holds is a driver's, not its own. Any other session (a driver run as its own
    # claude, which opens its own lane before its first start) skips nothing. A
    # fact about the session, never a name that outlives its lane. A read that
    # fails excludes nothing, as before. A marshal resumed with no --agent on its
    # new command line (claude --resume, -c) is recognised by its transcript's
    # agent-setting record; one with neither that, nor --agent, nor agent_type on
    # its stop is not: it counts its drivers' worktrees too, the reminder of before.
    if loopable_is_marshal; then
      heldany=$(loopable_get "/agent/projects/$project/lanes?state=open" |
        jq -r '.lanes[]? | .items[]?.item_id // empty' 2>/dev/null) || heldany=""
    fi
  fi
  # Only a process whose PROGRAM is watch.sh (run directly, or as bash's script):
  # a shell whose command line merely says the word is not a watch.
  # ONLY THIS SESSION'S OWN (578): the watch is a descendant of the same claude
  # process as this hook. The root is the nearest ancestor of the hook whose
  # program is claude; with none found (another harness) every watch counts, as
  # before, because an unreadable fact is silence and never a hold.
  procs=$(ps -eo pid=,ppid=,args= 2>/dev/null |
    awk -v me="$$" '
      function prog(a,   x, n) { n = split(a, x, " "); p1 = x[1]; p2 = x[2]; sub(/.*\//, "", p1); sub(/.*\//, "", p2) }
      { pid = $1; par[pid] = $2; $1 = ""; $2 = ""; sub(/^ +/, ""); arg[pid] = $0 }
      END {
        root = ""
        for (q = me; q > 1 && !(q in seen); q = par[q]) {
          seen[q] = 1; prog(arg[q])
          if (p1 == "claude" || (p1 ~ /^(node|bash|sh|zsh)$/ && p2 == "claude")) { root = q; break }
        }
        for (pid in arg) {
          a = arg[pid]; split(a, f, " ")
          if (!(f[1] ~ /(^|\/)watch\.sh$/ || (f[1] ~ /(^|\/)(ba|z)?sh$/ && f[2] ~ /(^|\/)watch\.sh$/))) continue
          if (root != "") {
            ok = 0; delete seen2
            for (q = pid; q > 1 && !(q in seen2); q = par[q]) { seen2[q] = 1; if (q == root) { ok = 1; break } }
            if (!ok) continue
          }
          print a
        }
      }') || procs=""
  # A subagent's process is every subagent's: of those watches, its own are the
  # ones naming its lane's inbox, never the marshal's.
  if [ "$EVENT" = SubagentStop ]; then
    procs=$(printf '%s\n' "$procs" | grep -iE -e "--inbox-lane[ =]${LANE//./\\.}( |\$)" |
      grep -viE -e "--role[ =]marshal( |\$)" || true)
  fi
  while IFS= read -r w; do
    [ -n "$w" ] || continue
    g=$(git -C "$w" rev-parse --absolute-git-dir 2>/dev/null)/loopable
    sid=$(cat "$g/session" 2>/dev/null)
    item=$(cat "$g/item" 2>/dev/null) || item=""
    printf '%s\n' "$open" | grep -qxF -- "$sid" || continue
    if [ -n "$LANE" ]; then
      [ -n "$item" ] && printf '%s\n' "$held" | grep -qxiF -- "$item" || continue
    fi
    if [ -z "$LANE" ] && [ -n "$item" ] && [ -n "$heldany" ] && printf '%s\n' "$heldany" | grep -qxiF -- "$item"; then
      continue
    fi
    branch=$(git -C "$w" symbolic-ref --quiet --short HEAD 2>/dev/null) || branch=""
    ref=$(printf '%s' "$branch" | sed -nE 's/.*-([0-9]+)$/\1/p')
    cmds=$(printf '%s\n' "$procs" | grep -F -e "$sid" -e "$g/" -e "$w/" ${item:+-e "$item"} || true)
    if [ -z "$cmds" ] && [ -n "$ref" ]; then
      cmds=$(printf '%s\n' "$procs" | grep -E -e "--item[ =]$ref( |\$)" || true)
    fi
    [ -z "$cmds" ] || continue
    names="${names:+$names, }$(loopable_safe "${branch:-$w}")${ref:+ ($ref)}"
  done <<WTS
$cands
WTS
  [ -n "$names" ] || return 0
  local sub=""
  [ "$EVENT" != SubagentStop ] || sub=" As a subagent, your watch is told from the other drivers' by --inbox-lane $LANE, so it names that too."
  jq -nc --arg n "$names" --arg s "$sub" '{decision: "block", reason: ("Items of this lane are in flight and no watch.sh names them: " + $n + ". Before you end the turn, say what each waits on (a builder report file, a pull request checks, a deploy of a merge sha, an answer) and start the one watch that names each of them, with a --deadline of at most 15 minutes; an inbox watch alone does not cover a pull request, a deploy or a builder." + $s + " This is said once; the next stop goes through.")}'
}
if [ -z "$(loopable_state session 2>/dev/null)" ] || [ "$EVENT" = SubagentStop ]; then
  loopable_remind
  [ "$EVENT" != SubagentStop ] || exit 0
fi

# EVERY WORKTREE'S BATCH, INTO ITS OWN SESSION (336). Under the driver the
# process that stops is the main checkout's, and the batches tool-use.sh kept
# are the builders' — one per worktree, each beside that worktree's session.
# So each worktree with a batch waiting is flushed with LOOPABLE_REPO set to
# it, and nothing is created where there was no batch. A worktree whose
# directory is gone fails `git -C` and is skipped. The list is the trusted
# repository's own `git worktree list`, but a STALE line (a directory deleted
# without `git worktree remove`) names a path anybody can recreate with a
# hand-written .git — so every line is held to loopable_trusted_worktree, the
# same test a tool call is. loopable_activity still refuses a session or
# project that is not an id.
WORKTREES=$(git -C "$REPO" worktree list --porcelain 2>/dev/null | sed -n 's/^worktree //p') || WORKTREES=""
[ -n "$WORKTREES" ] || WORKTREES=$REPO
while IFS= read -r W; do
  [ -n "$W" ] || continue
  loopable_trusted_worktree "$W" "$REPO" || continue
  G=$(git -C "$W" rev-parse --absolute-git-dir 2>/dev/null) || continue
  [ -s "$G/loopable/actions" ] || continue
  ( export LOOPABLE_REPO="$W"; loopable_flush_actions ) >/dev/null 2>&1
done <<EOF
$WORKTREES
EOF

SESSION=$(loopable_state session) || exit 0
loopable_id_ok "$SESSION" || exit 0

SUBJECT=$(git -C "$REPO" log -1 --format=%s 2>/dev/null) || SUBJECT=""
DIRTY=$(git -C "$REPO" status --short 2>/dev/null | grep -c .) || DIRTY=0
BRANCH=$(loopable_branch) || BRANCH=""

BODY="Session stopped on ${BRANCH:-this branch}."
[ -n "$SUBJECT" ] && BODY="$BODY Last commit: $(loopable_safe "$SUBJECT")."
BODY="$BODY ${DIRTY:-0} uncommitted file(s). The session stays open — /loopable:ship closes it with the contract."

loopable_activity result "$BODY"
exit 0
