---
name: speckit-workflow-gates-arch-verify
description: 'Architecture: an independent check of the proposal against the whole of the architecture docs'
compatibility: Requires spec-kit project structure with .specify/ directory
metadata:
  author: nkdAgility
  source: workflow-gates:commands/arch-verify.md
  version: 0.0.0
---

# Architecture: verify

Start a reviewer the way the blind reviewer is started. Give it only the whole of the architecture docs (`docsRoot`), the proposal for request `<a>` and the rule in `architect`, never the architect's reasoning. It reports every contradiction, duplicate name, leaked dependency, boundary crossed, undocumented seam or data contract, and gap in authentication or access, one per line, to `.specify/reviews/arch-check-<a>.md`, and ends with `Open findings: <n>`.

Then run `arch.ps1 -Checked -Id <a>`. Open findings send the request back to Drafting.

$ARGUMENTS
