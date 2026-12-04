# Phase: report

This phase runs after the run has settled, whether it passed or failed. It
always ends with `feature.step.report=pass`. Every action here must be safe
to repeat.

The lead's message gives the outcome (`pass` or `fail`) and, for a failure,
the phase that failed and why. `run.json` says how far the run got. If there
is no `run.json` or no `feature.run_dir`, intake never finished: write
nothing and end your turn.

The lead handles the issue's labels and the box itself (archived on a pass
with a PR, stopped and kept otherwise). You write the report and the issue
comment.

## 1. Write `<feature.run_dir>/report.md`

Include:

- the outcome
- the stop reason (`feature.stop_reason`, or the failing phase from the
  lead's message and the last values of `feature.design_review.verdict`,
  `feature.code_review.verdict`, `feature.verify.status`, and
  `feature.repro.last_exit`)
- the root cause and the fix's classification
  (`feature.fix.classification`), from the plan, when it got that far
- the branch and PR URL, and this box's address (`$DISCOBOX_ADDRESS`)
- review round counts
- how each review verdict was judged (`feature.design_review.verdict.judged`
  and `feature.code_review.verdict.judged`: lane, decision, judge, and
  probability) and the intake consistency judgment
- the paths of the intake, reproduction (`feature.repro.notes_path` and
  the script), plan, last review round, verify log, and last reproduction
  log (`feature.repro.last_log`) artifacts, and of `<feature.run_dir>/checks.log`
- if any judgment is `self` or `none`, why: quote the "jev skipped",
  "llm judge failed", and "no judge available" lines from `checks.log`
  rather than guessing

## 2. Sticky status comment

Post one only if `feature.issue_comments` is `true`. Never post one when
the intake verdict is `security_sensitive` or `wrong_repo`.

When the run stopped because it needs answers from a person, skip
this step: post the questions as an ordinary new comment (step 3), and
leave any status comment as it is. That is when:

- a person must decide something (`feature.needs_human`, or the lead's
  message says so);
- the intake verdict is `needs_info`;
- the reproduce phase could not reproduce the bug.

Keep exactly one comment per issue, shared with the feature workflow, so a
rerun of either updates the same comment. It is marked with
`<!-- feature-factory:feature-from-issue -->`. A run from the Gas City
version marked it `<!-- gc:feature-from-issue -->`; treat that marker as
the same comment.

```sh
gh api "repos/<feature.repo>/issues/<feature.issue_number>/comments" --paginate \
  --jq '.[] | select(.body | contains("<!-- feature-factory:feature-from-issue -->") or contains("<!-- gc:feature-from-issue -->")) | .id'
```

If that finds a comment, update it with
`gh api -X PATCH repos/<repo>/issues/comments/<id> -F body=@<file>`.
Otherwise create it with
`gh issue comment <feature.issue_url> --body-file <file>`.

Keep the status comment short:

- the outcome in one line
- the PR link, when there is one
- for `too_large`, the suggested split
- for `duplicate` or `already_fixed`, the reference
- for `not_a_bug`, why, in one line

## 3. Questions comment

Only when step 2 sends you here, and only if `feature.issue_comments`
is `true`. Post a new comment with
`gh issue comment <feature.issue_url> --body-file <file>`, never by
editing an old one: an edit notifies nobody. Write it
the way a teammate would ask on the issue:

- no heading, status line, run id or "feature factory" preamble, and no
  hidden marker;
- start straight in with what you need, for example "Before I build
  this, I need a couple of answers:", then the questions as a short list.
  For a decision, give each question word for word with the options as
  you see them; for `needs_info`, the intake's open questions; for a
  bug that would not reproduce, what you tried and what would let you
  reproduce it;
- end with one line on how to continue: once these are answered, add the
  `<the build label>` label again (the lead's message names it).

## 4. End

Record `feature.report_path=<run_dir>/report.md` and
`feature.step.report=pass`, and end your turn.
