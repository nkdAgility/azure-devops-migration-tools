---
name: speckit-workflow-gates-arch-approve
description: 'Architecture: Integrating and Handed off, after the operator''s approval'
compatibility: Requires spec-kit project structure with .specify/ directory
metadata:
  author: nkdAgility
  source: workflow-gates:commands/arch-approve.md
  version: 0.0.0
---

# Architecture: approve

Show the proposal to the operator. Record his approval of that exact proposal in his words: `arch.ps1 -Approved -Id <a> -Words "<his words>"`.

Then integrate: rewrite the architecture docs so that the change reads as if it had always been there, and reconcile the spec, plan, contracts, tasks and READMEs that name the changed parts in the same way. Commit, with a message that starts `architecture:`. Then run `arch.ps1 -Integrated -Id <a>`: it gives the eight steps to run again, on the docs as they now read. Run it again when they have reported.

Last, tell each worker whose item touches a changed part what changed. Code that no longer meets the docs is fixed to meet them, as an item of its own, through the operator. Record it: `arch.ps1 -HandedOff -Id <a> -Told <workers> -Items <items>` (`-Items none` when no code is left behind the docs).

$ARGUMENTS
