---
name: speckit-engineering-checks-api-story
description: 'Spec bar for a Product Backlog Item: API story'
compatibility: Requires spec-kit project structure with .specify/ directory
metadata:
  author: nkdAgility
  source: engineering-checks:commands/api-story.md
  version: 0.1.0
---

# API story

For the item in `.specify/items/current.json` and its current spec and plan:

How a client will use this capability through the API: which endpoints change or are added, their requests, responses and errors, and one worked example. If the change has no API surface, say why.

$ARGUMENTS

Write it to the item's record (`specs/<number>-<name>/item.md`) as a section headed `## API story`. Put each open question through the check in `ask-operator` first. A question the check settles goes under `## Decisions` with the answer and who settled it. Any other goes under `## Questions` as `- Q-n <question> open`, with the line `  Reviewed: <reviewer>, <date>` under it. Leave the section saying `open` while a question is open.