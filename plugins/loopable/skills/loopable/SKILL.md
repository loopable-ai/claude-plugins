---
name: loopable-backlog
description: Use when working in a repository that belongs to a Loopable project — planning, picking up work, or landing a PR. Explains that the Loopable backlog is the source of truth for that work, which MCP tool does what, why an edit on main is refused, why a PR touching tracked paths must name its work item, and what the session hooks already report on your behalf. Also defines the vocabulary — feature, epic, story, task, bug, decision, session, brief, environment and the item states — in vocabulary.md beside this file. Triggers on "what's next", "start on this item", "/loopable:plan", "plan the batch", "/loopable:start", "/loopable:ship", "ship it", "close the session", "open the PR", "the loopable backlog", "report progress", "propose", "add_item", "landing a PR", "why was my edit refused", "post_activity", "open_session", ".loopable.yaml", "epic", "story", "task", "bug", "what kind", "which kind".
---

# The Loopable backlog is the source of truth

This repository names its Loopable project in `.loopable.yaml` at its root:

```yaml
project: <project id, from whoami>
paths:            # optional: only these must name a work item; omit for all
  - apps/loopable
start: platform/bin/work.sh <type>/<slug>   # optional: printed when an edit on main is refused
```

Read the backlog there, not in any markdown file that describes it. Files
describe reasoning; the backlog says what is left to do.

## Which tool, and when

| | |
|---|---|
| `whoami` | the project ids this token can see |
| `pull_item` | the brief pack of one item. **The first call of a work session** — see below. |
| `next_ready` | what to pick up next, as the same pack. `null` means nothing is ready or free. |
| `list_backlog` | what exists. Start here when browsing rather than starting. |
| `get_item` | one item, with its links and tags |
| `node` | one node and the edges touching it. The cheapest way to see what an item is joined to. |
| `neighbourhood` | what is around a node, one or two hops, filtered by relation. Orientation before building. |
| `path` | how two things relate — the shortest route between them. `found: false` means no route **you may see**. |
| `add_item` | work the studio has decided to do. The backlog is the studio's own; a member writing in it is a member doing their job. |
| `features` | the things a person can point at in the product (VOCABULARY.md). A studio caller, a person or a token, creates and edits one directly: `create`, `update`, status moves included. Not a work item, so not `add_item`. |
| `propose` | something **somebody else** asked for. It goes to the approval queue for a person to accept, reword or decline. |
| `revise` | fix an item's title or body. Not its visibility, kind or parent. |
| `link_items` | this must be done before that |
| `ask_studio` | a question a person has to answer, into the escalations inbox |
| `report_progress` | any status — `todo` / `ready` / `in_progress` / `in_review` / `verifying` / `done` / `blocked` / `awaiting_input` / `dropped` — with one sentence about what happened. Your move, on your judgement; the trail names the person and your token. Readiness is reported on the item (`ready_blockers`), never a condition on `ready`. |

`add_item` and `propose` are not two ways to do one thing. The line is **where
the work came from**, not how much anybody is trusted: our own decided work
goes in the backlog, an outside ask goes in the queue. Routing everything
through the queue would not add a safeguard, it would add a rubber stamp.

`write_brief` draws the same line and needs no decision from you: on a studio
token the spec is written straight onto the item, and a caller from outside
the studio has it proposed for a person to accept. The tool tries the direct
path, falls back to the queue if the API refuses it, and its result says which
happened — read that before assuming somebody has to accept anything.

## Planning a batch: `/loopable:plan`

Before several items are built, `/loopable:plan [<ref> ... | <epic ref>]` reads
each one's pack and what is in flight, asks the person every question only they
can answer in one pass, and — once they approve — records the answers in the
backlog and nowhere else: `Answered:` and `Decided in advance: if X, then Y`
lines in each item's brief through `write_brief`, the order between items as
blocking links through `link_items`. A person starts it; it is never invoked on
its own. When you read a brief carrying those lines, they are questions already
answered: act on them rather than asking again.

## Starting work: pull the pack first

Before writing anything, `pull_item` on the item you are about to build (or
`next_ready` to be given one). It is one bounded answer carrying the item and
its ask, the acceptance criteria with how each will be checked, one hop of the
graph **by title**, the standing decisions that govern it, and the registered
environments to point at. It replaces get_item plus neighbourhood plus
list_decisions, and it is capped at 24 KB, so it costs the same every time and
there is no judgement call about whether you can afford it.

**Read `ready_blockers` first.** A non-empty list is a report on the item — no
brief, no criterion with a verify method, or a browser or http criterion with no
registered environment. Nothing refuses a start or a `ready` because of it; say
what is missing, write the brief when it is yours to write, and know that
`start.sh` records the blockers on the session when you start anyway.

**Build to the criteria, not to the title.** They are the spec, they are never
trimmed out of a pack however big it gets, and `close_session` will ask you for
each one by the revision (`brief_rev`) you were given.

**The pack carries no ids but the item's own** — everything else is titles, so
look an id up by title when you need one. The item's own id is the one that
goes in `report_progress` and in `Loopable: <id>` in the PR body.

**Pulling is not claiming.** `next_ready` is a read; two harnesses asking at
once are told the same item. What claims it is `/loopable:start`, and the
claim is exclusive: an item carries at most one open session, so opening a
second on it is a 409 naming the first — the session hook resumes that one
rather than running beside it.

```
/loopable:start <item id | ref | next>
```

That is the one command for beginning work, and it does the whole sequence in
order — pull the pack, refuse only an item somebody else is on or that is
finished (readiness blockers are printed as warnings), make the worktree from `origin/main` (through the repository's own `start:`
command when it has one), report `in_progress`, open the session, print the
pack. Use it instead of doing those five by hand: the order is the point, and
the step that gets skipped by hand is recording the warnings.

It refuses loudly rather than silently — a non-zero exit and a sentence — and a
refusal leaves nothing behind and reports nothing — what a failed start made, it
takes back, and says so. It refuses
an item somebody else holds, or one that is finished; it never refuses for
readiness, and the blockers it prints as warnings are on the session's record.

A script that **breaks** — fails at its own job, naming nothing about the item —
is not a refusal. Do the steps it did not, in its order, with the readiness
warnings still printed first, never redo one it finished, file the bug, and say what you
did in the session with the bug's ref. `commands/start.md` and
`commands/ship.md` list the steps.

It cannot move your session into the worktree it made. Its last line says where
the work is; open a new session there, or keep every edit under that path.

## Which kind: read vocabulary.md

`vocabulary.md`, beside this file, is the definitions — feature, epic, story,
task, bug, decision, session, brief, environment, the item states, the rank
rule and the rule of thumb. It is a copy of the project's own
`VOCABULARY.md`, and it is the same text the Loopable product owner is given
and the same text the in-app Help page shows a client: filing work by these
words means the studio, the client and every other agent read the item the way
you meant it.

Read it before choosing a kind or a parent. The one line that decides most
cases: if you cannot say what a person will see when it lands, it is not a
story; if you cannot say what the client would call it, it is not an epic.

## One worktree per item

**Titles off GitHub.** A repository working imported items puts one line in its
`.loopable.yaml`: `github_titles: off`. `/loopable:start` then names the branch
and the worktree by the item's kind and ref (`fix/bug-41`), and the pull request
title is `<type>(<scope>): <ref>`. A pull request you open by hand follows the
same rule, and its title, body and comments quote neither the item's title, its
ask nor a criterion.

An edit on `main` to a tracked path is refused by the plugin. Start a branch in
its own worktree — `/loopable:start <item>` does it, and the refusal prints that
along with the repository's own `start:` line — and work there. One
worktree per item is what lets several agents share one repository: each branch
starts from `origin/main`, each PR names its item, and nothing two agents do
lands in the same working tree. `LOOPABLE_ALLOW_MAIN=1` overrides the refusal
once, for a person with a reason.

A worktree whose pull request is merged or closed, whose tree is clean and whose
head is the pull request's has nothing left in it — wherever `git worktree list`
puts it, `.claude/worktrees/` or `.loopable/worktrees/`. The driver removes those
at the start and end of its sessions and deletes their branches in one
`git branch -D`; never with `--force`. A tree git refuses, or one holding an
ignored file other than dependencies and build output (`git status --ignored`:
a `.env`, say, which a removal deletes without a word), is named to the person
and left.

## Your session is already being reported

You do not open a session — unless you are standing in for a `start.sh` or
`ship.sh --prepare` that broke before it did — and you do not narrate your tool
calls. The plugin's
hooks do it: one is opened (or resumed) for this branch's item when the session
starts, a batched `action` activity carries what you ran, a created PR is posted
the moment `gh pr create` prints its url, and a `result` summary goes in when
the session stops. No model call is involved in any of that, and none of it
reads your transcript.

So `post_activity` is for the things a hook cannot know: a decision you made and
why, something that turned out to be harder than the item said, a question you
are about to ask. Write those for a person watching the console, plainly.

The driver's judgements — a builder started, a fix round, an escalation to the
master builder, a follow-up filed, a stand-in for a script that broke, a merge
and what ran after it, a worktree removed, a hand-off — are a fixed list of
events with structured fields in the activity's `ref`, so they can be counted and
not only read: `driver-events.md`, beside this file, is that list and says which
session each goes on.

What the hooks will **not** do is close the session. A `complete` close is a
claim — brief revision, HEAD sha, verifier verdict, every criterion accounted
for, screenshots, cost — and a hook watching a process end knows none of it. A
session left open says the work is not finished, which is true. `/loopable:ship`
closes it with the contract, and it is the only thing that does — except a
stand-in for a `--close` that broke, which takes every step the script takes
(`commands/ship.md`) and nothing less.

If nothing is reported, the branch's item did not resolve — `main`, no
`.loopable.yaml`, or two items with equal claim on the branch name. Set
`LOOPABLE_ITEM=<id>` and it will.

## Finishing: run `/loopable:ship`

A backlog is only as current as the moment somebody updates it, and updating it
as a separate act of remembering is how it goes stale. So finishing is one
command, the way starting is:

```
/loopable:ship
```

It prepares — refusing a worktree with no session, an uncommitted tree or a
branch nobody pushed, each with the command that fixes it, and **never
committing or pushing for you** — then dispatches the `verifier` and the
`reviewer`, then closes. You do not write either report and you do not edit what
they return: a report you corrected is your report, and the verdict is the one
thing in the close contract that has to come from a hand other than the one that
built the thing.

The close is the report. It carries the brief revision, the HEAD sha, the
verdict and its reason, every criterion with an `implemented_at` and a status,
the screenshot attachment ids and the cost — and it moves the item to
`in_review` by itself, so **do not `report_progress` afterwards**. The verifier's
and reviewer's reports are attached to the session, with the screenshots they
cite; the pull request carries the criteria as a checklist and `Loopable: <ref>`.

A verdict of `fail` or `not_run` still closes, because the contract wants the
truth: the pull request says so, the command exits 1, and the work is to fix
what the report names, commit, push and ship again. **Push after you close and
the close is stale** — it was bound to a commit, and a branch that moved
afterwards is a branch nobody verified.

The rules the guard applies to all of that:

**A PR that touches a tracked path must name its work item in the body.**

```
Loopable: 41
```

The ref (a plain number), or the item's uuid. The letter refs wore before
2026-09-08 (`s41`) still resolve.

**The merge guard refuses only a failed or a moved head.** It refuses the merge
when the item's newest complete close at the PR's HEAD sha carries the verdict
`fail`, and when the item has complete closes but none of them is at that HEAD
— the branch moved after it was verified. **Whatever the item's status**: an
item moved off `in_review` after a failed close still has a failed head. And
**whatever the body says**: the items tied to the PR through its sessions — a
close that recorded its number, or a session on its head branch — are checked
too, beside any item the body names, and a refusal from any of them refuses
the merge. Leaving the line out, or naming a different item, is not a way past
either rule. A close says "I verified
this", and a branch that moved afterwards is a branch nobody verified — so
**push after you close and the close is stale**: ship again at the new HEAD.

**Everything else goes through, out loud and on the record**: a warning on
stderr, and a `guard_allowed` activity on the item's newest **closed** session
naming the PR, the reason and the head. The reasons are no `Loopable:` line,
`Loopable: none`, a ref that resolves to nothing, an item that is not
`in_review`, no complete close, a `not_run` verdict, and a backlog that did not
answer. Those are judgements — the driver's, or the person merging — and the
guard's part is that each one is recorded. It never posts to an open session,
because that would mark it active and reset its clock. With no item, no closed
session or no backlog to post to, the warning is the only record, and it says
which.

The guard reads the PR argument of `gh pr merge` the way gh does: options and
their values are skipped (in a short cluster like `-dRo/r` or `-tSubject`, the
first letter that takes a value takes the rest of the word), options between
`pr` and `merge` count, and a redirect is not an argument — so a
`--match-head-commit <sha>`, a `2>&1` or a `| tail` is not read as another pull
request. No argument is the current branch's PR, asked of gh in the command's
own directory, and a `-R`/`--repo` goes to every lookup. Quotes and
backslash-newlines inside the words do not hide a merge: `g"h" pr merge` is the
merge the shell runs. When it still cannot tell, every number in the command is
checked, as before, and a quoted merge with no PR read adds the current
branch's — unless its command never runs its arguments (`grep`, `rg`, `ack`,
`ag`, `echo`, `printf`, `git commit`/`tag`/`log`), where it is a mention. Any
other command counts as running it, so an unknown one fails closed, and an
`echo` or `printf` in a command with any shell metacharacter (`echo '…' |
bash`, `$(echo '…')`) is not a mention either. A leading `echo` or `cat` skips
the guard only when the command holds no shell metacharacter at all, so `echo
ok; gh pr merge 9` is read. (What the reader still misses on a crafted command
is bug 373.) A pull request url's own repository is the
one looked up (and `-R`'s too, when they disagree). A merge with no PR to
resolve at all goes through as `no_pr_resolved`, printed only: there is no item,
so there is no closed session to record it on.

`/loopable:ship` is what puts a close on file, and `close_session` through the
MCP is the same payload by hand for a session the command cannot reach. Either
way a complete close moves the item to `in_review` — that is the report, and
`report_progress` is not a substitute for it. `done` and `verifying` are
yours to set on your own judgement (the trail names you and your token):
`verifying` is the deploy, while the checks a pass close left `after_merge`
wait for it, and the item comes back to `in_review` with a `close_session`
with every criterion met.

If something genuinely has no item, say so on purpose — `Loopable: none —
<why>` — because a stated exception can be argued with and silence cannot.
`LOOPABLE_ALLOW_MERGE=1` lets every merge through, and it belongs to whoever
started the session: the hook reads its own environment, so prefixing your
command with it does nothing.

## What the guards will not catch

They cannot tell that you named the *wrong* item when nothing ties the pull
request to the right one — a failed or moved head on an item its sessions tie
it to is refused whatever the body names, but an item with no session on this
PR is invisible to them — and they cannot make you create an item for work that
had none. They close the gaps that actually bite —
edited on main, merged on a head that failed or moved — record the merges they
let through, and no more than that.
