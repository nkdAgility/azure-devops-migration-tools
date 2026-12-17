---
name: speckit-workflow-gates-design-check
description: 'Design: an independent check of the whole canvas for contradictions, duplicates and inconsistencies'
compatibility: Requires spec-kit project structure with .specify/ directory
metadata:
  author: nkdAgility
  source: workflow-gates:commands/design-check.md
  version: 0.0.0
---

# Design: check

Start a reviewer the way the blind reviewer is started. Give it only the whole design folder (`designCanvas`), the page list (`designPages`), the drawings listed for request `<d>` and the rule below, never the designer's reasoning. It reports every contradiction, duplicate and inconsistency, one per line, to `.specify/reviews/design-check-<d>.md`, and ends with `Open findings: <n>`.

Then run `design.ps1 -Checked -Id <d>`. Open findings send the request back to Drawing.

## The rule

No design is edited without a full reconcile. The site has one design: no contradictions, no duplicates, no
inconsistencies. An approved change is reconciled across the whole canvas before it is shown. Each page board draws the
page as it is, with every approved part in place in every frame where it applies. No frame or board exists only to show
a feature. A shared part's board draws the pattern only, and lists the pages that use it. Before anything goes to the
operator, every board is checked against the page list and every other board, and each conflict is fixed first.

$ARGUMENTS
