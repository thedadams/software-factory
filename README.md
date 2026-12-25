# software-factory

Software factory workflows that run on discobox. The first is
`feature-from-issue`, moved here from the Gas City city in `~/code/my-city`. A long-lived **lead box** watches GitHub for issues
labelled `db:build` and drives one **worker box** per issue through the same
phases, reviews and checks as before:

```
intake -> gate -> workspace -> plan (+ ADR) -> design review loop
-> ADR review by you (revise <-> design review, until you approve)
-> implement (verified) -> code review loop -> publish -> report (always)
```

The ADR review is new here. See [ADR review](#adr-review).

The second is `bugfix-from-issue`, for issues that also carry the `bug`
label. It reproduces the bug, fixes it with the smallest change that works
(unless the bug comes from a design flaw, which it then fixes), adds a
regression test, and proves the reproduction no longer shows the bug. See
[The bugfix workflow](#the-bugfix-workflow).

```
intake -> gate -> workspace -> reproduce -> plan (root cause) -> design review loop
-> fix (verified, bug gone) -> code review loop -> publish -> report (always)
```

The lead is a script, not an agent. It types each phase into the worker's
Claude session (`discobox send`), waits for the turn to end (`discobox
wait`), and then runs that phase's check script inside the box (`discobox
exec`). A failed check spends an attempt and becomes the next attempt's
feedback, as `gc.attempt_log` did. The lead costs no AI usage while it
waits.

Nothing here has been started yet. See [Starting it](#starting-it).

## Layout

| Path | What it is | Was in Gas City |
|---|---|---|
| `bin/factory` | The lead: `serve`, `poll`, `start`, `drive`, `status`, `log`, `pause` | the controller, `gc sling` |
| `lib/drive.sh` | The run driver: phases, attempts, review rounds, report | `formulas/feature-from-issue.toml` and the formula engine |
| `lib/poll.sh` | The label poller | `scripts/poll-labels.sh`, `orders/feature-from-issue-poll.toml` |
| `lib/limits.sh` | Usage-limit reset times | `assets/session-wake/wake.sh` |
| `lib/box.sh` | Every discobox call, in one place | gc sessions, nudges |
| `checks/` | The check gates, run inside the worker box (`conflict-resolved.sh` for conflict runs) | `checks/` (beads replaced by `run.json`) |
| `worker-skills/feature-from-issue/` | The worker's skill: one file per phase | `prompts/*.md` |
| `worker-skills/bugfix-from-issue/` | The bugfix worker's skill, made from the feature skill | |
| `reviewers/` | The reviewer lanes, run as fresh headless sessions: seven for features, five more (`bugfix-*`) for bug fixes, which share the two security lanes | `prompts/dr-*.md`, `prompts/cr-*.md` |
| `roles/` | GitHub credential policies for the lead and the workers | (none: Gas City used your own `gh` login) |
| `.discobox/services/10-factory.sh` | Starts `bin/factory serve` at the lead box's boot | the gc supervisor |
| `factory.env` | Every setting | the order env tables, `feature-from-issue.env` |
| `manager.md` | What the lead box's Claude session, the manager, is told | |
| `bin/start-lead`, `bin/request-access` | Create the lead box; ask for its credentials | |
| `tests/` | Offline tests with stub `discobox`, `gh`, `claude` and Jev | `tests/` |

## How a run works

1. **Poll.** Every 15 minutes the lead lists `db:build` issues in
   `FEATURE_AUTO_REPOS`. An allowlisted labeller's issue is swapped to
   `db:building` and recorded as a run (a bugfix run when the issue also
   carries `FEATURE_AUTO_BUG_LABEL`, `bug`; a feature run otherwise), up to `FEATURE_AUTO_MAX_ACTIVE` (3)
   runs in flight. An issue whose label was added by anyone else is left
   alone: no run and no label change. The rest is unchanged from Gas City
   except the prefix: `db:` instead of `gc:`.
   The poller creates the eight `db:*` labels in each repository the first
   time it finds a `db:build` issue there.
2. **Box.** The lead creates a worker box from the repository:
   - its harness starts with no prompt;
   - it gets the worker skill;
   - it is bound GitHub (`roles/github-worker.json`, this repository only)
     and TypeSafe (only `api.typesafe.ai`);
   - it is tagged `feature.run`, `feature.repo`, `feature.issue`,
     `feature.phase`, `feature.attempt` and `feature.status`, so
     `discobox ls --tag feature.run` shows every run.

   If an earlier failed run of the same issue left its box, the lead starts
   that box again instead, as Gas City reused a kept workspace. If an
   earlier lead kept it, this lead first asks to adopt it (`discobox
   adopt`) and waits for you to approve that in the console inbox (F4).
   It then gives the box its two secrets again, since the earlier lead's
   delegation went with it. A refused adoption fails the run at `start`.
   A box this lead kept gets its secrets bound again too, since bindings
   expire; so does a box resumed after ADR review. Either way, the lead
   copies its current worker skills into the reused box, which would
   otherwise keep the ones it was created with, and moves the earlier
   run's `design-review/`, `code-review/` and `feedback/` to
   `previous/before-<run-id>/` in the run directory. A reviewer lane
   counts as done when its review file exists, so left in place they
   would be judged again instead of new reviews being written.
3. **Phases.** For each phase the lead types
   `Use the feature-from-issue skill, phase <name> (attempt N of M).` and
   waits for the turn to end. Then it streams `checks/lib.sh` plus that
   phase's check into the box over stdin, so nothing the agent edits in the
   box changes the check:

   | Phase | Attempts | Check | Worker phase file |
   |---|---|---|---|
   | intake | 3 | `intake-recorded` (Jev judges open questions) | `intake.md` |
   | gate | 1 | `gate-open` | none: the lead only checks |
   | workspace | 2 | `workspace-ready` | `workspace.md` |
   | plan | 3 | `plan-ready` | `plan.md` |
   | design review | 4 rounds | `design-review-approved` (Jev) | lanes, then `design-revise.md` |
   | ADR review | until you approve | `adr-published`, `adr-revised` (new) | `adr-publish.md`, `adr-revise.md` |
   | implement | 3 | `verify-build` (each commit) | `implement.md` |
   | code review | 4 rounds | `code-review-approved` (Jev + verify) | lanes, then `code-fix.md` |
   | publish | 2 | `publish-recorded` (new) | `publish.md` |
   | report | always | none | `report.md` |

4. **Reviews.** Each round runs its reviewers in parallel. Each is a fresh
   `claude -p` session in the worker box (`reviewers/*.md`), so it shares
   nothing with the author's session, as separate gc agents didn't. The
   worker's own session then revises the plan or folds in the fixes, and the
   check judges the round's reviews.
5. **Report.** It always runs:
   - the worker writes `report.md` and the sticky issue comment;
   - the lead swaps `db:building` for `db:done`, `db:needs-info` or
     `db:failed`;
   - a passed run with a PR has its box stopped and kept, tagged
     `feature.status=passed`, until the PR is merged or closed. Adding
     `db:build` again reruns in that box;
   - any other run's box is stopped and kept for inspection, tagged
     `feature.status=needs-human` when it is waiting on a person.

   No worker box is left running once its run is done, whether it
   finished, failed, or stopped to ask a person.

   Each poll archives (`discobox rm`; a person can still bring it back)
   the kept boxes no run is using whose issue is closed or whose PR is
   merged or closed. A box an earlier lead kept
   must be adopted first, so the poll asks (console inbox, F4) and waits
   in the background. If you refuse, the box is kept and the poll doesn't
   ask again until you delete `poll/adopt-<box>` from the lead's state.

## ADR review

With `FEATURE_ADR_REVIEW=always` (the default), you review and approve
each feature's architecture decision record before any code is written.
The automated design review always comes first, so the ADR you see has
already been through it.

1. **Plan.** The plan phase writes `adr.md` in the run directory beside
   `plan.md`. It follows the repository's ADR directory, numbering and
   template, or uses `docs/adr/0001-<slug>.md` if there are none. Its
   sections are Context, Decision, Alternatives and Consequences. The
   design reviewers read it with the plan.
2. **Publish and park.** `adr-publish` commits only the ADR, pushes the
   branch, and opens a **draft PR** whose description summarizes the plan.
   The lead then:
   - swaps `db:building` for `db:adr-review` on the issue, so the run holds
     no slot while it waits;
   - removes any `db:adr-approved` left on the PR from an earlier round;
   - stops the box.
3. **You review** the ADR in the PR: comment on its lines and submit the
   review, or comment on the PR. Each poll checks parked runs:
   - **Feedback** (a submitted review or a PR comment from an allowlisted
     user, newer than the park) resumes the run when a slot is free. The
     lead puts your words in the box (`adr-review/round-<n>/feedback.md`),
     and `adr-revise` answers every item by its id and revises the ADR and
     the plan. Then the design reviewers review the revision, with a fresh
     budget of rounds. `adr-publish` pushes it, replies in your review
     threads, and the run parks again.
   - **Approval** is `db:adr-approved` on the PR, added by an allowlisted
     user. With the same account for you and the factory, GitHub won't let
     you approve your own PR, so the label is the way. An approving review
     from an allowlisted user also counts, if the factory uses a separate
     account. Feedback wins over approval, so you always approve the
     revision you've seen.
   - **A closed PR or issue** ends the run as `db:failed`.
   - **A new run** of the issue (you added `db:build` again after it
     stopped to ask you something) doesn't ask again for an approval you
     already gave. That holds if an earlier run had the same ADR, by the
     lead's own hash, approved in the same PR, and no allowlisted user has
     reviewed or commented on the PR since. Otherwise it parks as usual.
   - **Moving the issue to `db:build` by hand** while its run is parked or
     still going starts nothing. The poll puts `db:adr-review` or
     `db:building` back, and the approval goes on the PR as usual.
4. **Implement.** The lead keeps the approved ADR's hash in its own state,
   as it does for the bugfix reproduction. The implement and code review
   checks refuse an ADR that changed afterwards. If the approved decision
   turns out not to work, the worker stops and asks rather than deviating.
   The code lands in the same PR, which publish marks ready.

Only allowlisted users' reviews, comments and labels reach the worker, so
nobody else can steer a run through its PR. Runs with
`FEATURE_AUTO_PR_MODE=none` have no PR to hold the ADR, and skip the
review. Bugfix runs don't have one either. `FEATURE_ADR_REVIEW=never`
turns it off.

To skip it for one feature, add `db:skip-adr` to the issue along with
`db:build`. The label must be there when the poll picks the issue up, and
it only counts when an allowlisted user added it; anyone else's is ignored
(and logged), and the ADR is reviewed as usual. A run already started
keeps the review it started with.

## The bugfix workflow

An issue labelled `db:build` (by an allowlisted user) and `bug` runs
`bugfix-from-issue` instead. Its driver, boxes, labels, limits, questions
and report are the feature workflow's. The phases that differ:

| Phase | Attempts | Check | What it does |
|---|---|---|---|
| intake | 3 | `intake-recorded` | Is this a bug that can be fixed now? Verdicts add `not_a_bug` and `already_fixed`. |
| reproduce | 3 | `repro-confirmed` | Writes `repro/repro.sh` in the run directory: exit 1 while the bug is present, 0 once fixed. The check runs it on the untouched base and requires 1. |
| plan | 3 | `bugfix-plan-ready` | The root cause, and the classification: `minimal` (the default) or `design_flaw`, argued with evidence. |
| design review | 4 rounds | `bugfix-design-review-approved` | Lanes: `rootcause` (right cause, right size of fix), `testing` (regression test), `security`. |
| fix | 3 | `verify-fix` | The fix and a regression test in the repo's suite. The check runs verify, then the reproduction, which must now exit 0. |
| code review | 4 rounds | `bugfix-code-review-approved` | Lanes: `correctness`, `scope` (every line the bug does not need is a finding, unless it is a design flaw being fixed), `tests`, `security`. The check also reruns verify and the reproduction. |

**The rule of the fix.** The fix is the simplest change possible, touching
as few lines and files as it needs. The one exception is a bug caused by a
design flaw or an architectural problem: then fixing the flaw is the point,
and the change may be as large as the flaw needs. The plan classifies it,
the `rootcause` lane checks the classification, and the `scope` lane holds
the code to it.

**The reproduction is frozen.** When `repro-confirmed` passes, the lead
keeps a hash of the run's `repro/` directory in its own `state.json`, out
of the worker's reach, and hands it to every later check. A reproduction
edited after that fails the check, so the bug has to be fixed in the code,
not in the test of it. If the worker cannot reproduce the bug, it stops for
a person and the issue gets `db:needs-info`.

Its boxes are tagged `feature.workflow=bugfix` and named `bugfix <repo>#<n>`.
A rerun reuses a kept box of the same workflow only. The run state keeps
the `feature.*` key names, so both workflows share the checks' library.
Both workflows also share the sticky issue comment. Start one by hand with
`bin/factory start <url> --workflow bugfix`.

## Conflicting pull requests

Each poll checks the PRs of issues the factory finished (`db:done`, still
open). When GitHub says one conflicts with its base branch, the poll starts
a **conflict run**: the issue moves to `db:building`, taking a run slot,
and a fresh box runs one phase, `resolve`:

- rebase the PR's branch onto the base branch, resolving each conflict in
  the commit where it arises and keeping what both sides meant;
- run the verify command;
- push the rewritten branch with a lease on the tip it replaced
  (`--force-with-lease`, or jj's own check), never a plain `--force`, so
  a commit pushed meanwhile is never lost. This is the only phase allowed
  to replace a pushed branch;
- comment on the PR saying it was rebased, what conflicted and how it was
  resolved.

The `conflict-resolved` check requires the pushed branch to sit on the
base branch's current tip with no merge commits, and verify to pass there
(on every commit too, with `FEATURE_VERIFY_EACH_COMMIT=1`). On a pass the issue goes
back to `db:done` and the box is kept until the PR is merged or closed. If a conflict needs a decision
about behavior, the worker asks it on the PR and the issue gets
`db:needs-info`; otherwise a failure gets `db:failed` and the box is kept.

Each PR is tried once per commit of its base branch: `poll/conflict-<repo>-<pr>`
in the lead's state holds the base commit last tried, so a run that cannot
resolve it waits until the base moves on. To try again sooner, delete
that file and put `db:done` back on the issue. Remove `db:done` from an
issue to stop the factory watching its PR.

## Reviewing a finished pull request

Review the factory's PR as you would anyone's: comment on its lines and
submit the review, or comment on the PR. Each poll checks the PRs of
`db:done` issues for feedback from a user in `FEATURE_AUTO_ALLOW`, newer
than what it has seen (`poll/review-<repo>-<pr>` in the lead's state):

- a submitted review with a body, an inline comment, or a PR comment
  counts. An approval with no body does not, so approving starts nothing;
- the worker's own comments end with `<!-- software-factory -->` and never
  count, so a factory that uses your account does not answer itself.

New feedback starts a **review run**: the issue moves to `db:building`,
taking a run slot, and the run works in the issue's kept box, with the
context of the run that built the PR (a fresh box if it's gone). The lead
puts your words in the box (`pr-review/<run>/feedback.md`), then:

1. `address` makes each change you asked for as new commits on top of the
   pushed branch (never rewriting it), and answers every item by its id.
   Where it thinks a request is a mistake, it says why and leaves the
   code for you to decide. The `review-addressed` check requires an answer
   for each item, a committed clone and a passing verify.
2. `code-review` runs the feature workflow's four code reviewers over the
   branch, with `code-fix` after each round, as in a feature run.
3. `respond` pushes (a plain push: the branch only gained commits) and
   answers each inline comment in its thread and the rest in one PR
   comment. The `review-responded` check requires the branch pushed.

On a pass the issue goes back to `db:done`, and the poll watches the PR
again. Feedback you leave while a run is working starts the next run once
it finishes. A failure gets `db:failed`; put `db:done` back to have the
poll watch the PR again. A PR the lead first sees (one finished before
this feature) is watched from what is already on it; a run that finishes
now records its PR's reviews so far, so the ADR review never counts.

### What the lead handles that Gas City needed extra parts for

- **Usage limits.** When a turn ends, the lead reads the worker's
  transcript. On a limit message it sleeps until the reset plus
  `FACTORY_LIMIT_GRACE`, then tells the worker to carry on. This uses the
  wake script's parser (`lib/limits.sh`).
  - A turn that ends on another API error is retried with backoff.
  - A reviewer lane that hits a limit waits for the reset and runs again.
- **Quiet turns.** If the worker's terminal sits quiet for
  `FACTORY_TURN_IDLE` (30m) without ending its turn, the lead nudges it, up
  to `FACTORY_MAX_NUDGES` times, then fails the phase.
- **Questions.** A worker that needs a person's decision records it
  (`feature.needs_human`) and stops the phase rather than asking in the
  chat. If it asks in the chat anyway (`blocked`), the run is tagged
  `feature.status=needs-input` and waits, however long it takes, for you
  to answer it in the box (`discobox attach <box>`). Permission prompts
  wait the same way: worker boxes set
  `CLAUDE_CODE_DISABLE_DANGEROUS_RM_TIMEOUT=1`, so Claude Code does not
  refuse them after 2 minutes. A recorded decision ends the run: the
  worker asks the question in a new, ordinary comment on the issue (no
  status line or marker, so it reads like a teammate asking and notifies
  the issue's participants), the issue is labelled `db:needs-info`, and the
  box is stopped. The intake's `needs_info` questions, and a bug that would
  not reproduce, are asked the same way. Answer on the issue and add
  `db:build` again: the rerun reuses the stopped box, and intake reads your
  answer. The lead never nudges a box that is waiting on a person.
- **Restarts.**
  - A restarted lead (or a killed driver) resumes from `state.json`. A phase
    already typed in is awaited, not typed again.
  - `discobox wait` counts from the last input, so a turn that ended while
    the lead was down is still seen.
  - Reviewer lanes whose review already exists are not rerun.
- **No stall detector.** Nothing kills a worker mid-turn. A box only sleeps
  when it is idle, and the lead's own box holds a keepalive lease.

### What changed on purpose

- **The run lock is gone.** One box per issue, and the lead refuses a second
  run for an issue that already has one.
- **The workspace is the box's clone.** There are no jj workspaces or git
  worktrees, and nothing to clean up on disk.
  - jj still works: with `FEATURE_VCS=auto` and `FACTORY_INSTALL_JJ=1`, the
    lead installs jj with brew, and intake runs `jj git init --colocate` in
    the clone.
- **Run state is `$HOME/feature-run/run.json` in the worker box.** It
  replaces bead metadata. The keys keep their `feature.*` names.
- **Publish has a check** (`publish-recorded`). Gas City's publish step
  didn't need one, because closing its bead was the signal.
- **No `gc mail` summary.** The sticky issue comment and the result label
  are the notification. `discobox ls --tag feature.run` and
  `bin/factory status` show the rest.
- **Not migrated:** the judge diagnostics order (`judge-diagnose.sh`). It
  checked the gc check sandbox's Keychain access, which no longer exists.

## Starting it

Not done yet. When you want to:

1. **Make this directory the lead's source.** A box gets committed history
   only (a directory with no repository is copied in whole). Commit this
   directory, and push it if you want the lead to track a remote.
2. **Create the two project secrets** the workers are given:
   ```sh
   discobox secret create factory-github ...     # a GitHub token (a bot account is best)
   discobox secret create factory-typesafe ...   # the TypeSafe API key
   ```
3. **Create the lead box.** `bin/start-lead` prints the command; run it with
   `--yes`:
   ```sh
   discobox run -d -H claude-code --discobox-api --tag factory.lead .
   discobox rename <the new box> software-factory
   ```
   - With the beta channel (`brew install discobox-ai/tap/discobox-dev`),
     run `DISCOBOX=discobox-dev bin/start-lead --yes`, and use
     `discobox-dev` for the commands below. Inside the boxes nothing
     changes: their `discobox` comes from whichever server you run.
   - Detach from the lead's shell rather than exiting it. Since discobox
     v0.20.0, a box powers down when its primary terminal's shell exits,
     and the factory stops with it.
   - The lead is still a script. The `claude-code` harness gives the box an
     idle Claude session, the [manager](#the-manager-session).
   - `.discobox/services/10-factory.sh` starts `bin/factory serve` at boot.
4. **Ask for the lead's credentials.** In the lead box's shell, run
   `bin/request-access`, then approve both requests in the console's inbox
   (F4):
   - GitHub use, `roles/github-lead.json`: reading issues and moving labels.
   - GitHub delegation, `roles/github-worker.json`: what the lead binds to
     each worker. It includes replying in a PR's review threads, for ADR
     review; a lead approved before that was added needs this delegation
     approved again.
   - TypeSafe delegation: `api.typesafe.ai` only.
5. **Decide whether to keep the Gas City poller.** The two factories use
   different labels (`gc:build` and `db:build`), so they can run side by
   side: label an issue for whichever one should build it. Never give one
   issue both labels. Turn the Gas City poller off when you are done with
   it (remove `orders/feature-from-issue-poll.toml` from `my-city`, or
   empty its `FEATURE_AUTO_RIGS`).

### From GitHub, on another computer

No clone needed: `discobox run` cuts a box from a GitHub repository, and
the lead gets whatever is pushed to `main`.

- **If that computer uses the same discobox server** (as a remote), the
  lead already runs there; reach it by name, as below. Nothing to create.
- **If it has its own server:**
  1. Create the two project secrets there (step 2 above). That server also
     needs GitHub access to clone this private repository.
  2. Create the lead box from GitHub, then name it:
     ```sh
     discobox run -d -H claude-code --discobox-api --tag factory.lead --description "Software factory lead: polls build labels and drives worker boxes" thedadams/software-factory
     discobox rename <the new box> software-factory
     ```
     On discobox v0.20.0 and later, `--name software-factory` on `run`
     replaces the rename. With the beta channel, use `discobox-dev`.
  3. Ask for the lead's credentials (step 4 above).

Run only one lead for a set of repositories. Each lead keeps its runs,
parked ADR reviews included, in its own box, so a second one knows nothing
of the first one's runs. Two leads polling at once can also both pick up
the same `db:build` issue. Before starting a lead somewhere else:
- let the old lead's runs finish, or close their issues and PRs;
- stop the old lead: `discobox stop software-factory`.

Once it's running:

```sh
discobox exec software-factory -- bin/factory status        # every run
discobox exec software-factory -- bin/factory log <run-id>  # one run's driver log
discobox ls --tag feature.run                              # the worker boxes
discobox capture <box>                                     # what a worker shows
discobox exec software-factory -- bin/factory start https://github.com/libarrie/libarrie/issues/12
discobox exec software-factory -- bin/factory start https://github.com/libarrie/libarrie/issues/13 --workflow bugfix
discobox exec software-factory -- bin/factory pause "upgrading"   # stop polling and starting drivers
discobox exec software-factory -- bin/factory start                 # carry on
```

`pause` leaves a marker, `$FACTORY_STATE/paused`, that `serve` checks on
every tick. While it is there the lead polls no labels and starts no
drivers, neither for new runs nor to restart a run whose driver died.
Drivers that are already running carry on to their end, so to bring the
factory fully to rest, pause it and wait until `bin/factory status` shows
no run moving. A bare `start`, with no issue, removes the marker. The
marker outlives a reboot. `serve` keeps the box's
keepalive while paused.

### The manager session

The lead box's Claude session is yours to chat with: ask why a run is
stuck, have it read logs and worker screens, or have it start runs. It
costs nothing until you type to it. Open it with `discobox attach
software-factory`, and detach with Ctrl-A d; exiting it powers the box
down and stops the factory. At boot the lead's service links `manager.md`
to `/workspace/CLAUDE.md`, which briefs the session on the factory: where
its state is, its commands, and to ask before changing anything. It never
edits the checkout, because the lead updates with `git pull --ff-only`.

A lead created with the `shell` harness gets the manager by switching
harness. Let its runs reach a quiet point first (parked, or between
phases), since the box stops:

```sh
discobox stop software-factory
discobox admin box update software-factory --harness claude-code
discobox start software-factory
```

## Settings

All settings are in `factory.env`. A variable already set in the
environment wins.

| Setting | Default | Was |
|---|---|---|
| `FEATURE_AUTO_REPOS` | `libarrie/libarrie` | `FEATURE_AUTO_RIGS` (rig names) |
| `FEATURE_AUTO_ALLOW`, `_MAX_ACTIVE`, `_PR_MODE` | `thedadams`, `3`, `ready` | unchanged |
| `FEATURE_FORKS` | empty | new: `UPSTREAM=FORK` pairs, comma-separated; see [Forks](#forks) |
| `FEATURE_ADR_REVIEW` | `always` | new: `always` or `never`; see [ADR review](#adr-review) |
| `FEATURE_AUTO_BUG_LABEL` | `bug` | new: an issue with this label too runs the bugfix workflow; empty means always the feature workflow |
| `FEATURE_AUTO_LABEL_PREFIX` | `db` | was `gc`: separate labels, so the two factories never take each other's issues |
| `FACTORY_POLL_INTERVAL` | `900` | the order's `interval = "15m"` |
| `FEATURE_VERIFY_COMMAND`, `FEATURE_BASE_BRANCH`, `FEATURE_REQUIRED_LABELS`, `FEATURE_ISSUE_COMMENTS`, `FEATURE_VCS` | empty, empty, empty, `true`, `auto` | the formula's vars |
| `FEATURE_VERIFY_EACH_COMMIT` | `1` | `feature-from-issue.env`; commits that change only the run's ADR are skipped |
| `FEATURE_VERIFY_TIMEOUT` | `1800` | new: the limit on each run of the verify command (the tip, and each earlier commit) |
| `FEATURE_JUDGE`, `FEATURE_JEV_MODEL`, `FEATURE_JUDGE_ACCEPT`, `_REJECT`, `_FALLBACK_MODEL` | `auto`, `jev-1.14.0`, `0.8`, `0.2`, `haiku` | unchanged |
| `FACTORY_HARNESS`, `FACTORY_POOL` | `claude-code`, project default | new: the worker box (its size is the pool's) |
| `FACTORY_GITHUB_SECRET`, `FACTORY_TYPESAFE_SECRET` | `factory-github`, `factory-typesafe` | new: project secret names (empty binds none) |
| `FACTORY_REVIEW_MODEL` | Claude Code's default | new: the reviewer lanes |
| `FACTORY_LIMIT_GRACE`, `FACTORY_LIMIT_FALLBACK` | `120`, `18300` | `SESSION_WAKE_GRACE`, `_FALLBACK` |
| `FACTORY_TURN_IDLE`, `FACTORY_MAX_NUDGES` | `30m`, `6` | `SESSION_WAKE_IDLE` (15m), `_MAX_NUDGES` |
| `FACTORY_CHECK_TIMEOUT`, `FACTORY_LANE_TIMEOUT` | `21600`, `3600` | the checks' `timeout`: a backstop for a whole check, which may verify many commits |

### Forks

Some repositories want changes from a fork, not branches on the
repository itself. List them in `FEATURE_FORKS`, for example
`obot-platform/obot=thedadams/obot`. For those runs:

- the worker's GitHub binding (`roles/github-worker.json`) also allows
  pushing to the fork, through its `push_owner` and `push_repo`
  parameters; for every other repository they are the repository itself;
- the worker pushes through a `push` remote, the fork, and opens the PR on
  the upstream from `<fork owner>:<branch>`. The base branch still comes
  from `origin`;
- the workspace check refuses a `push` remote that is not the fork, and
  the ADR publish check looks for the branch there.

The fork must already exist, and the factory's GitHub token must be able
to push to it. After changing `FEATURE_FORKS`, run `bin/request-access`
again: the lead may only hand workers what it was delegated.

## Assumptions to confirm on the first real run

Each of these comes from the discobox docs and source, not from running it.
Each one is used in one place, `lib/box.sh`, so a wrong one is a one-line
fix there.

1. **`discobox run -d -o json` prints the new box's id as `.id`.** If it
   doesn't, `box_create` finds the box by its `feature.run_id` tag instead.
2. **A box created with no prompt starts its Claude session idle,** ready
   for `discobox send`. The first `discobox wait` waits for it with
   `idle=20s`.
3. **`discobox exec` keeps stdout and stderr apart when piped,** since no
   PTY is allocated. The checks' complaints are read from stderr.
4. **A usage limit ends the turn** as `finished` or with a `StopFailure`
   hook, and the transcript's last assistant entry holds the limit message
   (`isApiErrorMessage`). The lead waits on both.
5. **The service has the lead box's discobox API access and credentials.**
   `serve` loads them with `discobox-access env` on every tick, and keeps
   retrying, with a log line, until `discobox ls` works.
6. **`gh issue edit --add-label/--remove-label` uses the
   `addLabelsToLabelable` and `removeLabelsFromLabelable` mutations** that
   `roles/github-lead.json` allows. If gh uses `updateIssue` instead, add it
   there, knowing it also allows editing titles and bodies.
7. **`discobox send-key <box> Escape` dismisses a question on screen.**
   v0.19.5 lists `Escape` as a key name, so only its effect is unconfirmed.
8. **Copied skills keep their files.** `run-state` is run with `bash`, so a
   lost executable bit doesn't matter.

## Tests

```sh
bash tests/checks.test.sh   # the check gates (ported from Gas City)
bash tests/poll.test.sh     # the label poller (ported)
bash tests/drive.test.sh    # whole runs against a stub discobox
```

What `drive.test.sh` exercises:
- **A full run:** intake through report.
- **Usage limits:** a limit in the plan phase, waited out.
- **Review rounds:** a design review round that forces a second one.
- **Retries:** a failed build check whose complaint the next attempt reads.
- **Stops:** a `needs_info` intake stopped at the gate.
- **Reruns:** a rerun that reuses the kept box.
- **Questions:** a question answered in the box; a question that waits
  long for its answer, with no time limit; a worker that records a decision
  for a person.
- **Labels:** a manual run whose labels are left alone.
- **ADR review:** a run that parks for review, revises after a round of
  feedback (back through the design reviewers), parks again, then
  implements once approved. `poll.test.sh` covers what resumes a parked
  run: whose feedback and labels count, capacity, and closed PRs.
- **PR reviews:** a review run in the issue's kept box: the person's
  feedback reaches the worker, the change is code reviewed and pushed.
  `poll.test.sh` covers what starts one: whose feedback counts, the
  worker's own answers, and closed PRs.
- **Bug fixes:** a full bugfix run, including a reproduction that doesn't
  show the bug at first; a fix that edits the frozen reproduction; a bugfix
  run that doesn't reuse a feature run's kept box.
