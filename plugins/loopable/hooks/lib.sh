#!/usr/bin/env bash
# Shared by every Loopable hook: how to reach the backlog, and when not to try.
#
# EVERY FAILURE HERE IS A PASS, with no exception. guard-merge.sh was one —
# it refused what it could not verify — until 363 made it refuse only a failed
# or a moved head and let the rest through out loud. The helpers below report
# failure honestly (a non-zero return, not an empty answer that reads like
# "no"), and each CALLER decides what silence means for it: the merge guard
# says it on stderr, the reporting hooks say nothing.
#
# A hook that blocks real work because Aurora was
# asleep, or because somebody has no token, is worse than no hook at all — the
# person it blocks cannot easily override it, and the first thing they will do
# is switch it off. So the guard only ever speaks up on a CONFIDENT negative:
# the backlog answered, and the answer was no.
set -uo pipefail

LOOPABLE_API="${LOOPABLE_API_URL:-https://api.loopable.ai}"

# The same file the MCP server reads. One secret, one place — see
# mcp/lib/token.mjs.
loopable_token() {
  if [ -n "${LOOPABLE_TOKEN:-}" ]; then printf '%s' "$LOOPABLE_TOKEN"; return; fi
  local f="${LOOPABLE_TOKEN_FILE:-$HOME/.config/loopable/token}"
  [ -r "$f" ] && tr -d '[:space:]' < "$f"
}

# A short timeout on purpose. This runs in front of a person waiting to merge,
# and the budget for being helpful is a couple of seconds.
#
# A COMMAND IS NOT A HOOK, and `LOOPABLE_MAX_TIME` is where the difference is
# said. A hook that waits eight seconds on a sleeping Aurora has spent
# somebody's session on its own bookkeeping, so it gives up early and silently;
# `bin/start.sh` was ASKED for the backlog and has nothing to do without it, so
# it waits longer and reports what went wrong. Four seconds stays the default,
# and every hook keeps the budget it was written with. `bin/start.sh` and
# `bin/ship.sh` set 30 BEFORE sourcing this file, so this line only supplies
# the hooks' 4; an explicit LOOPABLE_MAX_TIME wins everywhere.
LOOPABLE_MAX_TIME="${LOOPABLE_MAX_TIME:-4}"

loopable_get() { # loopable_get <path> -> body on stdout, non-zero if unreachable
  local token; token=$(loopable_token) || return 1
  [ -n "$token" ] || return 1
  curl -fsS --max-time "$LOOPABLE_MAX_TIME" \
    -H "Authorization: Bearer $token" "$LOOPABLE_API$1" 2>/dev/null
}

# The write half. Same discipline, same silence: curl's own diagnostics go to
# /dev/null because a hook that prints to stderr has printed into somebody's
# session, and "the backlog was asleep" is not news a session needs.
loopable_post() { # loopable_post <path> <json body> -> body on stdout, non-zero
  local token; token=$(loopable_token) || return 1
  [ -n "$token" ] || return 1
  curl -fsS --max-time "$LOOPABLE_MAX_TIME" -X POST \
    -H "Authorization: Bearer $token" -H 'Content-Type: application/json' \
    --data-binary "$2" "$LOOPABLE_API$1" 2>/dev/null
}

# The write half that KEEPS A REFUSAL.
#
# `loopable_post` above uses `curl -f`, which throws the body away along with
# the status — right for a hook that has nothing to say about a failure, and
# wrong for the ONE refusal a hook can act on: the 409 from opening a session
# on an item somebody already has open (T1.12). That answer NAMES the session
# to resume, in fields rather than in a sentence, and a caller that never sees
# the body cannot resume anything.
#
# Body first, status on the LAST line — `bin/ship.sh`'s arrangement, so there
# is one shape of "the answer, and what it was". Still silent, still short: an
# unreachable API is a non-zero return and nothing printed.
loopable_post_reply() { # loopable_post_reply <path> <json body> -> <body>\n<status>
  local token; token=$(loopable_token) || return 1
  [ -n "$token" ] || return 1
  curl -sS --max-time "$LOOPABLE_MAX_TIME" -X POST -w '\n%{http_code}' \
    -H "Authorization: Bearer $token" -H 'Content-Type: application/json' \
    --data-binary "$2" "$LOOPABLE_API$1" 2>/dev/null
}

# The third verb, because reporting progress is a PATCH and nothing else here
# needed one: `report_progress` in the MCP is `PATCH /items/{id}` with a status
# and a note, and bin/start.sh takes that same edge when it claims an item.
loopable_patch() { # loopable_patch <path> <json body> -> body on stdout, non-zero
  local token; token=$(loopable_token) || return 1
  [ -n "$token" ] || return 1
  curl -fsS --max-time "$LOOPABLE_MAX_TIME" -X PATCH \
    -H "Authorization: Bearer $token" -H 'Content-Type: application/json' \
    --data-binary "$2" "$LOOPABLE_API$1" 2>/dev/null
}

# ---------------------------------------------------------- the config file --
#
# `.loopable.yaml` at the repository root says which Loopable project this
# repository belongs to, which paths must name a work item, and how a branch is
# started here. Plain `key: value` lines and a `- item` list, parsed with sed
# and awk so the plugin carries no dependency. Quoting is not supported and a
# value ends at the first `#`.
#
# WHICH REPOSITORY: LOOPABLE_REPO when a caller has already decided (the write
# guard, which judges the repository the FILE is in, not the session's);
# CLAUDE_PROJECT_DIR when the harness set it; the git toplevel of the cwd
# otherwise. No repository, no config, and every reader below treats that as
# "not configured" rather than as an error.
loopable_repo() {
  if [ -n "${LOOPABLE_REPO:-}" ]; then printf '%s' "$LOOPABLE_REPO"; return; fi
  if [ -n "${CLAUDE_PROJECT_DIR:-}" ]; then printf '%s' "$CLAUDE_PROJECT_DIR"; return; fi
  git rev-parse --show-toplevel 2>/dev/null
}
# THE REPOSITORY AS A PERSON NAMES IT: `owner/name` from the remote URL on
# stdin (scp-style or https, with or without `.git`), nothing when it has no
# such shape. POSIX extended regular expressions only: BSD sed on macOS
# refuses the non-greedy `+?` (523), so `.git` is stripped in its own step.
loopable_repo_name() {
  sed -E 's|/+$||; s|\.git$||; s|^.*[:/]([^/:]+/[^/:]+)$|\1|'
}
loopable_config_file() {
  local r; r=$(loopable_repo) || return 1
  [ -n "$r" ] && [ -r "$r/.loopable.yaml" ] || return 1
  printf '%s' "$r/.loopable.yaml"
}
loopable_config() { # loopable_config <key> -> the scalar, or nothing
  local f; f=$(loopable_config_file) || return 1
  sed -nE "s|^$1:[[:space:]]*([^#]*[^#[:space:]]).*|\1|p" "$f" | head -1
}
loopable_paths() { # the `paths:` list, one per line, trailing slashes stripped
  local f; f=$(loopable_config_file) || return 0
  awk '/^paths:/ {f=1; next}
       f && /^[[:space:]]+-[[:space:]]*/ {
         sub(/^[[:space:]]+-[[:space:]]*/, ""); sub(/[[:space:]]*#.*$/, ""); sub(/\/+$/, "")
         if (length) print; next }
       f && !/^[[:space:]]/ {f=0}' "$f"
}
# TITLES OFF GITHUB (1305). `github_titles: off` in .loopable.yaml: no item
# title or ask goes into a branch, a worktree path, or a pull request's title,
# body or comment. A SETTING, not a read of whether the item was imported: after
# the switch to migrated the API says imported false for the same items.
#
# ANY VALUE BUT `on` IS OFF, an empty one included, so a misspelt or forgotten
# value hides a title rather than publishing it. And the MAIN checkout's file counts too: a worktree cut before
# the line was added still has a config without it.
loopable_titles_off() {
  local r main f v
  r=$(loopable_repo) || return 1
  main=$(git -C "$r" worktree list --porcelain 2>/dev/null | sed -n '1s/^worktree //p')
  for f in "$r/.loopable.yaml" "${main:-$r}/.loopable.yaml"; do
    [ -r "$f" ] && grep -q '^github_titles:' "$f" || continue
    v=$(sed -nE 's|^github_titles:[[:space:]]*([^#]*[^#[:space:]]).*|\1|p' "$f" | head -1)
    [ "$v" != on ] && return 0
  done
  return 1
}

# Does this change touch what the repository tracks in Loopable?
#
# NO CONFIG, NOTHING TRACKED. A repository without `.loopable.yaml` has not
# said it belongs to a project, and a plugin that refused edits and merges
# there would be refusing work in every repository its user opens — which is
# the fastest way to get switched off. With a config and no `paths:`, the
# whole repository is tracked: naming a project and no paths is saying all of
# it belongs there.
loopable_touches() { # loopable_touches <newline-separated repo-relative files>
  local paths p
  loopable_config_file >/dev/null 2>&1 || return 1
  paths=$(loopable_paths)
  if [ -z "$paths" ]; then [ -n "$1" ]; return; fi
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    printf '%s\n' "$1" | grep -q "^$p/" && return 0
  done <<EOF
$paths
EOF
  return 1
}
# The paths, as a phrase for a message: "apps/loopable/" or "this repository".
loopable_paths_phrase() {
  local paths; paths=$(loopable_paths)
  if [ -z "$paths" ]; then printf 'this repository'; return; fi
  printf '%s\n' "$paths" | awk '{printf "%s%s/", (NR>1 ? ", " : ""), $0}'
}

# Every item this token can see in the configured project — or, with no
# project configured, in every project it can see — as
# `<id>\t<status>\t<title>\t<ref>` lines.
#
# THE REF IS THE FOURTH FIELD and rides along everywhere the first three go:
# every caller of this function is a place a person might have written `41`
# instead of a uuid (S1.10), and a second fetch to translate one would be a
# second answer to "what is in this backlog".
loopable_items() {
  local me projects
  projects=$(loopable_config project) || projects=""
  if [ -z "$projects" ]; then
    me=$(loopable_get /agent/whoami) || return $?
    projects=$(printf '%s' "$me" | jq -r '.projects[].id') || return 1
  fi
  local p
  for p in $projects; do
    loopable_get "/agent/projects/$p/items" |
      jq -r '.items[] | [.id, .status, .title, .ref] | @tsv' 2>/dev/null || return $?
  done
}

# --------------------------------------------- naming an item in a PR body --
#
# WHATEVER FOLLOWS `Loopable:` IS OPAQUE TO EVERY CALLER. The merge guard used
# to carry its own 36-character regex, which made the shape of a reference a
# property of the guard rather than of the backlog: the day short ids became a
# way to name an item (S1.10), the guard would have gone on refusing them while
# the MCP accepted them, and two ideas of "what names an item" would be loose
# in one plugin.
#
# So there is one pair of functions. `loopable_refs` harvests the raw string —
# anything up to the first space — and `loopable_resolve_ref` is the ONLY thing
# that decides what a string means, by asking the backlog rather than by
# matching a shape. Adding a new spelling is one edit here and no edit anywhere
# else, and a guard rule written on top of a resolved id (the HEAD-sha rule
# below) composes with it automatically.
loopable_refs() { # loopable_refs <pr body> -> one raw ref per line
  # grep first so the marker is matched case-insensitively the same way the
  # `none` escape hatch is: sed's `I` flag is a GNU extension and this runs on
  # whatever anybody's laptop has.
  printf '%s\n' "$1" |
    grep -iE '^[[:space:]]*Loopable:[[:space:]]*[^[:space:]]' |
    sed -nE 's|^[[:space:]]*[Ll][Oo][Oo][Pp][Aa][Bb][Ll][Ee]:[[:space:]]*([^[:space:]]+).*|\1|p' |
    grep -viE '^none$'
}
# RESOLVED AGAINST THE BACKLOG, NEVER TRUSTED. A full id has to be an id this
# token can actually see; a SHORT REF (41, loop/41, and the legacy s41) is
# looked up as the ref the backlog itself hands back; a shorter string is a
# prefix, and a prefix
# that matches two items resolves to nothing — the loopable_item tie rule, for
# the same reason. Nothing here decides that an unresolved ref is fine: it
# returns non-zero and the caller says what that means.
loopable_resolve_ref() { # loopable_resolve_ref <ref> [items tsv] -> an id
  local ref id items short
  ref=$(printf '%s' "${1:-}" | tr 'A-Z' 'a-z')
  [ -n "$ref" ] || return 1
  items=${2:-}
  [ -n "$items" ] || items=$(loopable_items) || return 1

  # A full id, exactly.
  id=$(printf '%s\n' "$items" | awk -F'\t' -v r="$ref" '$1 == r {print $1; exit}')
  [ -n "$id" ] && { printf '%s' "$id"; return; }

  # A SHORT REF: `41`, `loop/41` — the fourth field, which is what the backlog
  # itself calls the row. The project key in front is stripped:
  # `.loopable.yaml` already decides which project this repository talks to,
  # and a key naming another one resolves to nothing here anyway.
  #
  # A LEADING LETTER IS ACCEPTED AND THEN DROPPED. Refs were spelled `s41`
  # until 2026-09-08 and PR bodies and session notes written then are still
  # read by this function; the number was always the identity, so stripping
  # the letter is what makes an old ref go on meaning what it meant. The
  # backlog now hands back the bare number, so the comparison is made on it.
  short=${ref##*/}
  if printf '%s' "$short" | grep -qE '^[estbf]?[0-9]+$'; then
    short=${short#[estbf]}
    id=$(printf '%s\n' "$items" |
      awk -F'\t' -v r="$short" 'tolower($4) == r {print $1; exit}')
    [ -n "$id" ] && { printf '%s' "$id"; return; }
  fi

  # Otherwise a PREFIX of an id, and only when exactly one item matches — the
  # loopable_item tie rule, for the same reason.
  id=$(printf '%s\n' "$items" | awk -F'\t' -v r="$ref" 'index($1, r) == 1 {print $1}')
  [ "$(printf '%s\n' "$id" | grep -c .)" = 1 ] || return 1
  printf '%s' "$id"
}

# ------------------------------------------- what a session claimed, and at --
#
# Every session on an item — or, with no item, in the whole project — in the
# API's order: open ones first, then the most recent. Beside each, the close
# contract (S1.3) — the state, the sha it was built at, what the verifier made
# of it — and what ties it to a pull request: its item, its branch, the number
# its close recorded.
#
# EVERY STATE, AND THE CALLER FILTERS. The merge guard needs several answers
# from one instant: the complete closes, which are the evidence (an `error`
# close claims nothing and proves nothing, so it is `$2 == "complete"` there);
# the newest CLOSED session, which is where a merge it let through is recorded
# (363); and, for a PR whose body names no item, which item's sessions are
# this PR's. Separate reads would be separate instants.
#
# A GARBLED ANSWER IS A FAILURE, AND A SILENT ONE: jq's own diagnostic is not
# a sentence anybody running a merge should read.
loopable_sessions() { # loopable_sessions <project> [item] -> id\tstate\tsha\tverdict\titem\tbranch\tpr\treason
  local out q=""
  [ -n "${2:-}" ] && q="?item_id=$2"
  out=$(loopable_get "/agent/projects/$1/sessions$q") || return 1
  printf '%s' "$out" |
    jq -r '.sessions[]? | [(.id // ""), (.state // ""), (.head_sha // ""), (.verdict // ""),
      (.item_id // ""), (.branch // ""), ((.pr_number // "") | tostring), (.verdict_reason // "")] | @tsv' 2>/dev/null
}

# ONE PLACE THAT MAKES BACKLOG TEXT SAFE TO SHOW.
#
# It lives here because the first attempt at it did not: the session banner was
# sanitized and the merge guard's denial reason was not, although both put the
# same text into the same agent's context. Fixing one of a pair and leaving the
# other is its own bug class, and the only durable answer is that there is no
# pair — there is one function.
#
# A work item title can begin life as a sentence a client typed in chat, which
# the product owner drafted into a requirement and somebody approved. Stripping
# rather than escaping, because a title has no legitimate use for a control
# character and stripping cannot be got subtly wrong the way escaping can.
loopable_safe() { # loopable_safe <text> -> one printable line, at most 80 chars
  printf '%s' "$1" | awk '{
    gsub(/[^[:print:]]/, " ")
    gsub(/[[:space:]]+/, " ")
    sub(/^ /, ""); sub(/ $/, "")
    if (length($0) > 80) $0 = substr($0, 1, 77) "…"
    printf "%s", $0
  }' RS='\0'
}

# ------------------------------------------------------- the session hooks --
#
# S2.2. Three hooks report a session into the backlog while it runs, and every
# one of them has to answer the same two questions first: WHICH ITEM is this
# branch, and WHERE do I keep what I learned. Both live here, because a hook
# that resolved them its own way would be a second answer, and the pair would
# drift the way the sanitizer pair did.

# WHERE THE STATE LIVES: inside the git directory, never the working tree.
#
# `.loopable-item` in the worktree root was the obvious place and is the wrong
# one. The plugin cannot edit somebody's `.gitignore` — it is their file, in
# their repository, and a plugin that writes to it has done something the
# person did not ask for — and `.git/info/exclude` only works for a repository
# that has one, which is a second thing to get right. A file under the git
# directory cannot be committed at all: there is no rule to add and no rule
# that can be removed. It is per-worktree too — `--absolute-git-dir` in a
# linked worktree is `.git/worktrees/<name>` — which is exactly the scope
# these files want, since the item IS the branch.
loopable_state_dir() { # -> a directory, created, or non-zero
  local d r
  r=$(loopable_repo) || return 1
  [ -n "$r" ] || return 1
  d=$(git -C "$r" rev-parse --absolute-git-dir 2>/dev/null) || return 1
  [ -n "$d" ] || return 1
  mkdir -p "$d/loopable" 2>/dev/null || return 1
  printf '%s' "$d/loopable"
}
# A command's leading `cd`, in its three spellings: bare, 'single' and
# "double" quoted. ONE PARSE, so the directory that chose the worktree and the
# prefix tool-use.sh drops from the recorded line can never disagree. Options
# before the directory (`cd -P <dir>`, `cd -- <dir>`, `cd -L`, `-e`, `-@`) are
# skipped: they change how the cd resolves, not where it goes. A bare `cd -`
# (the previous directory) is not an option and names nothing that exists.
LOOPABLE_CD_RE="^[[:space:]]*cd[[:space:]]+((-[-PLe@]+)[[:space:]]+)*(\"([^\"]+)\"|'([^']+)'|([^[:space:];&|]+))"
loopable_cd_target() { # loopable_cd_target <command> -> the directory, as written
  printf '%s' "$1" | sed -nE "1s/$LOOPABLE_CD_RE.*/\4\5\6/p"
}
# The command after a leading `cd <dir> &&` or `cd <dir> ;`, every line kept;
# nothing when there is no such prefix (a bare `cd`, or none).
loopable_cd_rest() { # loopable_cd_rest <command> -> the rest, or nothing
  local rest
  rest=$(printf '%s' "$1" | sed -E "1s/$LOOPABLE_CD_RE[[:space:]]*(&&|;)[[:space:]]*//")
  [ "$rest" != "$1" ] && [ -n "$rest" ] && printf '%s' "$rest"
}

# WHICH WORKTREE A TOOL CALL HAPPENED IN — the call's, not the session's (336).
#
# Under the driver the Claude Code process runs in the MAIN checkout, so
# CLAUDE_PROJECT_DIR is main, and a builder works in its own worktree with
# `cd <wt> && …`. Its session was written into THAT worktree's git directory
# by bin/start.sh, so a hook that looked where the process was found nothing
# and dropped every call. guard-main.sh learned the same lesson for edits:
# the repository is the file's.
#
# THE CALL'S OWN TARGET, MOST EXPLICIT FIRST: the file an edit names, then the
# directory a command's leading `cd` goes to, then the `cwd` the harness
# reports. The cwd is last, not first: a subagent's shell is reset to the
# main checkout before every call, so its cwd is where the process sits and
# the `cd` is where the work is. A command with neither (`git -C <wt> …`)
# resolves to the cwd, and a builder is told to `cd` for exactly this.
#
# Prints the target's git toplevel, or non-zero when the call names nowhere a
# git repository is — and only THEN does the caller fall back to loopable_repo.
# A target that resolved is final: a call in a worktree with no session posts
# nothing, rather than into whichever session the process happens to sit in.
loopable_tool_repo() { # loopable_tool_repo <hook input json> -> a toplevel, or non-zero
  local cwd dir
  cwd=$(printf '%s' "$1" | jq -r '.cwd // ""' 2>/dev/null) || cwd=""
  dir=$(printf '%s' "$1" | jq -r '.tool_input.file_path // ""' 2>/dev/null) || dir=""
  if [ -z "$dir" ]; then
    dir=$(loopable_cd_target "$(printf '%s' "$1" | jq -r '.tool_input.command // ""' 2>/dev/null)") || dir=""
  fi
  [ -n "$dir" ] || dir=$cwd
  [ -n "$dir" ] || return 1
  case "$dir" in
    /*) : ;;
    *) [ -n "$cwd" ] || return 1; dir="$cwd/$dir" ;;
  esac
  # The nearest directory that exists — the file itself may be new.
  while [ ! -d "$dir" ] && [ "$dir" != / ]; do dir=$(dirname "$dir"); done
  git -C "$dir" rev-parse --show-toplevel 2>/dev/null
}

# THE CALL PICKS THE WORKTREE, NEVER THE REPOSITORY. A target's own
# .loopable.yaml and .git/loopable/session decide the project and the session
# a post goes to, with this person's token — so a `cd` into a directory
# somebody else wrote must not be able to choose them.
#
# THE TRUSTED REPOSITORY SAYS WHICH WORKTREES ARE ITS OWN, never the target.
# Comparing common dirs asked the target, and a hand-written `.git` file
# pointing into <trusted>/.git/worktrees answers whatever it likes. So the
# target counts only when it is a `worktree` line of the trusted repository's
# own `git worktree list` — the list stop.sh walks — compared as resolved
# paths; and its git dir must be the common dir or an entry directly under
# <common>/worktrees. The list stops a gitfile borrowing a real entry; the git
# dir stops a STALE line — a worktree deleted without `git worktree remove`,
# its path recreated with a `.git` pointing anywhere — which the list still
# names.
#
# AND THE ENTRY MUST BE THIS PATH'S. A stale path recreated with a `.git`
# borrowing ANOTHER live worktree's entry passes both checks above — it is on
# the list, and the entry really is under <common>/worktrees — and would
# report into that worktree's session under its own planted .loopable.yaml.
# So the entry is bound to the path: <common>/worktrees/<name>/gitdir, which
# git writes and the target cannot, must name <toplevel>/.git; and the common
# dir itself belongs only to the main worktree, the list's first line.
# THE OWNER OF A WORKTREE (578): the claude process the session that started it
# runs in, as "<pid>:<start time>" (the start time keeps a reused pid apart).
# bin/start.sh records it beside the worktree's session and the Stop reminder
# reads its own, so a stop counts only the worktrees its own session started.
# Non-zero, and nothing printed, where no ancestor is a claude process.
loopable_owner() {
  local q=$$ n=0 args b c
  while [ -n "$q" ] && [ "$q" -gt 1 ] 2>/dev/null && [ "$n" -lt 40 ]; do
    args=$(ps -o args= -p "$q" 2>/dev/null) || return 1
    # read, not `set -- $args`: a one-word command line has no $2, which `set -u`
    # turns into an abort with a line on stderr, and a word may glob.
    b=""; c=""; read -r b c _ <<<"$args" || true; b=${b##*/}; c=${c##*/}
    if [ "$b" = claude ] || { [ "$c" = claude ] && case "$b" in node|bash|sh|zsh) true ;; *) false ;; esac; }; then
      printf '%s:%s' "$q" "$(ps -o lstart= -p "$q" 2>/dev/null | tr -s ' ' | sed 's/^ //')"
      return 0
    fi
    q=$(ps -o ppid= -p "$q" 2>/dev/null | tr -d ' ')
    n=$((n + 1))
  done
  return 1
}
loopable_resolved() { # loopable_resolved <dir> -> its physical path, or non-zero
  (cd -P "$1" 2>/dev/null && pwd -P)
}
loopable_trusted_worktree() { # loopable_trusted_worktree <toplevel> <trusted dir>
  local t common g w list owner
  t=$(loopable_resolved "$1") || return 1
  common=$(git -C "$2" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 1
  common=$(loopable_resolved "$common") || return 1
  g=$(git -C "$t" rev-parse --absolute-git-dir 2>/dev/null) || return 1
  g=$(loopable_resolved "$g") || return 1
  list=$(git -C "$2" worktree list --porcelain 2>/dev/null | sed -n 's/^worktree //p')
  if [ "$g" = "$common" ]; then
    [ "$(loopable_resolved "$(printf '%s\n' "$list" | head -1)")" = "$t" ] || return 1
  elif [ "$(dirname "$g")" = "$common/worktrees" ]; then
    owner=$(head -1 "$g/gitdir" 2>/dev/null) || return 1
    [ "$(basename "$owner")" = .git ] || return 1
    [ "$(loopable_resolved "$(dirname "$owner")")" = "$t" ] || return 1
  else
    return 1
  fi
  while IFS= read -r w; do
    [ -n "$w" ] || continue
    [ "$(loopable_resolved "$w")" = "$t" ] && return 0
  done <<EOF
$list
EOF
  return 1
}

# WHAT GOES INTO AN API PATH IS AN ID. The session, the item and the project
# are read from files, and a value carrying a `/`, a `?`, a `%` or a `..`
# would change which route a post reaches. A uuid, a ref and the backlog's
# other ids are letters, digits and dashes; anything else is not ours.
#
# THE WHOLE VALUE, in bash's own match: `grep -x` matches LINE by line, so a
# good first line once carried anything at all on the second.
loopable_id_ok() { # loopable_id_ok <value> -> true when it is safe in a path
  [[ $1 =~ ^[A-Za-z0-9][A-Za-z0-9-]{0,63}$ ]]
}

loopable_state() { # loopable_state <name> -> its contents, or non-zero
  local d; d=$(loopable_state_dir) || return 1
  [ -r "$d/$1" ] || return 1
  cat "$d/$1"
}
loopable_state_put() { # loopable_state_put <name> <value>
  local d; d=$(loopable_state_dir) || return 1
  printf '%s' "$2" > "$d/$1" 2>/dev/null
}

# The branch this session is on, or nothing on main and nothing detached.
# Main is where dispatching happens (guard-main.sh refuses the edits), so a
# session there is not working an item and has no session to open.
loopable_branch() {
  local r b; r=$(loopable_repo) || return 1
  b=$(git -C "$r" symbolic-ref --quiet --short HEAD 2>/dev/null) || return 1
  case "$b" in main|master|'') return 1 ;; esac
  printf '%s' "$b"
}

# The project this repository belongs to: the config, or the single project
# the token can see. Two projects and no config is an ambiguity, and a hook
# guesses at nothing.
loopable_project() {
  local p me n
  p=$(loopable_config project) && [ -n "$p" ] && { printf '%s' "$p"; return; }
  me=$(loopable_get /agent/whoami) || return $?
  # Status 1: the token sees several projects. Status 90: it sees none, or the
  # body is not a project list (a code curl does not give here), which is not "several".
  n=$(printf '%s' "$me" | jq -r '.projects | length' 2>/dev/null) || return 90
  case "$n" in ''|*[!0-9]*|0) return 90 ;; esac
  [ "$n" = 1 ] || return 1
  p=$(printf '%s' "$me" | jq -r '.projects[0].id // empty') && [ -n "$p" ] || return 90
  printf '%s' "$p"
}

# A title, or a branch name, as comparable words.
loopable_slug() {
  printf '%s' "$1" | tr 'A-Z' 'a-z' |
    sed -E 's|[^a-z0-9]+|-|g; s|^-+||; s|-+$||'
}

# WHICH ITEM IS THIS BRANCH? Four answers, cheapest and most explicit first.
#
#   1. LOOPABLE_ITEM         somebody said so; nothing outranks that
#   2. the state file        this session already worked it out
#   3. the branch's ref       `<kind>/<slug>-<ref>`, which is how
#                             /loopable:start (S2.4) will name branches
#   4. the one in_progress item whose title matches the branch slug — the
#      answer for the branches that exist today, `<type>/<app>-<slug>`
#
# NOTHING RESOLVES, NOTHING HAPPENS. An item guessed wrong is worse than no
# item: it writes one person's work into another person's session. So a tie
# at step 4 resolves to nothing, deliberately.
loopable_item() { # -> a work item id, or non-zero
  local branch slug short items id
  [ -n "${LOOPABLE_ITEM:-}" ] && { printf '%s' "$LOOPABLE_ITEM"; return; }
  id=$(loopable_state item) && [ -n "$id" ] && { printf '%s' "$id"; return; }

  branch=$(loopable_branch) || return 1
  slug=$(loopable_slug "${branch#*/}")
  items=$(loopable_items) || return 1
  [ -n "$items" ] || return 1

  # A REF, if the branch ends in one: `feat/loopable-brief-pack-41`. First,
  # because it is the only step that is exact — a ref is a name somebody chose
  # to put there, and the two steps under it are inference. A letter in front
  # is the pre-2026-09-08 spelling and still resolves; `loopable_resolve_ref`
  # is the one place that knows what a ref may look like.
  short=$(printf '%s' "$slug" | sed -nE 's|.*-([estbf]?[0-9]+)$|\1|p')
  if [ -n "$short" ]; then
    id=$(loopable_resolve_ref "$short" "$items") && [ -n "$id" ] &&
      { printf '%s' "$id"; return; }
  fi

  # A short id, if the branch carries one: the last dash-separated run of at
  # least six hex characters. Resolved against the backlog by prefix rather
  # than trusted — a slug ending in `decade` is hex too.
  short=$(printf '%s' "$slug" | sed -nE 's|.*-([0-9a-f]{6,})$|\1|p')
  if [ -n "$short" ]; then
    id=$(printf '%s\n' "$items" | awk -F'\t' -v s="$short" 'index($1, s) == 1 {print $1}')
    [ "$(printf '%s\n' "$id" | grep -c .)" = 1 ] && { printf '%s' "$id"; return; }
  fi

  # Otherwise the in_progress item this branch is named after, by SHARED
  # WORDS rather than by containment. Neither string contains the other in
  # practice — `feat/loopable-session-hooks` carries an app id the title does
  # not, and "S2.2 · Session hooks" carries a number the branch does not — so
  # the match is how many words of at least three letters they have in common.
  #
  # TWO WORDS, AND A CLEAR WINNER. One shared word is a coincidence ("the
  # api"); a tie is two items with equal claim, and picking either writes one
  # person's work into another person's session. Both resolve to nothing, and
  # nothing means the hook does nothing at all.
  id=$(printf '%s\n' "$items" | awk -F'\t' -v s="-$slug-" '
    $2 != "in_progress" { next }
    {
      t = tolower($3); gsub(/[^a-z0-9]+/, "-", t)
      n = split(t, w, "-"); score = 0
      for (i = 1; i <= n; i++) if (length(w[i]) >= 3 && index(s, "-" w[i] "-")) score++
      if (score > best) { best = score; id = $1; ties = 1 }
      else if (score == best && score > 0) ties++
    }
    END { if (best >= 2 && ties == 1) print id }')
  [ -n "$id" ] || return 1
  printf '%s' "$id"
}

# Post one activity to the session this worktree has open. Silent, and false
# on anything at all — no session, no token, no network, a 404 because the
# session was closed by /loopable:ship while the hook was in flight.
loopable_activity() { # loopable_activity <kind> <body> [ref json]
  local p s
  p=$(loopable_project) || return 1
  s=$(loopable_state session) || return 1
  loopable_post_activity "$p" "$s" "$1" "$2" "${3:-}"
}
# ...or to a session NAMED BY ITS ID, which is the merge guard's case (363): it
# records a merge it let through on the item's newest session, which is not the
# session of the worktree the merge was typed in. Same discipline: both ids
# through loopable_id_ok before either reaches a path, and false on anything.
loopable_post_activity() { # loopable_post_activity <project> <session> <kind> <body> [ref json]
  local ref payload
  loopable_id_ok "$1" || return 1
  loopable_id_ok "$2" || return 1
  ref=${5:-}
  [ -n "$ref" ] || ref='{}'
  payload=$(jq -nc --arg k "$3" --arg b "$4" --argjson r "$ref" \
    '{kind: $k, body: $b, ref: $r}') || return 1
  loopable_post "/agent/projects/$1/sessions/$2/activities" "$payload" >/dev/null
}

# THE BUFFER IS CLAIMED BY RENAMING IT, then posted. Two tool calls finishing
# at once would otherwise both read a full buffer and post it twice; `mv` is
# the one operation that can only succeed for one of them. If the post then
# fails there is nothing to put back — a retried batch is a duplicate, and a
# dropped one is a gap in a stream that already tolerates gaps.
loopable_flush_actions() {
  local d claim body
  d=$(loopable_state_dir) || return 1
  [ -s "$d/actions" ] || return 1
  claim="$d/actions.$$"
  mv "$d/actions" "$claim" 2>/dev/null || return 1
  rm -f "$d/at" 2>/dev/null
  body=$(printf '%s\n%s' "What this session did:" "$(cat "$claim")")
  rm -f "$claim" 2>/dev/null
  loopable_activity action "$body"
}
