# PR description shape: Why, What changed, How to review

**Decision:** PR bodies carry the issue link on the first line, then three H3 sections: `### Why`, `### What changed` (ending in an optional bold **Gotchas:** line), and `### How to review` (verified, not verified, where to look closely). The rule lives in `home/.agents/rules/workflow.md`; `issue-sweep` repeats it in `references/stage-prompts.md` and `scripts/workflow.js`.

## What it replaced

Four sections: Problem, Motivation, Proposed Solution, Feedback.

- **Problem and Motivation overlapped.** Both answer "why", so authors split one idea across two headings or repeated it.
- **"Proposed Solution" named a finished diff a proposal**, a holdover from RFC templates (Summary / Motivation / Detailed design).
- **"Feedback" read two ways**: feedback received or feedback requested.
- **Verification had no home.** `issue-sweep` folded it into Proposed Solution, where it got buried.

## Why this shape

It follows what the common conventions share:

- [Google eng-practices](https://google.github.io/eng-practices/review/developer/cl-descriptions.html): a description says what changed and why, with known drawbacks and background in the body.
- The Summary / Test Plan pair common in open-source templates ([survey](https://hackernoon.com/a-domain-by-domain-tour-of-pull-request-templates-in-open-source)).
- Kubernetes-style "What this PR does / why we need it", plus reviewer notes in some variants ([template](https://sources.debian.org/src/python-kubernetes/30.1.0-3/.github/PULL_REQUEST_TEMPLATE.md)).

One "why" section removes the overlap. Putting verified next to not-verified tells the reviewer where their attention pays off.

## Parked decisions

- **Gotchas is opt-in.** Required lines collect "Gotchas: none" filler. Write it when anything is non-obvious, ordering-dependent, a migration, or deliberately skipped.
- **No separate Testing section.** "Verified / not verified" already does what a Test Plan does, and keeping it beside "look closely at" is the point of the shape.
