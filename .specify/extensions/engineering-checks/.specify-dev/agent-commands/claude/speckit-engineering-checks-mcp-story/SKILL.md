---
name: speckit-engineering-checks-mcp-story
description: 'Spec bar for a Product Backlog Item: MCP story'
compatibility: Requires spec-kit project structure with .specify/ directory
metadata:
  author: nkdAgility
  source: engineering-checks:commands/mcp-story.md
  version: 0.1.0
---

# MCP story

For the item in `.specify/items/current.json` and its current spec and plan:

How an agent will use this capability through the MCP tools: which tools change or are added, what each takes and returns, and one worked example. If the change has no MCP surface, say why.

$ARGUMENTS

Write it to the item's record (`specs/<number>-<name>/item.md`) as a section headed `## MCP story`. Put each open question through the check in `ask-operator` first. A question the check settles goes under `## Decisions` with the answer and who settled it. Any other goes under `## Questions` as `- Q-n <question> open`, with the line `  Reviewed: <reviewer>, <date>` under it. Leave the section saying `open` while a question is open.