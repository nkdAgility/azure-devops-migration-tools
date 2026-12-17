---
name: speckit-workflow-gates-auto-approve
description: Approve a Bug's spec automatically when nothing in it needs the operator
compatibility: Requires spec-kit project structure with .specify/ directory
metadata:
  author: nkdAgility
  source: workflow-gates:commands/auto-approve.md
  version: 0.0.0
---

# Automatic approval

If `autoApprove` in `.specify/memory/workflow.json` does not cover this item's type, write "Automatic approval is not switched on for <type>." and stop.

Otherwise, and only before the gate has been shown to the operator, start a subagent on the `fable` model. Give it exactly what the gate judges, with its hash: at the WP gate the item record (`specs/<id>-<name>/item.md`); at the spec gate the spec or assessment, with the Reproduction. Give it also the repo's rules (architecture rules, constitution, policies and agent rules files). Never give it your own reasoning, other items' files or reviews, or anything under `.specify/reviews/`. The item's own documents are part of the item, never another system, and its tests are part of the system they test. A question the item already answers is not open. Ask it whether the proposed fix fixes the cause within the item's scope, and to write `Verdict: approve` or `Verdict: refer` and `Confidence: N%` to `.specify/reviews/fable-<gate>.md`.

Then run `pwsh -NoProfile -File .specify/extensions/workflow-gates/scripts/auto-approve.ps1 -Id <id> -Gate <WP|Spec> -Assessment .specify/reviews/fable-<gate>.md` and write what it printed. Ask the operator nothing here. If it did not approve, the move to Specified stops the run, and the worker brings the spec to the operator with the conditions it named.
