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

Runs when a worker stops. In a worker's checkout it compares the chat's title with `[<type>#<id>][<state>] - <system> - <topic>`, using the item's current state, and asks the worker to rename the chat when it does not match. The manager's checkout is not checked.
