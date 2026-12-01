# Phase: intake

Decide whether this issue is a feature or enhancement that can be built now.
Do not change any code in this phase.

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
enough of the code to judge whether the feature already exists and how big
the change is.

## 3. Choose exactly one verdict

| Verdict | When |
|---|---|
| `ready_to_build` | An open feature or enhancement whose intent and acceptance criteria are clear enough to build without guessing, and that fits in one reviewable PR |
| `wrong_repo` | The clone's repository (`gh repo view`) is not `<owner>/<repo>` (compare case-insensitively) |
| `closed` | The issue is not open |
| `missing_label` | Required labels are set and the issue carries none of them |
| `security_sensitive` | The issue reports a vulnerability. Never build it in public |
| `not_a_feature` | A bug report, a question, or nothing to build |
| `duplicate` | Another open issue or PR covers it. Name it |
| `already_implemented` | The behavior already exists. Cite the code |
| `too_large` | Needs several PRs. Suggest how to split it |
| `needs_info` | Anything you would have to guess about. List the questions |

When unsure between `ready_to_build` and `needs_info`, choose `needs_info`.
Never ask a human in this phase. Record the questions instead.

## 4. Write `$RUN_DIR/intake.md`

Use these sections, in this order:

- `## Verdict`: the verdict and a one-line reason.
- `## Summary`: what the user wants and why, in your own words.
- `## Acceptance criteria`: a numbered list of testable statements. Take
  them from the issue. Mark anything you inferred with `(inferred)`.
- `## Out of scope`
- `## Open questions`: write `None` when there are none.
- `## Related`: duplicates, prior issues and PRs, relevant code paths.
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
consistent with your `## Open questions`. If a question blocks building,
the verdict is `needs_info`.
