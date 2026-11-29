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
# IN FLIGHT: a trusted worktree whose state names a session the backlog still
# lists as pending, active or awaiting_input. COVERED: a running watch.sh whose
# command line names that item (its id, its ref from the branch, its session, or
# its state directory) — a watch on the inbox alone covers none. Anything the
# hook cannot read is silence: an unreachable backlog never holds a stop.
loopable_remind() {
  [ "$ACTIVE" = true ] && return 0
  if [ "$EVENT" = SubagentStop ]; then
    case "$AGENT_TYPE" in driver|*:driver|*-driver) ;; *) return 0 ;; esac
  fi
  [ -z "$(loopable_state session 2>/dev/null)" ] || return 0
  local project open procs names="" w g sid item ref branch cmds cands=""
  # NO SESSION, NO COST: candidates are read from disk first (a trusted worktree
  # beside this checkout holding a well-formed session id), and the backlog is
  # asked only when there is one.
  while IFS= read -r w; do
    [ -n "$w" ] || continue
    [ "$(loopable_resolved "$w")" != "$(loopable_resolved "$REPO")" ] || continue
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
  # Only a process whose PROGRAM is watch.sh (run directly, or as bash's script):
  # a shell whose command line merely says the word is not a watch.
  procs=$(ps -eo args= 2>/dev/null |
    awk '$1 ~ /(^|\/)watch\.sh$/ || ($1 ~ /(^|\/)(ba|z)?sh$/ && $2 ~ /(^|\/)watch\.sh$/)') || procs=""
  while IFS= read -r w; do
    [ -n "$w" ] || continue
    g=$(git -C "$w" rev-parse --absolute-git-dir 2>/dev/null)/loopable
    sid=$(cat "$g/session" 2>/dev/null)
    item=$(cat "$g/item" 2>/dev/null) || item=""
    printf '%s\n' "$open" | grep -qxF -- "$sid" || continue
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
  jq -nc --arg n "$names" '{decision: "block", reason: ("Items of this lane are in flight and no watch.sh names them: " + $n + ". Before you end the turn, say what each waits on (a builder report file, a pull request checks, a deploy of a merge sha, an answer) and start the one watch that names each of them, with a --deadline of at most 15 minutes; an inbox watch alone does not cover a pull request, a deploy or a builder. This is said once; the next stop goes through.")}'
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
