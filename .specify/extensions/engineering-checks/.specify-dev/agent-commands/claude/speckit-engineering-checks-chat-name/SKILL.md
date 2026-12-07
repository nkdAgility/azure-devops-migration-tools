---
name: speckit-engineering-checks-chat-name
description: Asks a worker to rename its chat to [<type>#<id>][<state>] - <system> - <topic> when the title does not match
compatibility: Requires spec-kit project structure with .specify/ directory
metadata:
  author: nkdAgility
  source: engineering-checks:commands/chat-name.md
  version: 0.1.0
---

# Chat name

Runs when a session stops. In a worker's checkout it compares the chat's title with `[<type>#<id>][<state>] - <system> - <topic>`, using the item's current state, and asks the worker to rename the chat when it does not match. Then it keeps work moving: a worker whose item has a next step (`next.ps1`) and no recorded wait (`wait.ps1`), or a manager in the main checkout whose pass lists a `start-wkr` or `resume-wkr`, is sent back once with that step. It never sends an agent back twice for the same step in one session, never for a recorded wait, and never when another stop hook already did. A session titled `MANAGER` is never checked as a worker.
