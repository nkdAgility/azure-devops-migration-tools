# Workflow Gates

Hold AI coding agents to your Definition of Workflow. Every state move is checked in code, a guard runs before every tool call, and every approval and proof is recorded against the commit it covers.

## The roles

Three kinds of chat run the work, each started with its own skill. The hooks and the guard know each role by its chat's
name: `MANAGER - <repo>`, `[<type>#<id>][<state>] - ...` for a worker, and `DESIGNER - <repo>`.

| Role | Where it runs | How many | Start it with | What it does |
|---|---|---|---|---|
| Manager | the main checkout | one per repo | `/speckit-workflow-gates-manager` | Walks the board, pulls items within the WIP limits, starts a worker for each, finds hung work, and lists only what waits on the approver. It never does an item's work. |
| Worker | its own worktree, started by the manager | one per item | started by the manager (`/speckit-workflow-gates-worker`) | Takes one item through its states to a merged pull request. |
| UX designer | the main checkout | one per repo | `/speckit-workflow-gates-designer` | The one chat that changes the design folder. It takes every design request from the manager and the workers, reconciles the whole design, gets the approver's approval, and commits the approved design to main directly (`design:` commits). |

### The UX designer

Set the design folder and its page list in `.specify/memory/workflow.json` (the manager's change, with the approver's
approval of the exact text):

```json
"designCanvas": "docs/design-canvas",
"designPages": "docs/design/pages.md"
```

Then open a chat in the main checkout and run `/speckit-workflow-gates-designer`. Its first step names the chat
`DESIGNER - <repo>`; the guard lets only a chat of that name, in the main checkout, change the design folder.

For a command-line tool, the designer owns the commands, options, output and messages, with each command as a page.

Anyone asks for a design with:

```powershell
pwsh -NoProfile -File .specify/extensions/workflow-gates/scripts/design.ps1 -Request -Item <id> -What "<what is needed>"
```

`design.ps1` with no switches lists the requests. Each moves Requested, Impact, Drawing, Checking, In review,
Integrating, Handed off, and `design.ps1` checks each gate. Drawings are preliminary artifacts on the item's issue until
approved; the design folder holds only approved design. An item does not reach Ready while a design request for it is
open.

## What it adds
- **Gates**: `move-state.ps1` and `advance.ps1` are the only way an item changes state. A move whose exit policy isn't met is refused, with a message saying what is missing.
- **The guard** (`pre_tool_use`): blocks pushes to main, edits outside the item's `paths:`, hand edits to run state, and approver-only commands.
- **Spec bar commands**: challenge, arch-check, refine, personas, rubber-duck, API story, MCP story, refactor assessment, end-to-end scenarios, assess-feedback, retro.

## Hooks

| Event | Command | Effect |
|---|---|---|
| `pre_tool_use` | `guard` | Blocks a tool call that breaks a rule (exit 2). Fails closed. |
| `post_tool_use` | `auto-advance` | Moves an item on once its evidence meets the exit policy. |
| `stop` | `name-session` | Asks the agent to name its session after the item and its state. |
| `user_prompt_submit` | `next-step` | In a worker's checkout, runs `next.ps1` at the start of every turn and adds the step it prints to the turn. |

## Requirements

Spec Kit 1.5.x and PowerShell 7.4 or later (Windows, Linux or macOS; CI tests on Linux). Also git, and the GitHub CLI signed in: the board is the GitHub issue's Status field. The guard fails closed when `gh` isn't signed in.

## Install

```powershell
specify extension add workflow-gates --from https://github.com/nkdAgility/spec-kit-definition-of-workflow/releases/download/vX.Y.Z/workflow-gates-X.Y.Z.zip
```

Or install everything at once with the [governed-delivery bundle](../../bundles/governed-delivery/README.md).

## Configure

`"designer": false` turns the UX designer off.

`"itemTypes": { "Feature": "Product Backlog Item" }` maps the repo's own issue types to the workflow's three: Bug, Product Backlog Item and Feedback.

- `.specify/memory/workflow.json` replaces the default workflow (`workflow/workflow.default.json`) as a whole: states, WIP limits, exit policies, proof commands, `operatorOnly` commands.
- `.specify/memory/done-checks.json` names your build and test commands.

## Licence

MIT
