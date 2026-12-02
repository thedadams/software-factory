# Phase: adr-revise

A person reviewed the ADR. The lead has put their new reviews and comments
in `<feature.run_dir>/adr-review/round-<n>/feedback.md`, where `<n>` is
`feature.adr.round`, and the ids of the items to answer in `ids.txt` in
the same directory. Only what an allowlisted person wrote reaches you.

Read `run.json`, the feedback, the ADR (`feature.adr_path`), the plan
(`feature.plan_path`), and the earlier rounds in
`<feature.run_dir>/adr-review/`. The code is in `feature.work_dir`; do not
edit it in this phase.

## 1. Revise

- The person's decisions win. Where they ask for a different decision,
  make it, in the ADR and in the plan, so the two still agree.
- Where they ask a question, answer it, and change the ADR if the answer
  belongs there.
- Where you think a request is a mistake (it breaks something, or
  contradicts the issue or an earlier decision of theirs), do not quietly
  ignore it or quietly follow it: say why in your answer, propose an
  alternative, and leave the ADR as it is on that point so they can
  decide.
- Edit `<feature.run_dir>/adr.md`, never the copy in the clone. The
  adr-publish phase copies it over.

## 2. Answer

Write `<feature.run_dir>/adr-review/round-<n>/response.md`: one section
per line of `ids.txt`, headed with that item's kind and id (for example
`## review-comment 1234`), with your answer and what changed in the ADR.
The check refuses a response that leaves an id unanswered. Write it for
the person: direct and short. The adr-publish phase posts the answers.

## 3. Record and end

```sh
rs set feature.step.adr-revise=pass
```

The lead then puts the revised plan and ADR through the design reviewers
again, then the adr-publish phase hands it back to the person.
