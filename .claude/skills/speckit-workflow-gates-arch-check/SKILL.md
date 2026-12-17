---
name: speckit-workflow-gates-arch-check
description: Check the plan against the repository's architecture rules
compatibility: Requires spec-kit project structure with .specify/ directory
metadata:
  author: nkdAgility
  source: workflow-gates:commands/arch-check.md
  version: 0.0.0
---

# Architecture check

Read the repository's architecture rules from its constitution. Check the current plan against each one.

$ARGUMENTS

Write `.specify/reviews/arch-check.md`: one finding per rule broken, naming the rule and the part of the plan. End with `Open findings: N`.

If the repo has no definition of practice, do not fall back to any other rules. Record `wait.ps1 -On operator -What "no definition of practice"` and stop.