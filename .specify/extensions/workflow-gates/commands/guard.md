---
description: "Blocks pushes to main and hand edits to run state"
scripts:
  py: scripts/hook.py guard.ps1 26
---

# Guard

Runs before every tool use. It reads the tool call on stdin and exits with 2 to block it.