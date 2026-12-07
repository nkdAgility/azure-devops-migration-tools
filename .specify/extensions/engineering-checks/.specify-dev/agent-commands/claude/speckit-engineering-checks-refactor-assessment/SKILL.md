---
name: speckit-engineering-checks-refactor-assessment
description: 'Spec bar for a Product Backlog Item: Refactor assessment'
compatibility: Requires spec-kit project structure with .specify/ directory
metadata:
  author: nkdAgility
  source: engineering-checks:commands/refactor-assessment.md
  version: 0.1.0
---

# Refactor assessment

For the item in `.specify/items/current.json` and its current spec and plan:

What existing code this change touches that should be refactored first or alongside, what each refactor buys, and what it costs. Say plainly if none is worth doing.

$ARGUMENTS

Write it to the item's record (`specs/<number>-<name>/item.md`) as a section headed `## Refactor assessment`. Put each open question through the check in `ask-operator` first. A question the check settles goes under `## Decisions` with the answer and who settled it. Any other goes under `## Questions` as `- Q-n <question> open`, with the line `  Reviewed: <reviewer>, <date>` under it. Leave the section saying `open` while a question is open.