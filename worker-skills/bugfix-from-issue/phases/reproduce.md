# Phase: reproduce

Show the bug happening on the unfixed base, in a script the checks can run
again after the fix. Do not fix anything in this phase, and do not change
the clone.

Read `run.json`, then the intake (`feature.intake.path`): its
`## Expected behavior`, `## Actual behavior` and `## Steps to reproduce`.
The clone is `feature.work_dir`. The verify command
(`feature.verify_command`) shows how the project builds and runs.

## 1. Start from the base

The reproduction must run against the code as it is on the base branch.

- If `feature.branch` has no commits yet (a fresh run), the clone is
  already there.
- If it has commits from an earlier run of this issue, move the clone to
  the base without touching them:
  - jj: `jj new <feature.base_branch>@origin`
  - git: `git checkout --detach origin/<feature.base_branch>`

  The fix phase goes back to the branch.

## 2. Reproduce it

Follow the issue's steps until you see the actual behavior with your own
eyes. Build what you need; use the project's own entry points (its CLI,
server, library API, or test runner) rather than reimplementing them.

If you cannot reproduce it, try the obvious variations (other inputs,
versions, platforms, configuration the issue hints at). If it still does
not show, stop: the run needs a person.

```sh
rs set "feature.needs_human=Could not reproduce: <what you tried, what happened, and what you would need to know>" \
  "feature.stop_reason=needs-human: cannot reproduce" feature.step.reproduce=fail
```

## 3. Write the reproduction script

Write `$RUN_DIR/repro/repro.sh`, with any files it needs beside it in
`$RUN_DIR/repro/`. Nothing goes in the clone.

- It runs with `bash`, from the clone's root, in a login shell, like the
  verify command. It builds what it needs first.
- **Its exit code is the result:**
  - `1`: the bug is present (it saw the actual behavior);
  - `0`: the bug is absent (it saw the expected behavior);
  - anything else: the script itself failed. Catch the project's own
    failures and map them to 1 only when they *are* the bug.
- It checks the specific symptom, not just "something failed": compare the
  output, exit code, or state with the expected behavior, and print what it
  saw.
- It is deterministic and quick, and leaves the clone as it found it.
  Temporary files go in `$(mktemp -d)`, never in `$RUN_DIR/repro/`.
- It must still be a fair test after the fix: it must exit 0 only because
  the expected behavior happens.

Run it now; it must exit 1. Then make sure the clone is unchanged (jj:
`jj diff` is empty; git: `git status --porcelain` is empty).

**The script is frozen once the check accepts it.** The fix phase and the
code review run it unchanged, and their checks refuse a reproduction that
was edited afterwards. Get it right now.

## 4. Write `$RUN_DIR/reproduction.md`

Use these sections, in this order:

- `## Steps`: what you did to see the bug, precisely enough for a person
  to repeat.
- `## Expected`: the expected behavior, from the intake.
- `## Actual`: what you saw, with output.
- `## Script`: what `repro.sh` does and how it tells the two apart.
- `## Notes`: what affects it (inputs, configuration, timing), and any
  first clue about where it lives in the code.

## 5. Record and end

```sh
rs set "feature.repro.path=$RUN_DIR/repro/repro.sh" \
  "feature.repro.notes_path=$RUN_DIR/reproduction.md" feature.step.reproduce=pass
```

The check after this phase runs the script itself, on the untouched base,
and passes only when it exits 1.
