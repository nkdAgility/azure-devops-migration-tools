---
description: "Runs next.ps1 at the start of every worker turn and adds the one next step it prints to the turn"
scripts:
  py: scripts/hook.py next-hook.ps1 26
---

# Next step

Runs at the start of every turn. In a worker's checkout it runs `next.ps1` and adds the one next step it prints for the item's state and its recorded wait to the turn. It changes nothing, and it never blocks the turn: when `next.ps1` does not answer, it says so.
