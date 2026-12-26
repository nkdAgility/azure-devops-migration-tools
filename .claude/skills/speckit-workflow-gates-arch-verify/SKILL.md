---
name: speckit-workflow-gates-arch-verify
description: 'Architecture: the eight steps, run on a proposal'
compatibility: Requires spec-kit project structure with .specify/ directory
metadata:
  author: nkdAgility
  source: workflow-gates:commands/arch-verify.md
  version: 0.0.0
---

# Architecture: verify

Run `arch.ps1 -Checked -Id <a>`. It gives the exact prompt of each of the eight architecture steps that is not complete for this proposal. Start them with the Agent tool, all in one message, with nothing added. When they have reported, run it again: it writes `.specify/reviews/arch-check-<a>.md` from their evidence. A broken rule sends the request back to Drafting.

$ARGUMENTS
