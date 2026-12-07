---
name: speckit-engineering-checks-rubber-duck
description: 'Spec bar for a Product Backlog Item: Rubber duck'
compatibility: Requires spec-kit project structure with .specify/ directory
metadata:
  author: nkdAgility
  source: engineering-checks:commands/rubber-duck.md
  version: 0.1.0
---

# Rubber duck

For the item in `.specify/items/current.json` and its current spec and plan:

Explain the spec and plan step by step to someone who knows nothing about it. Every place the explanation stalls, or needs a fact the spec does not give, is a finding.

$ARGUMENTS

Write it to the item's record (`specs/<number>-<name>/item.md`) as a section headed `## Rubber duck`. Put each open question through the check in `ask-operator` first. A question the check settles goes under `## Decisions` with the answer and who settled it. Any other goes under `## Questions` as `- Q-n <question> open`, with the line `  Reviewed: <reviewer>, <date>` under it. Leave the section saying `open` while a question is open.