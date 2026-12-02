# Phase: intake

Decide whether this issue reports a bug that can be fixed now. Do not change
any code in this phase, and do not try to reproduce the bug yet: the
reproduce phase does that.

## 1. Set up the run

```sh
rs() { bash "<this skill's directory>/run-state" "$@"; }
rs init
RUN_DIR=$HOME/feature-run
WORK=$(jq -r '.sources[] | select(.slug == "primary") | .target' /etc/discobox/sandbox.json)
cd "$WORK"
```

- The issue is `$FEATURE_ISSUE_URL`. Parse `<owner>`, `<repo>` and
  `<number>` from it.
- Required labels are `$FEATURE_REQUIRED_LABELS` (empty means none).
- Choose the version control tool, `VCS`, from `$FEATURE_VCS`:
  - `jj` or `git`: use it as given.
  - `auto`: use `jj` when `command -v jj` succeeds. The clone is a git
    repository, so for jj run `jj git init --colocate` in `$WORK` first
    (it is safe to repeat). Otherwise use `git`.

If this box ran this issue before (`run.json` already has
`feature.needs_human` or a `needs_info` verdict), the run stopped to ask a
person. Read the issue's comments since then for the answer, and build on
it. Clear the old question with `rs set feature.needs_human=`.

## 2. Read the issue and its context

```sh
gh issue view "$FEATURE_ISSUE_URL" \
  --json number,title,body,labels,state,author,comments,url > "$RUN_DIR/issue.json"
gh repo view --json nameWithOwner -q .nameWithOwner   # run inside $WORK
```

Look for duplicates and prior work with `gh issue list --state all --search`
and `gh pr list --state all --search` using the issue's key terms. Read
enough of the code to judge whether the bug is real, whether it is already
fixed on the base branch, and roughly where it lives.

## 3. Choose exactly one verdict

| Verdict | When |
|---|---|
| `ready_to_build` | An open bug report whose expected and actual behavior are clear enough to reproduce and fix without guessing, and whose fix fits in one reviewable PR |
| `wrong_repo` | The clone's repository (`gh repo view`) is not `<owner>/<repo>` (compare case-insensitively) |
| `closed` | The issue is not open |
| `missing_label` | Required labels are set and the issue carries none of them |
| `security_sensitive` | The issue reports a vulnerability. Never build it in public |
| `not_a_bug` | A feature request, a question, or the software working as designed. Say which |
| `duplicate` | Another open issue or PR covers it. Name it |
| `already_fixed` | The base branch no longer has the bug. Cite the commit or code |
| `too_large` | The fix needs several PRs. Suggest how to split it |
| `needs_info` | Anything you would have to guess about. List the questions |

When unsure between `ready_to_build` and `needs_info`, choose `needs_info`.
Never ask a human in this phase. Record the questions instead.

## 4. Write `$RUN_DIR/intake.md`

Use these sections, in this order:

- `## Verdict`: the verdict and a one-line reason.
- `## Summary`: the bug, in your own words.
- `## Expected behavior`: what should happen, and where that is stated
  (the issue, docs, tests, or the code's evident intent).
- `## Actual behavior`: what happens instead, with any error output from
  the issue.
- `## Steps to reproduce`: as the issue gives them, plus the version,
  platform, or input they depend on. Mark anything you inferred with
  `(inferred)`.
- `## Acceptance criteria`: a numbered list of testable statements, the
  first being that the steps above now give the expected behavior.
- `## Out of scope`
- `## Open questions`: write `None` when there are none. A question about
  which behavior is correct blocks fixing; a question about how to fix it
  does not.
- `## Related`: duplicates, prior issues and PRs, suspect code paths.
- `## Size`: rough files touched and risk level.

## 5. Record and end

Set these in one `rs set` call. Quote every value.

- `feature.vcs=<jj|git>`
- `feature.run_dir=<RUN_DIR>`
- `feature.issue_url=$FEATURE_ISSUE_URL`
- `feature.repo=<owner>/<repo>`
- `feature.issue_number=<number>`
- `feature.issue_title=<title>`
- `feature.intake.verdict=<verdict>`
- `feature.intake.path=<RUN_DIR>/intake.md`
- `feature.pr_mode=$FEATURE_PR_MODE`
- `feature.issue_comments=$FEATURE_ISSUE_COMMENTS`
- `feature.stop_reason=intake:<verdict>: <one line>`, only when the verdict
  is not `ready_to_build`
- `feature.step.intake=pass`

A negative verdict is still a successful intake: the lead's gate stops the
run.

The check after this phase independently judges whether `ready_to_build` is
consistent with your `## Open questions`. If a question blocks fixing,
the verdict is `needs_info`.
