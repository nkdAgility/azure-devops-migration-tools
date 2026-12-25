---
name: speckit-workflow-gates-arch-review
description: 'Architecture: the blind check of a worker''s diff at Done'
compatibility: Requires spec-kit project structure with .specify/ directory
metadata:
  author: nkdAgility
  source: workflow-gates:commands/arch-review.md
  version: 0.0.0
---

# Architecture: review

When a worker asks for one, start a reviewer the way the blind reviewer is started. Give it only the item's diff against main, its brief, and the architecture docs, never the worker's reasoning. It checks the diff against the rule in `architect`: names, boundaries, dependencies, seams and interactions, data contracts, storage, authentication and access, and the API and MCP contracts. It writes one finding per line to `.specify/reviews/arch-review-<id>.md` in the worker's worktree, marking each blocker or minor as the blind review does, ending with `Open blockers: <n>` and `Minor findings: <n>`.

A sentence that is not literally true in every edge case is not a finding, unless it would lead someone to build, use or decide something wrongly. Judge each finding before you pass it on. Drop one that is not worth changing, with a one-line reason in the review file. You cannot drop a blocker.

Then record it from that worktree: `arch.ps1 -Reviewed -Item <id>`. It keeps the file's hash and the commit it reviewed; the Done gate checks both.

$ARGUMENTS
