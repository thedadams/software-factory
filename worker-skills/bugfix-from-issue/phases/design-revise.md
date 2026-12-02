# Phase: design-revise

The lead has just run three independent plan reviewers, each a fresh
headless Claude session in this box. `A` is the attempt number in the
lead's message. Read their reviews in
`<feature.run_dir>/design-review/attempt-<A>/`: `rootcause.md`,
`testing.md`, and `security.md`.

1. Write `<feature.run_dir>/design-review/attempt-<A>/synthesis.md`:
   - every blocker and major finding, deduplicated and ordered by risk
   - disagreements between reviewers, and your resolution
   - minor findings you accept or defer, with reasons
2. If any review has a blocker or major finding, revise
   `feature.plan_path` in place to resolve each one (the code is in
   `feature.work_dir`), and append a `## Revision <A>` section to
   `synthesis.md` listing what changed. If there are none, you may still
   apply minor improvements to the plan. If you change
   `## Classification`, record the new `feature.fix.classification` too.
   A reviewer asking for more change than the bug needs is not a reason to
   grow the fix; say so in the synthesis.
3. Record `feature.step.design-revise=pass` and end your turn.

You do not record a verdict, and you do not edit the reviews. The lead's
check judges the reviews themselves: when any review in this round has open
blocker or major findings, another round reviews your revised plan.
