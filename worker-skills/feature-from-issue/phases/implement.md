# Phase: implement

Read `run.json`, then `cd <feature.work_dir>`. All work happens in this
clone, on `feature.branch`. Use `feature.vcs` (`jj` or `git`) for all
version control.

## Before you start

- Read `feature.plan_path` (approved), `feature.intake.path`, and every
  file in `feature.conventions`.
- If there is an ADR (`feature.adr.repo_path`), a person reviewed and
  approved it. Read it, and the review rounds in
  `<feature.run_dir>/adr-review/`. The implementation must follow it.
  Never edit the ADR: the check refuses a changed one. If building it
  shows that the approved decision cannot work, stop the phase for a
  person (see the skill's "When a person must decide") and say what
  breaks, rather than deviating from it.
- If `feature.verify.status` is `fail`, an earlier attempt did not pass the
  build gate. Read `feature.verify.last_log` first and fix what it reports.
  The gate's message is also in this phase's feedback file. If
  `feature.verify.failed_commit` is set, the tip built but that earlier
  commit did not build on its own. Fix it in that commit, not in a new one.
- If the working-copy change is described `feature-check: verifying ...`,
  a build check was interrupted while it had an earlier commit checked
  out. Follow the recovery steps in that description before anything else.
- If there are already commits from an earlier attempt, build on them. Do
  not start over.

## Build it

- Implement the plan's `## Changes`. Deviate only when the plan turns out
  to be wrong, and record each deviation and its reason. A deviation that
  contradicts the approved ADR is not allowed; stop instead.
- Add or update the tests named in the plan's `## Test plan`, so that every
  AC has a test that fails without your change.
- Update docs, changelog, and help text where this repo keeps them.
- Follow the design principles: make the smallest change that meets the
  ACs, match existing patterns and naming, handle errors the way the
  codebase does, and leave no dead code, debug output, or stray TODOs.
  Never hardcode secrets, and do no unrelated refactoring.

## Verify and commit

- Run `feature.verify_command` from the clone's root and repeat until it
  passes. The check after this phase runs the same command itself, and it
  does not take your word for it.
- Make every commit atomic and bisectable, so that `git bisect` can land on
  any of them:
  - Each commit is one self-contained change, and it builds and passes
    `feature.verify_command` on its own.
  - Keep a change's tests in the same commit as the change.
  - Order the commits so that none depends on a later one.
  - Make no "fix the previous commit", "wip", or "address review" commits.
    Fold such a fix into the commit it belongs to (jj: `jj squash --into
    <change>` or `jj absorb`; git: `git commit --fixup <commit>`, then
    `GIT_SEQUENCE_EDITOR=: git rebase -i --autosquash
    origin/<feature.base_branch>`).
  - Before you finish, run `feature.verify_command` on each commit, not
    just the last one (jj: `jj new <commit>`, run it, then `jj new
    <feature.branch>` and `jj abandon` the change you made to test in;
    git: `git checkout --detach <commit>`, then `git checkout
    <feature.branch>`). The check may do the same.
- Use the repo's commit message style; if it has none, use Conventional
  Commits (`feat(scope): summary`, at most 50 characters).
  - jj: `jj commit -m "<message>"` for each unit, then point the bookmark
    at the result with `jj bookmark set <feature.branch> -r @-`. Do this
    after every commit, and again after you squash or absorb into an
    earlier commit. jj tracks new files automatically, so delete stray
    files before you commit.
  - git: `git add` and `git commit` on `feature.branch`.
- Finish clean.
  - jj: `@` is empty, and `<feature.branch>` points at `@-`.
  - git: no uncommitted or untracked files.
- Never push, never rewrite commits that are already pushed (on `push`), and never
  touch the base branch. Folding fixes into earlier commits is only for
  commits that are not pushed yet.

## Record and end

Write `<feature.run_dir>/implementation-summary.md` with these sections:

- `## Changes`: what changed and where.
- `## Acceptance criteria`: each AC and the test or evidence that proves it.
- `## Verification`: the command and its result.
- `## Deviations from plan`

Then `rs set feature.implementation_summary_path=<path> feature.step.implement=pass`.
