#!/usr/bin/env bash
# /loopable:ship — the whole finish sequence, as ONE script in TWO halves.
#
#   ship.sh --prepare [--trailer <line>]
#   ship.sh --close   [--trailer <line>]
#
# WHY TWO HALVES AND NOT ONE. `bin/start.sh` is a single call because every
# step of starting is a step a script can take. Finishing is not: between the
# checks and the close there are two SUBAGENTS to run, and a shell cannot
# spawn an agent. So the sequence is split at exactly the seam where a model
# is required, and `commands/ship.md` is three lines long — prepare, run the
# two agents, close. Everything on either side of that seam is code, for
# start.sh's reason: a model asked to remember eight steps will one day do
# seven of them, and the one it drops will be the one with a refusal in it.
#
# --prepare  refuses what cannot be shipped (no session, a dirty tree, a
#            branch nobody has pushed), opens the next session when the one
#            on record has closed (a fix round), clears any report left over
#            from a previous run, and prints the pack, the HEAD sha and the
#            exact shape the two reports must have.
# --close    reads the two reports, uploads them and the screenshots as
#            attachments on the session, finishes the pull request — on the
#            draft the builder opened, or on one it opens as a draft naming
#            the item when there is none: one comment with the verification
#            and the review, and `gh pr ready` on a pass whose head merges
#            into main as it stands (a conflict, or a check that cannot run,
#            leaves the draft and says so) — closes the
#            session with the contract AND that url, and says what moved.
#
# A COMMAND IS NOT A HOOK. Every failure here prints a sentence and exits
# non-zero — somebody typed this and is waiting for a pull request. The
# timeout grows for the same reason (LOOPABLE_MAX_TIME in lib.sh).
#
# NOTHING IS EVER UNDONE, which is why the PULL REQUEST IS OPENED BEFORE THE
# CLOSE. The close is a session's one and only write — `closed_at IS NULL` in
# its WHERE is what makes a second close a 404 rather than a rewrite — so the
# url has to be in hand before it, and there is deliberately no route that adds
# one afterwards. Doing it this way also retires the edge the old order had: a
# `gh pr create` failing after the close used to leave an item in `in_review`
# with no pull request and nowhere to record one. Now a failure there is
# survivable in both directions — the close still happens, naming no url, and a
# second `--close` finds the pull request that already exists and closes with
# it, if the first close was the thing that failed.
#
# A `fail` VERDICT STILL CLOSES. The contract wants the truth, and a harness
# that only reported successes would be a harness whose reports mean nothing.
# The pull request says so in its comment and stays a draft, the script exits 1, and
# the merge guard refuses a merge at that HEAD while its close says `fail`.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
# A command was ASKED for the backlog, so it waits 30 s unless told otherwise.
# Set BEFORE lib.sh: its own default (4, for the hooks) is a `:-` too, and
# whichever runs first wins.
LOOPABLE_MAX_TIME="${LOOPABLE_MAX_TIME:-30}"
# shellcheck source=/dev/null
. "$HERE/../hooks/lib.sh"

say() { printf '%s\n' "$*"; }
die() { printf '%s\n' "$*" >&2; exit 1; }
# curl exit 28 is a timeout; say so, and after how long, instead of "did not
# answer" for a backlog that was merely slow. api() leaves the curl status in
# API_CURL_FILE for the same subshell reason as the HTTP status.
unanswered() { # unanswered <item> <detail> -> "The backlog <...> for <item> (<detail>)."
  if [ "$(cat "$API_CURL_FILE" 2>/dev/null)" = 28 ]; then
    printf 'The backlog timed out after %ss for %s' "$LOOPABLE_MAX_TIME" "$1"
  else printf 'The backlog did not answer for %s (%s)' "$1" "$2"; fi
}

MODE=""
TRAILER=""
while [ $# -gt 0 ]; do
  case "$1" in
    --prepare|--close) MODE=${1#--} ;;
    --trailer) TRAILER=${2:-}; shift ;;
    *) die "ship.sh takes --prepare or --close, and an optional --trailer <line>. Got: $1" ;;
  esac
  shift
done
[ -n "$MODE" ] || die "ship.sh takes --prepare or --close. /loopable:ship runs both, in that order."

for tool in jq git curl; do
  command -v "$tool" >/dev/null 2>&1 || die "$tool is needed to ship, and is not on PATH."
done
[ -n "$(loopable_token)" ] || die \
  "No Loopable token. Put one at ~/.config/loopable/token (0600), or set LOOPABLE_TOKEN."

# ----------------------------------------------------------- the worktree --
#
# THE BRANCH THIS COMMAND IS STANDING IN, not the session's project directory.
# `loopable_repo` prefers CLAUDE_PROJECT_DIR, which is where the session
# started — and a session started in the main checkout that then worked inside
# a worktree would ship the wrong branch's sha. So the worktree is resolved
# from the current directory and then EXPORTED as LOOPABLE_REPO, so that every
# helper below (the state dir, the config file) agrees with it.
WORKTREE=$(git rev-parse --show-toplevel 2>/dev/null) ||
  die "Not inside a git repository, so there is no branch to ship."
[ -n "$WORKTREE" ] || die "Not inside a git repository, so there is no branch to ship."
export LOOPABLE_REPO="$WORKTREE"

loopable_config_file >/dev/null 2>&1 ||
  die "No .loopable.yaml at $WORKTREE — this repository has not said which Loopable
project it belongs to, so there is no session to close and no item to name."
PROJECT=$(loopable_project) || {
  PRC=$?
  # A lookup that timed out is not a token that sees many projects.
  [ "$PRC" = 28 ] && die "The backlog timed out after ${LOOPABLE_MAX_TIME}s when asked which project this repository belongs to."
  # Any other failure of the lookup is a failure, not a token that sees many.
  [ "$PRC" = 90 ] && die "Cannot tell which project this repository belongs to: no \`project:\` in .loopable.yaml, and the backlog answered with no project this token can see, or with something that is not a project list."
  [ "$PRC" = 1 ] || die "The project lookup failed (curl exit $PRC) when asking which project this repository belongs to: no \`project:\` in .loopable.yaml, and the backlog did not answer it."
  die "Cannot tell which project this repository belongs to: no \`project:\` in .loopable.yaml,
and this token can see more than one."
}
# Every request below carries the project in its path, so it has to be an id.
loopable_id_ok "$PROJECT" || die \
  "The \`project:\` in .loopable.yaml is not a project id, so no request is made with it."

BRANCH=$(git -C "$WORKTREE" symbolic-ref --quiet --short HEAD 2>/dev/null) || BRANCH=""
case "$BRANCH" in
  '' ) die "HEAD is detached, so there is no branch to open a pull request from." ;;
  main|master) die "You are on $BRANCH. A pull request opens from a branch — /loopable:start
makes one, in its own worktree." ;;
esac

STATE=$(loopable_state_dir) || die "Cannot write under this repository's git directory."
ITEM=$(loopable_state item 2>/dev/null) || ITEM=""
SESSION=$(loopable_state session 2>/dev/null) || SESSION=""
if [ -z "$ITEM" ] || [ -z "$SESSION" ]; then
  die "This worktree has no Loopable session open, so there is nothing to close.

Work is started with:

  /loopable:start <item id | ref | next>

which claims the item, makes the worktree and opens the session. If the session
was opened elsewhere, put its ids in $STATE/item and $STATE/session."
fi
# Both ids go into API paths — the item's pack, the close, the attachments —
# so each has to be an id: the hooks' rule (loopable_id_ok in lib.sh), for the
# same reason.
loopable_id_ok "$SESSION" && loopable_id_ok "$ITEM" || die \
  "$STATE/item or $STATE/session does not hold an id, so there is nothing to close. Put
the ids of the item and its open session there, or start the work again with /loopable:start."

# ------------------------------------------------------------- the checks --
#
# THIS SCRIPT COMMITS NOTHING AND PUSHES NOTHING, and both refusals below come
# from that one decision. A close says "I verified THIS commit"; a script that
# committed on the way past would be closing at a commit no verifier ever saw,
# and a script that pushed would be deciding on somebody's behalf that the work
# is ready to leave the machine. So the tree must be clean and the branch must
# already be on the remote, and the refusal prints the command to run.
DIRTY=$(git -C "$WORKTREE" status --porcelain 2>/dev/null | grep -c .)
if [ "$DIRTY" != 0 ]; then
  die "$DIRTY file(s) are uncommitted, so the sha a verifier checked is not the sha
about to be shipped. Commit them first:

  git -C $WORKTREE add -A && git -C $WORKTREE commit

Then run /loopable:ship again. This command never commits for you."
fi

UPSTREAM=$(git -C "$WORKTREE" rev-parse --abbrev-ref '@{u}' 2>/dev/null) || UPSTREAM=""
HEAD_SHA=$(git -C "$WORKTREE" rev-parse HEAD 2>/dev/null | tr 'A-Z' 'a-z')
[ -n "$HEAD_SHA" ] || die "This branch has no commits yet, so there is nothing to ship."
if [ -z "$UPSTREAM" ]; then
  die "$BRANCH has never been pushed, so there is no pull request to open on it:

  git -C $WORKTREE push -u origin $BRANCH

Then run /loopable:ship again. This command never pushes for you."
fi
REMOTE_SHA=$(git -C "$WORKTREE" rev-parse "$UPSTREAM" 2>/dev/null | tr 'A-Z' 'a-z')
if [ "$REMOTE_SHA" != "$HEAD_SHA" ]; then
  die "$BRANCH is ahead of $UPSTREAM: the close would claim $(printf '%s' "$HEAD_SHA" | cut -c1-12)
and the pull request would carry $(printf '%s' "$REMOTE_SHA" | cut -c1-12).

  git -C $WORKTREE push

Then run /loopable:ship again. This command never pushes for you."
fi

SHORT=$(printf '%s' "$HEAD_SHA" | cut -c1-12)
REPORTS="$STATE"
VERIFY_JSON="$REPORTS/verify.json"
VERIFY_MD="$REPORTS/verify.md"
REVIEW_MD="$REPORTS/review.md"
EVIDENCE="$REPORTS/evidence"

# The API, with the BODY and the STATUS both — unlike the hooks' helpers,
# which use `curl -f` and throw the body away. A 422 from the close contract
# names every missing field at once, and that sentence is the most useful
# thing this script can print.
# THE STATUS TRAVELS THROUGH A FILE, not a variable, because every call here
# is `x=$(api ...)` — a command substitution is a subshell, and a variable it
# sets is gone by the time the caller reads it. That bug is invisible until
# the day something refuses and the refusal says "HTTP 0".
API_CODE_FILE="${TMPDIR:-/tmp}/loopable-ship-$$.code"
API_CURL_FILE="${TMPDIR:-/tmp}/loopable-ship-$$.curl"
trap 'rm -f "$API_CODE_FILE" "$API_CURL_FILE"' EXIT
api_code() { cat "$API_CODE_FILE" 2>/dev/null || printf '0'; }
api() { # api <METHOD> <path> [json body] -> the body on stdout, the status in api_code
  local out code token
  local -a data=()
  token=$(loopable_token)
  # Bash 3.2 (macOS) treats an empty array as unset under set -u, so the
  # expansion below is guarded.
  # An ARRAY, not `${3:+--data-binary "$3"}`: a JSON body has spaces in it and
  # an unquoted expansion would hand curl a dozen arguments.
  [ $# -ge 3 ] && data=(--data-binary "$3")
  out=$(curl -sS --max-time "$LOOPABLE_MAX_TIME" -X "$1" \
    -w '\n%{http_code}' \
    -H "Authorization: Bearer $token" -H 'Content-Type: application/json' \
    ${data[@]+"${data[@]}"} "$LOOPABLE_API$2" 2>/dev/null) || { printf '%s' "$?" > "$API_CURL_FILE"; printf '0' > "$API_CODE_FILE"; return 1; }
  : > "$API_CURL_FILE"
  code=$(printf '%s' "$out" | tail -1)
  printf '%s' "$code" > "$API_CODE_FILE"
  printf '%s' "$out" | sed '$d'
  case "$code" in 2*) return 0 ;; *) return 1 ;; esac
}
api_message() { # the API's own sentence, or a fallback
  local m; m=$(printf '%s' "$1" | jq -r '.message // .error // empty' 2>/dev/null)
  [ -n "$m" ] || m="HTTP $(api_code)"
  loopable_safe "$m"
}

# ============================================================== --prepare ==
if [ "$MODE" = prepare ]; then
  ANSWER=$(api GET "/agent/projects/$PROJECT/items/$ITEM/pack") || die \
    "$(unanswered "$ITEM" "$(api_message "$ANSWER")"). Nothing has been changed."
  PACK=$(printf '%s' "$ANSWER" | jq -c '.pack // empty' 2>/dev/null)
  [ -n "$PACK" ] || die "The pack for $ITEM came back empty. Nothing has been changed."
  field() { printf '%s' "$PACK" | jq -r "$1 // empty"; }

  # A SESSION CLOSES ONCE, so a fix round after a `fail` or `not_run` close has
  # to ship on a new one — and that step used to be prose in the driver, which a
  # person shipping by hand had to rediscover. So the state file's session is
  # ASKED about, not assumed: `closed_at` is the fact the one-open-per-item index
  # is partial on, and only a session the API says is closed is replaced. An open
  # one is left alone, which is what keeps this from ever meeting that index.
  # The ids on record were checked above; the new one is checked the same way
  # before it becomes a file.
  SESS=$(api GET "/agent/projects/$PROJECT/sessions/$SESSION") || die \
    "Could not read session $SESSION ($(api_message "$SESS")). Nothing has been changed."
  if [ -n "$(printf '%s' "$SESS" | jq -r '.session.closed_at // empty' 2>/dev/null)" ]; then
    # The same item, harness, repo and branch as the run it follows; what the
    # closed row does not say is what start.sh would have said.
    S_HARNESS=$(printf '%s' "$SESS" | jq -r '.session.harness // empty')
    S_REPO=$(printf '%s' "$SESS" | jq -r '.session.repo // empty')
    S_BRANCH=$(printf '%s' "$SESS" | jq -r '.session.branch // empty')
    OPEN=$(jq -nc --arg i "$ITEM" --arg h "${S_HARNESS:-claude-code}" \
      --arg r "${S_REPO:-$(basename "$WORKTREE")}" --arg b "${S_BRANCH:-$BRANCH}" \
      '{item_id: $i, harness: $h, repo: $r, branch: $b}')
    OPENED=$(api POST "/agent/projects/$PROJECT/sessions" "$OPEN") || die \
      "Session $SESSION is closed, and opening the next one was refused ($(api_message "$OPENED")).
Nothing has been changed."
    NEXT=$(printf '%s' "$OPENED" | jq -r '.session.id // empty' 2>/dev/null)
    loopable_id_ok "$NEXT" || die \
      "Session $SESSION is closed, and the API's answer to opening the next one named no session id."
    loopable_state_put session "$NEXT" || die \
      "Opened session $NEXT, but could not write it into $STATE/session — put it there by hand."
    say "Session $SESSION was closed, so this run ships on a new one: opened $NEXT and recorded it in $STATE/session."
    SESSION=$NEXT
  fi

  # LAST RUN'S REPORTS ARE THIS RUN'S LIE. A verify.md written at a commit
  # that has since moved is exactly the failure the merge guard's sha rule
  # exists to catch, and leaving it on disk lets --close pick it up. So
  # preparing clears them, out loud.
  STALE=0
  for f in "$VERIFY_JSON" "$VERIFY_MD" "$REVIEW_MD"; do
    [ -e "$f" ] && { rm -f "$f"; STALE=1; }
  done
  rm -rf "$EVIDENCE" 2>/dev/null
  mkdir -p "$EVIDENCE" 2>/dev/null

  say "Ready to ship — $(loopable_safe "$(field '.item.title')")"
  say "  item      $ITEM"
  say "  session   $SESSION"
  say "  branch    $BRANCH  (pushed, tree clean)"
  say "  HEAD      $HEAD_SHA"
  say "  brief_rev $(field '.item.brief_rev')"
  [ "$STALE" = 1 ] && say "  (cleared the reports from a previous run — they described another commit)"
  say

  ASK=$(field '.item.ask')
  [ -n "$ASK" ] && { say "The ask"; say "$ASK"; say; }

  say "Acceptance criteria — every one of these is accounted for in the close"
  CRIT=$(printf '%s' "$PACK" |
    jq -r '.criteria[]? | "  · [" + (.verify // "manual") + "] " + .text' 2>/dev/null)
  say "${CRIT:-  · none written yet — a close cannot account for nothing, and will be refused}"
  say

  ENV=$(printf '%s' "$PACK" | jq -r '.environments[]? | "  · " + .kind + "  " + (.base_url // "")' 2>/dev/null)
  if [ -n "$ENV" ]; then
    say "Environments — where a verifier may point"
    say "$ENV"
  else
    say "Environments — none registered. A browser criterion cannot be verified against"
    say "nothing: the verdict is not_run, with that as the reason."
  fi
  say

  say "Where the reports go"
  say "  $VERIFY_JSON   the verifier's verdict, machine-read by --close"
  say "  $VERIFY_MD     the same thing for a person, attached to the session"
  say "  $REVIEW_MD     the reviewer's findings, attached to the session"
  say "  $EVIDENCE/     screenshots, attached and named in the close contract"
  say
  say "verify.json, exactly:"
  say '  {"verdict": "pass | fail | not_run",'
  say '   "reason": "one sentence — required unless the verdict is pass",'
  say '   "environment": "the base url that was driven, or none",'
  say '   "criteria": [{"text": "<the criterion, verbatim>",'
  say '                 "verify": "browser | http | eval | manual",'
  say '                 "status": "met | not_met | skipped | after_merge",'
  say '                 "evidence": "what was done and what was seen",'
  say '                 "implemented_at": "a path, a route, a test name",'
  say '                 "check": "for after_merge: what runs after the merge, and what it must show",'
  say '                 "screenshot": "an absolute path under evidence/, for browser ones"}]}'
  say
  say "Every criterion above must appear, matched by its text. A close cannot leave"
  say "one open: not_met is recorded as skipped, which is how the register says"
  say "\"a person decided this one is not met\" and keeps it visible. after_merge"
  say "is a pass's alone: it is recorded with its check, and on any other verdict"
  say "it is recorded as skipped, saying the check was owed after a merge."
  say
  say "Now run the verifier and the reviewer, then: ship.sh --close"
  exit 0
fi

# ================================================================ --close ==
[ -r "$VERIFY_JSON" ] || die \
  "There is no verifier report at $VERIFY_JSON, so there is nothing to close with.

The verifier writes it. Run /loopable:ship from the top: it prepares, dispatches the
verifier and the reviewer, and only then closes. A close invented without a verifier
is the one thing the close contract exists to make impossible."
[ -r "$REVIEW_MD" ] || die \
  "There is no reviewer report at $REVIEW_MD. Both hands report, or neither does —
run the reviewer, then /loopable:ship --close."
jq -e . "$VERIFY_JSON" >/dev/null 2>&1 || die \
  "$VERIFY_JSON is not valid JSON. Rewrite it in the shape ship.sh --prepare printed."

VERDICT=$(jq -r '.verdict // empty' "$VERIFY_JSON")
REASON=$(jq -r '.reason // ""' "$VERIFY_JSON")
case "$VERDICT" in
  pass|fail|not_run) ;;
  *) die "The verifier's verdict is '$(loopable_safe "$VERDICT")'. It is one of pass, fail, not_run." ;;
esac
[ "$VERDICT" = pass ] || [ -n "$REASON" ] ||
  die "A verdict of $VERDICT needs a sentence saying why, in \`reason\`."

# ---------------------------------------------------- the criteria, by id --
#
# THE REPORT NAMES CRITERIA BY TEXT AND THE CONTRACT WANTS IDS. The pack a
# verifier reads carries no ids at all (that is pack.mjs's rule — titles, not
# uuids), so the mapping happens here, once, against the item's own brief.
#
# MATCHED ON THE WORDS, not on order or position: a report that reorders its
# rows is still a report, and a criterion that was edited between prepare and
# close should fail loudly rather than bind to whatever sat in that slot.
ITEM_JSON=$(api GET "/agent/projects/$PROJECT/items/$ITEM") || die \
  "$(unanswered "$ITEM" "$(api_message "$ITEM_JSON")"). Nothing has been closed."
BRIEF_REV=$(printf '%s' "$ITEM_JSON" | jq -r '.brief.brief_rev // 0')
KNOWN=$(printf '%s' "$ITEM_JSON" | jq -c '.brief.criteria // []')
[ "$(printf '%s' "$KNOWN" | jq 'length')" != 0 ] || die \
  "This item has no acceptance criteria, so a complete close has nothing to account
for and the API will refuse it. Write the brief first."

# One jq pass: normalise both sides to comparable words, join, and report what
# did not match. Shell looping over criteria would be the same logic spread
# over two languages.
MAPPED=$(jq -n \
  --argjson known "$KNOWN" \
  --slurpfile report "$VERIFY_JSON" '
  def norm: (. // "") | ascii_downcase | gsub("[^a-z0-9]+"; " ") | gsub("^ | $"; "");
  ($report[0].criteria // []) as $r
  | [ $known[] as $k
      | ($r | map(select((.text | norm) == ($k.text | norm))) | first) as $m
      | { id: $k.id, text: $k.text, verify: ($k.verify // "manual"), match: $m } ]
  | { rows: ., missing: [ .[] | select(.match == null) | .text ] }') ||
  die "Could not read the criteria out of $VERIFY_JSON."

MISSING=$(printf '%s' "$MAPPED" | jq -r '.missing[]?')
if [ -n "$MISSING" ]; then
  say "The verifier's report does not account for every acceptance criterion, and a" >&2
  say "close cannot leave one open. Missing:" >&2
  while IFS= read -r m; do [ -n "$m" ] && say "  · $(loopable_safe "$m")" >&2; done <<EOF
$MISSING
EOF
  die "
Run the verifier again over the whole brief. Nothing has been closed."
fi

# not_met BECOMES skipped, AND SAYS SO. `met`, `skipped`, `after_merge` and
# `not_run` are the endings a close may write (CRITERION_ENDINGS in
# api/lib/sessions.mjs); this close sends the first three, because not_run is
# the close after the merge's alone (576), sent by the driver —
# `open` is absent because a complete close whose criterion is still open
# contradicts itself. So a criterion the verifier could not get to met is
# recorded as the decision it is, with the words "not met" carried into
# implemented_at where a person reading the register will see them.
#
# after_merge STAYS after_merge ON A PASS (365): a criterion only the deploy
# can show, recorded with the CHECK that will run after the merge in
# implemented_at — which is where the driver reads what to run, and where a
# person reads what is owed. The API takes it from a pass alone (a close that
# is not merged owes nothing after a merge), so on any other verdict it is the
# decision skipped, saying the check was owed — never a refusal of the close.
CRITERIA=$(printf '%s' "$MAPPED" | jq -c --arg verdict "$VERDICT" '[
  .rows[] |
  (.match.status // "skipped") as $s |
  (.match.implemented_at // .match.evidence // "no note") as $where |
  ((.match.check // "") | if . == "" then $where else . end) as $check |
  { id: .id,
    implemented_at: (
      if $s == "met" then $where
      elif $s == "after_merge" and $verdict == "pass" then $check
      elif $s == "after_merge" then "not checked — owed after the merge: " + $check
      else "not met — " + $where end),
    status: (
      if $s == "met" then "met"
      elif $s == "after_merge" and $verdict == "pass" then "after_merge"
      else "skipped" end) }]')

# --------------------------------------------------------- the cost, if any --
#
# ZERO IS AN HONEST ANSWER and the contract says so in its own words ("zero if
# it spent none"). Nothing in the plugin accumulates a token count today —
# S2.2's hooks post activities and never read a usage number, because no hook
# is given one — so unless something has written a `cost` file into the state
# directory, this is zeros, deliberately, rather than a guess.
COST='{"tokens":0,"usd":0}'
if [ -r "$STATE/cost" ] && jq -e '.tokens and .usd' "$STATE/cost" >/dev/null 2>&1; then
  COST=$(jq -c '{tokens: (.tokens|floor), usd: .usd}' "$STATE/cost")
fi

# ----------------------------------------------------------- attachments --
#
# THE ORDER IS REQUEST, PUT, CONFIRM, and it is the API's order rather than a
# convenience: the pending row is a promise, the presigned POST carries the
# policy that caps the size and pins the content type, and only HeadObject
# turns the row into a fact. Skipping the confirm leaves a row nothing can
# use — the close contract only accepts attachments whose status is 'stored'.
SHOTS='[]'
upload() { # upload <path> <content-type> -> the attachment id, or nothing
  local path=$1 type=$2 name req id fields url rc
  [ -r "$path" ] || return 1
  name=$(basename "$path")
  req=$(api POST "/agent/projects/$PROJECT/sessions/$SESSION/attachments" \
    "$(jq -nc --arg f "$name" --arg t "$type" '{filename: $f, content_type: $t}')") || {
      say "  ! $name — the upload was refused: $(api_message "$req")" >&2; return 1; }
  id=$(printf '%s' "$req" | jq -r '.attachment_id // empty')
  url=$(printf '%s' "$req" | jq -r '.upload.url // empty')
  [ -n "$id" ] && [ -n "$url" ] || { say "  ! $name — no presigned upload came back" >&2; return 1; }

  # The signed POST: every field of the policy, then the file LAST. S3 reads
  # the fields in order and ignores anything after the file part.
  local -a form=()
  while IFS=$'\t' read -r k v; do
    [ -n "$k" ] && form+=(-F "$k=$v")
  done <<EOF
$(printf '%s' "$req" | jq -r '.upload.fields // {} | to_entries[] | [.key, .value] | @tsv')
EOF
  form+=(-F "file=@$path;type=$type")
  curl -sS --max-time "$LOOPABLE_MAX_TIME" -o /dev/null -f ${form[@]+"${form[@]}"} "$url" 2>/dev/null || {
    say "  ! $name — the bytes did not reach the bucket" >&2; return 1; }

  local conf
  conf=$(api POST "/agent/projects/$PROJECT/sessions/$SESSION/attachments/$id/confirm" '{}') || {
    say "  ! $name — the upload was not confirmed: $(api_message "$conf")" >&2; return 1; }
  printf '%s' "$id"
}

say "Attaching what this run produced to session $SESSION"
for pair in "$VERIFY_MD:text/markdown" "$REVIEW_MD:text/markdown"; do
  f=${pair%:*}; t=${pair##*:}
  [ -r "$f" ] || continue
  if id=$(upload "$f" "$t"); then say "  · $(basename "$f")  $id"; fi
done

# Screenshots: whatever the report points at, deduplicated, images only. The
# contract calls these `screenshot_ids` and the database checks the content
# type, so a PDF named a screenshot is refused there — it is refused here
# first, by name, where the message can be about the file.
while IFS= read -r shot; do
  [ -n "$shot" ] || continue
  case "$shot" in /*) ;; *) shot="$WORKTREE/$shot" ;; esac
  [ -r "$shot" ] || { say "  ! $(basename "$shot") — named in the report, not on disk" >&2; continue; }
  case "$shot" in
    *.png) t=image/png ;; *.jpg|*.jpeg) t=image/jpeg ;;
    *.gif) t=image/gif ;; *.webp) t=image/webp ;;
    *) say "  ! $(basename "$shot") — a screenshot is an image; this is not one" >&2; continue ;;
  esac
  if id=$(upload "$shot" "$t"); then
    say "  · $(basename "$shot")  $id"
    SHOTS=$(printf '%s' "$SHOTS" | jq -c --arg i "$id" '. + [$i]')
  fi
done <<EOF
$(jq -r '[.criteria[]?.screenshot // empty] | unique | .[]' "$VERIFY_JSON")
EOF
say

# ---------------------------------------- the pull request, BEFORE the close --
#
# THE ORDER USED TO BE THE OTHER WAY ROUND, and the header above still carries
# the edge it had: a `gh pr create` that failed after the close left an item in
# `in_review` with a session claiming work nobody could review. Since the close
# contract takes a `pr_url` (20260909130000), the order that records the link
# is the order that also removes that edge — open the pull request, then close
# WITH it. A closed session is never updated again, so this is the only moment
# the link can be written, and the script has to be arranged around that rather
# than the schema arranged around the script.
#
# NOTHING HERE IS FATAL. If gh is missing, or `pr create` fails, the session
# still closes — with no url, which is exactly what "this close named none"
# means — because a verified run whose report is on the record is worth more
# than a tidy failure. What the script does then is say so and exit non-zero
# at the end.
PR_URL=""
PR_TROUBLE=""
if ! command -v gh >/dev/null 2>&1; then
  PR_TROUBLE="gh is not on PATH, so the pull request cannot be opened from here."
fi

# The item, as a person reads it. The leading code — "S2.5 · " — is dropped:
# the short ref is already in the body and a title saying it twice is noise.
TITLE_RAW=$(printf '%s' "$ITEM_JSON" | jq -r '.item.title // ""')
KIND=$(printf '%s' "$ITEM_JSON" | jq -r '.item.kind // "story"')
REF=$(printf '%s' "$ITEM_JSON" | jq -r '.item.ref // empty')
ASK=$(printf '%s' "$ITEM_JSON" | jq -r '.item.ask // ""')
TITLE_TEXT=$(printf '%s' "$TITLE_RAW" | sed -E 's|^[[:space:]]*[A-Za-z]?[0-9]+(\.[0-9]+)*[[:space:]]*[^A-Za-z0-9]*||')
[ -n "$TITLE_TEXT" ] || TITLE_TEXT="$TITLE_RAW"
case "$KIND" in bug) TYPE=fix ;; *) TYPE=feat ;; esac
# The scope is the tracked path's own name when there is exactly one — which
# is what `.loopable.yaml` already says this repository cares about
# (`apps/loopable` → `loopable`). Two tracked paths, or none, and the title
# carries no scope rather than a guessed one.
SCOPE=$(loopable_paths | awk 'NR==1{p=$0} END{if (NR==1) {sub(/.*\//, "", p); print p}}')
# TITLES OFF GITHUB (1305): the ref stands where the title would, and nothing
# below that is written to GitHub takes text from the item or from a report,
# since a criterion, a reason or a piece of evidence can repeat the title.
TITLES_OFF=""
if loopable_titles_off; then
  TITLES_OFF=1
  TITLE_TEXT=${REF:-$(printf '%s' "$ITEM" | cut -c1-8)}
  ASK=""
fi
if [ -n "$SCOPE" ]; then PR_TITLE="$TYPE($SCOPE): $TITLE_TEXT"; else PR_TITLE="$TYPE: $TITLE_TEXT"; fi

# THE VERIFICATION AND THE REVIEW, as a person reads them, in ONE copy: they
# land in a comment on the pull request — the one the builder already opened
# (362), or the one this script opens when there is none — and never in a
# body. A body is written once and outlives the run: a pull request this script
# opened on a `fail` kept round 1's "Not verified" banner and unticked
# checklist after a later pass (369), because a re-ship only comments. So the
# body says where the verification is, and the newest comment is what it is.
#
# WHAT THE MERGE GUARD WILL DO WITH IT (363): it refuses a head whose close says
# `fail`, and lets anything else through with a warning and a `guard_allowed`
# record — so the banner says which of the two this pull request is.
if [ "$VERDICT" = fail ]; then
  GUARD_SAYS='The merge guard refuses a merge at this HEAD while its close says `fail`: fix it, push, and ship again.'
else
  GUARD_SAYS='The merge guard lets this through with a warning and a `guard_allowed` record on the item'"'"'s session: merging a head nobody verified is the call of whoever merges it.'
fi
not_verified() {
  local why=" — $REASON"
  [ -n "$TITLES_OFF" ] && why=""
  if [ "$VERDICT" != pass ]; then
    printf '> **Not verified.** The verifier says `%s`%s\n>\n> %s\n\n' \
      "$VERDICT" "$why" "$GUARD_SAYS"
  fi
}
# The same comment with titles off (1305): numbers, fixed words and the session,
# and no free text. The words themselves are in the session's attachments.
findings_without_text() {
  local word
  printf '## Acceptance criteria\n\n'
  printf '%s' "$MAPPED" | jq -r '.rows | to_entries[] |
    (.value.match.status // "skipped") as $s |
    (if ["met", "not_met", "skipped", "after_merge"] | index($s) then $s else "skipped" end) as $s |
    "- [" + (if $s == "met" then "x" else " " end) + "] criterion " + (.key + 1 | tostring) +
    " — " + $s'
  printf '\n## Verification\n\nVerdict `%s`\n' "$VERDICT"
  printf '\nThis repository keeps titles off GitHub, so the criteria, the reasons and the evidence are not repeated here. The reports are attached to Loopable session `%s`.\n' "$SESSION"
  printf '\n## Reviewer\n\n'
  word=$(grep -iE '^[[:space:]]*(verdict:[[:space:]]*)?(ship|hold)[[:space:]]+—' "$REVIEW_MD" | tail -1 |
    sed -E 's|^[[:space:]]*([Vv][Ee][Rr][Dd][Ii][Cc][Tt]:[[:space:]]*)?||' | awk '{print tolower($1)}')
  if [ -n "$word" ]; then printf 'Verdict: %s\n' "$word"; fi
}
findings() {
  if [ -n "$TITLES_OFF" ]; then findings_without_text; return; fi
  printf '## Acceptance criteria\n\n'
  printf '%s' "$MAPPED" | jq -r '.rows[] |
    "- [" + (if (.match.status // "skipped") == "met" then "x" else " " end) + "] " +
    .text + " — " + (.match.status // "skipped") + " (" + .verify + ")" +
    (if (.match.evidence // "") != "" then "\n      " + .match.evidence else "" end) +
    (if (.match.status // "") == "after_merge" and (.match.check // "") != ""
     then "\n      checked after the merge: " + .match.check else "" end)'
  printf '\n## Verification\n\n'
  printf 'Verdict `%s`' "$VERDICT"
  [ -n "$REASON" ] && printf ' — %s' "$REASON"
  printf '\n\nThe verifier'"'"'s and reviewer'"'"'s reports are attached to Loopable session `%s`, with the screenshots they cite.\n' "$SESSION"
  printf '\n## Reviewer\n\n'
  # The reviewer's own last word, which is a line in its report. Grepped
  # rather than parsed: the report is for people, and only this one line has
  # to be machine-readable.
  grep -iE '^[[:space:]]*(verdict:[[:space:]]*)?(ship|hold)[[:space:]]+—' "$REVIEW_MD" | tail -1 |
    sed -E 's|^[[:space:]]*([Vv][Ee][Rr][Dd][Ii][Cc][Tt]:[[:space:]]*)?||' | awk 'NF {print "Verdict: " $0}'
}

BODY="$STATE/pr-body.md"
{
  [ -n "$ASK" ] && printf '%s\n\n' "$ASK"
  printf 'The verification and the review are in the newest comment from `/loopable:ship`, which names the commit it is about.\n\n'
  printf 'Loopable: %s\n' "${REF:-$ITEM}"
  [ -n "$TRAILER" ] && printf '\n%s\n' "$TRAILER"
} > "$BODY"

# THE COMMENT NAMES ITS COMMIT and not its item. A pull request outlives a run —
# a fix round pushes and ships again, and leaves a second comment — so each one
# says which HEAD it is about; the item is named once, in the body, which is
# where the merge guard reads it.
COMMENT="$STATE/pr-comment.md"
{
  printf 'Verification and review at `%s`, from `/loopable:ship`.\n\n' "$SHORT"
  not_verified
  findings
  [ -n "$TRAILER" ] && printf '\n%s\n' "$TRAILER"
} > "$COMMENT"

# Both are built whether or not gh is here — they are what a person finishing
# the pull request by hand pastes, and each is named in the refusal about it.
#
# A PULL REQUEST THAT EXISTS IS THE BUILDER'S (362). It opened it as a draft on
# its first push, so CI has been running while the verifier worked, and its
# title and body — its own summary and `Loopable: <ref>` — are not this
# script's to rewrite. An edit is a second writer of the body the merge guard
# reads, and in a repository whose workflows listen for `edited` it restarts CI
# as well. So the run ADDS to it: one comment carrying the verification and the
# review, then — on a pass alone — `gh pr ready`. Neither is fatal; what failed is said, with the
# command that finishes it, and the run exits non-zero at the end.
#
# ONLY AN OPEN ONE IS THE BUILDER'S (370). `gh pr view` on a branch answers
# with any pull request the branch ever was, merged or closed included — and a
# builder pushing again on a merged branch's name made --close replace the
# description of the merged #85 and close with its url. So the lookup asks for
# this branch's OPEN pull requests by name; with none, the run opens one, and
# the close records that url.
#
# AND ONLY ONE FROM THIS REPOSITORY, AT THIS HEAD. `--head` matches a branch
# NAME, and a fork's branch can carry the same one: its open pull request would
# be commented on, readied and recorded as this close's. So the list is
# filtered to `isCrossRepository` false and `headRefOid` equal to the HEAD this
# close verified; anything else is not this branch's, and one is opened.
PR_UNFINISHED=""
if [ -z "$PR_TROUBLE" ]; then
  PR_URL=$(gh pr list --head "$BRANCH" --state open --json url,isCrossRepository,headRefOid 2>/dev/null |
    jq -r --arg h "$HEAD_SHA" \
      '[.[] | select(.isCrossRepository == false and ((.headRefOid // "") | ascii_downcase) == $h)][0].url // empty' \
      2>/dev/null) || PR_URL=""
  # WITH NONE, ONE IS OPENED — AS A DRAFT, and then finished exactly as the
  # builder's is (369): its body says where the verification is, the comment
  # below carries it, and only a pass takes it out of draft.
  if [ -z "$PR_URL" ]; then
    # The exit code is what decides, so the output goes to a file rather than
    # through a pipe — `| tail -1` would report tail's success as gh's.
    if gh pr create --draft --title "$PR_TITLE" --body-file "$BODY" > "$STATE/pr-out" 2>&1; then
      PR_URL=$(grep -oE 'https://[^[:space:]]+' "$STATE/pr-out" | tail -1)
      say "Opened ${PR_URL:-the pull request} as a draft"
      # A DRAFT NOBODY CAN NAME is a draft nobody finishes: with no url the
      # comment cannot be posted, and on a pass neither can the ready — so the
      # hand-finish names both, the second only when the verdict earns it.
      if [ -z "$PR_URL" ]; then
        PR_UNFINISHED="gh pr create printed no url, so the verification could not be posted on it.

Post it by hand:  gh pr comment <url> --body-file $COMMENT"
        if [ "$VERDICT" = pass ]; then
          PR_UNFINISHED="$PR_UNFINISHED
Then mark it:     gh pr ready <url>"
        fi
        say "$PR_UNFINISHED" >&2
      fi
    else
      PR_TROUBLE="gh pr create failed:

$(cat "$STATE/pr-out")"
    fi
  fi
  if [ -n "$PR_URL" ]; then
    if gh pr comment "$PR_URL" --body-file "$COMMENT" > "$STATE/pr-out" 2>&1; then
      say "Commented on $PR_URL with the verification and the review"
    else
      PR_UNFINISHED="The comment carrying the verification and the review was refused:

$(cat "$STATE/pr-out")

Post it by hand:  gh pr comment $PR_URL --body-file $COMMENT"
      say "$PR_UNFINISHED" >&2
    fi
    # ONLY A PASS IS READY FOR REVIEW (369). A draft is the pull request saying
    # "not this head", and a `fail` or a `not_run` is the verifier saying the
    # same thing — so on either the draft stays a draft, and the comment's
    # banner says why. `gh pr ready` used to run on every verdict.
    #
    # AND A PASS IS READY ONLY WHEN ITS HEAD MERGES INTO MAIN AS IT STANDS (600).
    # Items that run one after another each touch the same file; when the first
    # merges, the second no longer merges cleanly, and a ready mark on it reads
    # as "review me" while GitHub shows a conflict. The rule is "conflicts with
    # main", not "is behind main": a head is behind main most of the time and
    # still merges. The check is local — fetch main, then a merge that writes
    # no ref and touches no tree — because GitHub's mergeable field reads
    # UNKNOWN for seconds after a push. A check that cannot run leaves a draft
    # and says so; the close and its verdict are never touched by it.
    MAIN_STATE=""
    if [ "$VERDICT" = pass ]; then
      MAIN_BRANCH=$(git -C "$WORKTREE" symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null)
      MAIN_BRANCH=${MAIN_BRANCH#origin/}
      MAIN_BRANCH=${MAIN_BRANCH:-main}
      # `timeout` is GNU coreutils: stock macOS has none, so it bounds the
      # fetch only where it exists and the fetch runs unbounded elsewhere.
      FETCH_BOUND=""
      command -v timeout >/dev/null 2>&1 && FETCH_BOUND="timeout 60"
      if $FETCH_BOUND git -C "$WORKTREE" fetch --quiet origin "$MAIN_BRANCH" > "$STATE/main-out" 2>&1; then
        MAIN_SHA=$(git -C "$WORKTREE" rev-parse --verify --quiet FETCH_HEAD 2>/dev/null)
        # No --quiet (625): git 2.43 knows --write-tree and not --quiet, and a
        # git older than 2.38 knows neither. The exit status is the answer, the
        # output is discarded into main-out: 0 clean, 1 conflict, anything else
        # (usage, a bad option) is a check that could not run here.
        git -C "$WORKTREE" merge-tree --write-tree "$MAIN_SHA" "$HEAD_SHA" > "$STATE/main-out" 2>&1
        case $? in
          0) MAIN_STATE=clean ;;
          1) MAIN_STATE=conflict ;;
          *)
            # THE FALLBACKS (625), before "could not be checked": main already
            # inside the head merges trivially; else GitHub's own answer, which
            # reads UNKNOWN for seconds after a push and so only decides when
            # it says MERGEABLE or CONFLICTING.
            MAIN_STATE=unknown
            if git -C "$WORKTREE" merge-base --is-ancestor "$MAIN_SHA" "$HEAD_SHA" >/dev/null 2>&1; then
              MAIN_STATE=clean
            else
              case $(gh pr view "$PR_URL" --json mergeable --jq .mergeable 2>/dev/null) in
                MERGEABLE) MAIN_STATE=clean ;;
                CONFLICTING) MAIN_STATE=conflict ;;
              esac
            fi ;;
        esac
      else
        MAIN_STATE=unknown
      fi
    fi
    if [ "$VERDICT" != pass ]; then
      say "Did not mark $PR_URL ready for review: the verdict is $VERDICT, and only a pass does"
    elif [ "$MAIN_STATE" = conflict ]; then
      NOT_READY="$PR_URL stays a draft: its head conflicts with $MAIN_BRANCH as it stands.

Bring $MAIN_BRANCH into the branch, resolve it, push, and ship again.
Then it can be marked:  gh pr ready $PR_URL"
      say "$NOT_READY" >&2
      PR_UNFINISHED="${PR_UNFINISHED:+$PR_UNFINISHED

}$NOT_READY"
    elif [ "$MAIN_STATE" = unknown ]; then
      NOT_READY="$PR_URL stays a draft: whether its head conflicts with $MAIN_BRANCH could not be checked:

$(cat "$STATE/main-out")

Mark it by hand once you have looked:  gh pr ready $PR_URL"
      say "$NOT_READY" >&2
      PR_UNFINISHED="${PR_UNFINISHED:+$PR_UNFINISHED

}$NOT_READY"
    elif gh pr ready "$PR_URL" > "$STATE/pr-out" 2>&1; then
      say "Marked $PR_URL ready for review"
    else
      NOT_READY="$PR_URL could not be marked ready for review:

$(cat "$STATE/pr-out")

Mark it by hand:  gh pr ready $PR_URL"
      say "$NOT_READY" >&2
      PR_UNFINISHED="${PR_UNFINISHED:+$PR_UNFINISHED

}$NOT_READY"
    fi
  fi
fi
if [ -n "$PR_TROUBLE" ]; then
  say "$PR_TROUBLE" >&2
  say "Closing anyway, with no pull request url: the run is verified and the reports" >&2
  say "belong on the record. Open the PR by hand with \`Loopable: ${REF:-$ITEM}\` in its" >&2
  say "body — the close cannot be given the link afterwards, and nothing pretends it can." >&2
  say "The body is written for you at $BODY, and the verification for its comment" >&2
  say "at $COMMENT." >&2
fi
say

# ---------------------------------------------------------- the contract --
SUMMARY="verifier $VERDICT at $SHORT"
[ -n "$REASON" ] && SUMMARY="$SUMMARY — $REASON"
# pr_url is OMITTED, not sent empty, when there is no pull request: the API
# takes an absent field as "this close named none" and a malformed one as a
# 422, and an empty string is neither of those things to look at.
PAYLOAD=$(jq -nc \
  --argjson rev "${BRIEF_REV:-0}" --arg sha "$HEAD_SHA" \
  --arg v "$VERDICT" --arg r "$REASON" --arg s "$SUMMARY" --arg pr "$PR_URL" \
  --argjson c "$CRITERIA" --argjson shots "$SHOTS" --argjson cost "$COST" \
  '{state: "complete", summary: $s, brief_rev: $rev, head_sha: $sha,
    verdict: $v, verdict_reason: $r, criteria: $c,
    screenshot_ids: $shots, cost: $cost}
   + (if $pr == "" then {} else {pr_url: $pr} end)')

CLOSED=1
OUT=$(api POST "/agent/projects/$PROJECT/sessions/$SESSION/close" "$PAYLOAD") || CLOSED=0
if [ "$CLOSED" = 1 ]; then
  say "Closed session $SESSION at $SHORT — verdict $VERDICT${PR_URL:+, at $PR_URL}."
  # THE CLOSE IS THE REPORT. api/lib/sessions.mjs moves the item to in_review
  # in the same statement, through the transitions table. A report_progress
  # afterwards would be a second write saying what the first one already said,
  # and the day they disagree the item is the one that is wrong.
  say "The item moved to in_review with it — no separate progress report is needed."
else
  say "The close was refused: $(api_message "$OUT")" >&2
  case "$(api_code)" in
    404) say "That session is not open — it was closed already, or belongs to another project." >&2 ;;
  esac
  say "The pull request is open and the reports are attached, so the work is visible." >&2
  say "Fix the refusal above and run /loopable:ship again — the second run finds the" >&2
  say "same pull request and closes with it." >&2
fi
say

# ------------------------------------------------- the reports, as messages --
#
# THE HAND-OFF IS A MESSAGE LOOPABLE HOLDS (436): the verify report and the
# review report this script already gathered are posted on the item's thread,
# to the driver, naming the round and the head they are about, so a person
# reads them from Loopable and not from a machine's files. The files, the
# attachments and the pull request comment stay — nothing reads the message
# instead of them yet.
#
# A FAILURE TO POST IS PRINTED AND NEVER FAILS THE SHIP: the close above is the
# record that matters, and a backlog that cannot take a message right now must
# not turn a verified run into a red one. The round is the rounds already
# copied under the state directory, plus this one.
ROUND=$(find "$STATE/rounds" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l | tr -d ' ')
ROUND=$(( ${ROUND:-0} + 1 ))
post_message() { # post_message <type> <from_role> <fields json> <text file>
  local payload out text=""
  [ -r "$4" ] && text=$(head -c 100000 "$4")
  payload=$(jq -nc --arg t "$1" --arg fr "$2" --arg item "$ITEM" --arg head "$HEAD_SHA" \
    --argjson round "$ROUND" --argjson fields "$3" --arg text "$text" --arg s "$SESSION" \
    '{type: $t, from_role: $fr, to_role: "driver", item_id: $item, round: $round,
      head_sha: $head, from_session_id: $s, fields: $fields, text: $text}') || {
      say "  ! the $1 message could not be built — not sent" >&2; return 0; }
  out=$(api POST "/agent/projects/$PROJECT/messages" "$payload") || {
    say "  ! the $1 message was not posted ($(api_message "$out")) — the ship goes on" >&2; return 0; }
  say "  · $1 posted on the item's thread, round $ROUND"
}
say "Posting the reports as messages on $ITEM"
post_message verify_report verifier \
  "$(jq -nc --arg v "$VERDICT" --arg r "$REASON" --argjson c "$CRITERIA" \
     '{verdict: $v, reason: $r, criteria: $c}')" "$VERIFY_MD"
REVIEW_VERDICT=$(grep -iE '^[[:space:]]*(verdict:[[:space:]]*)?(ship|hold)[[:space:]]+—' "$REVIEW_MD" 2>/dev/null | tail -1 |
  sed -E 's|^[[:space:]]*([Vv][Ee][Rr][Dd][Ii][Cc][Tt]:[[:space:]]*)?||')
# The findings by severity: each "- [blocking|should|nit] <where>: ..." line of
# the report, grouped under its tag, so a person and the driver read them as
# data and not from the prose.
FINDINGS=$(sed -nE 's/^[[:space:]]*-[[:space:]]*\[(blocking|should|nit)\][[:space:]]*(.*)$/\1\t\2/p' "$REVIEW_MD" 2>/dev/null |
  jq -Rsc '{blocking: [], should: [], nit: []} as $z
    | reduce (split("\n")[] | select(length > 0) | split("\t")) as $r ($z; .[$r[0]] += [$r[1]])')
[ -n "$FINDINGS" ] || FINDINGS='{"blocking":[],"should":[],"nit":[]}'
post_message review_report reviewer \
  "$(jq -nc --arg v "$REVIEW_VERDICT" --argjson f "$FINDINGS" '{verdict: $v, findings: $f}')" "$REVIEW_MD"
say


if [ "$VERDICT" != pass ]; then
  say "The verdict is $VERDICT, so this is not mergeable yet: $REASON"
  say "Fix what the report names, commit, push, and run /loopable:ship again — the"
  say "close is bound to a commit, and a branch that moved after it was checked is a"
  say "branch nobody checked."
  exit 1
fi
if [ -n "$PR_TROUBLE" ]; then
  say "The session is closed and verified, but no pull request was opened from here."
  exit 1
fi
if [ -n "$PR_UNFINISHED" ]; then
  say "${PR_URL:-The pull request} is not finished: the command above does what this run could not."
  exit 1
fi
say "Shipped. A person reviews the diff and the verdict, and merges."
exit 0
