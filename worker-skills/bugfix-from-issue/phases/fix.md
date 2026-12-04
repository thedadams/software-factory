# Phase: fix

Read `run.json`, then `cd <feature.work_dir>`. All work happens in this
clone, on `feature.branch`. Use `feature.vcs` (`jj` or `git`) for all
version control.

## Before you start

- Read `feature.plan_path` (approved), `feature.intake.path`,
  `feature.repro.notes_path`, and every file in `feature.conventions`.
- Put the clone back on the branch, if the reproduce phase moved it to the
  base:
  - jj: `jj new <feature.branch>` when that bookmark exists; otherwise the
    clone is already on `<feature.base_branch>@origin`, where the fix
    starts.
  - git: `git checkout <feature.branch>`.
- If `feature.repro.last_exit` is `1` from a failed fix check, the bug
  still reproduced on your last attempt; read `feature.repro.last_log`.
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

## Fix it

- Make the plan's `## Fix`, and follow the skill's rule of the fix. For a
  `minimal` fix (`feature.fix.classification`), change as few lines and
  files as you can: no refactoring, renaming, reformatting, or cleanup
  beside it, however tempting. For a `design_flaw` fix, correct the flaw
  the plan names, everywhere it names it, and nothing more.
- Deviate from the plan only when it turns out to be wrong, and record each
  deviation and its reason.
- Add the regression test from the plan's `## Test plan` to the
  repository's own suite. It must fail without your fix and pass with it:
  check this by running it with the fix reverted.
- Update the changelog where this repo keeps one. Touch docs and help text
  only if the bug was in them.
- Match existing patterns and naming, handle errors the way the codebase
  does, and leave no dead code, debug output, or stray TODOs. Never
  hardcode secrets.
- Never edit the reproduction in `<feature.run_dir>/repro/`. It is frozen,
  and the check refuses a changed one. If it is wrong, stop the phase for a
  person and say why.

## The bug must be gone

Run the reproduction from the clone's root after the fix:

```sh
bash -lc 'bash "$1"' _ "$(rs get feature.repro.path)"; echo "exit $?"
```

It must exit 0. The check runs it too, after the verify command, and does
not take your word for it.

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
- Usually the fix and its regression test are one commit. Use the repo's
  commit message style; if it has none, use Conventional Commits
  (`fix(scope): summary`, at most 50 characters).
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

- `## Changes`: what changed and where, and the size of the diff (files
  and lines).
- `## Root cause`: one line, and how the change addresses it.
- `## Regression test`: the test, and the evidence that it fails without
  the fix.
- `## Acceptance criteria`: each AC and the test or evidence that proves it.
- `## Verification`: the verify command and the reproduction, and their
  results.
- `## Deviations from plan`

Then `rs set feature.implementation_summary_path=<path> feature.step.fix=pass`.
