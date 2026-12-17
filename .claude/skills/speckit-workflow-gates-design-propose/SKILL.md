---
name: speckit-workflow-gates-design-propose
description: 'Design: Impact and Drawing for one design request'
compatibility: Requires spec-kit project structure with .specify/ directory
metadata:
  author: nkdAgility
  source: workflow-gates:commands/design-propose.md
  version: 0.0.0
---

# Design: propose

For design request `<d>` (`design.ps1` lists them):

1. **Impact.** List every page in the page list and every board the change touches, and any page to add, rename or move. Record it: `design.ps1 -Impact -Id <d> -Pages <pages> -Boards <boards>`. A page added, renamed or moved is a page change: run `speckit-workflow-gates-design-page` first.
2. **Drawing.** Draw the change on every listed board, phone and desktop, as a preliminary design in an artifact on the item's issue. Record each: `design.ps1 -Drawn -Id <d> -Board <board> -Artifact <artifact>`. The last one moves the request to Checking.

## The rule

No design is edited without a full reconcile. The site has one design: no contradictions, no duplicates, no
inconsistencies. An approved change is reconciled across the whole canvas before it is shown. Each page board draws the
page as it is, with every approved part in place in every frame where it applies. No frame or board exists only to show
a feature. A shared part's board draws the pattern only, and lists the pages that use it. Before anything goes to the
operator, every board is checked against the page list and every other board, and each conflict is fixed first.

$ARGUMENTS
