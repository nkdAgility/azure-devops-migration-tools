---
name: speckit-workflow-gates-design-approve
description: 'Design: Integrating and Handed off, after the operator''s approval'
compatibility: Requires spec-kit project structure with .specify/ directory
metadata:
  author: nkdAgility
  source: workflow-gates:commands/design-approve.md
  version: 0.0.0
---

# Design: approve

Show the design to the operator to use, not as screenshots. Record his approval of that exact design in his words: `design.ps1 -Approved -Id <d> -Words "<his words>"`.

Then integrate: move the boards into the canvas, archive the boards they replace, update the register, canvas.json and the page list, and reconcile the spec, plan, data model, contracts, tasks and READMEs that name the changed screens. Run the analyze step and write what it reported to `.specify/reviews/design-analyze-<d>.md`, ending with `Open findings: <n>`. Run the check again (`speckit-workflow-gates-design-check`). Commit. Then `design.ps1 -Integrated -Id <d>`.

Last, tell each worker building a touched screen what changed, and record it: `design.ps1 -HandedOff -Id <d> -Told <workers>`.

$ARGUMENTS
