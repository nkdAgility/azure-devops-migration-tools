---
name: speckit-engineering-checks-auto-approve
description: Approve a Bug's spec automatically when nothing in it needs the operator
compatibility: Requires spec-kit project structure with .specify/ directory
metadata:
  author: nkdAgility
  source: engineering-checks:commands/auto-approve.md
  version: 0.1.0
---

# Automatic approval

If `autoApprove` in `.specify/memory/workflow.json` does not cover this item's type, write "Automatic approval is not switched on for <type>." and stop.

Otherwise start a subagent on the `fable` model. Give it the item's assessment (`specs/<id>-<name>/assessment.md`), its Reproduction, Cause and Proposed fix, and the repo's rules: its architecture rules, constitution, policies and agent rules files. Never give it your own reasoning. Ask it whether the proposed fix fixes the cause within the item's scope, and to write `Verdict: approve` or `Verdict: refer` and `Confidence: N%` to `.specify/reviews/fable-spec.md`.

Then run `pwsh -NoProfile -File .specify/extensions/engineering-checks/scripts/auto-approve.ps1 -Id <id> -Gate Spec -Assessment .specify/reviews/fable-spec.md -Spec <the assessment>` and write what it printed. Ask the operator nothing here. If it did not approve, the move to Specified stops the run, and the worker brings the spec to the operator with the conditions it named.
