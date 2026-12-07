---
name: speckit-engineering-checks-auto-advance
description: Moves an item on as soon as its evidence meets the exit policy for its state
compatibility: Requires spec-kit project structure with .specify/ directory
metadata:
  author: nkdAgility
  source: engineering-checks:commands/auto-advance.md
  version: 0.1.0
---

# Auto-advance

Runs after every tool use. When the item's evidence (its folder under `specs/`, or `.specify/reviews/`) has just changed and the item is in a working state, it checks the exit policy for that state and moves the item on if the policy passes. A move that needs the operator, a wait state, or a policy with a slow check (build, tests, outcome checks) is never moved here. It says nothing unless the item moved.
