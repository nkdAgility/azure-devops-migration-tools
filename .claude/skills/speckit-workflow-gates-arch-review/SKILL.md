---
name: speckit-workflow-gates-arch-review
description: 'Architecture: the eight steps, run on a worker''s finished code at Done'
compatibility: Requires spec-kit project structure with .specify/ directory
metadata:
  author: nkdAgility
  source: workflow-gates:commands/arch-review.md
  version: 0.0.0
---

# Architecture: review

When a worker asks for one, run `arch.ps1 -Reviewed -Item <id>` from the worker's worktree. It gives the exact prompt of each of the eight architecture steps that is not complete for that commit. Start them with the Agent tool, all in one message, with nothing added. When they have reported, run it again: it writes `.specify/reviews/arch-review-<id>.md` in the worktree from their evidence, with each broken rule as a blocker, and records it. The Done gate checks the file and the commit.

$ARGUMENTS
