# Workflow Gates

Hold AI coding agents to your Definition of Workflow. Every state move is checked in code, a guard runs before every tool call, and every approval and proof is recorded against the commit it covers.

## What it adds

- **Manager** (`/speckit.workflow-gates.manager`): walks the board, pulls items within the WIP limits, starts a worker for each, finds hung work, and lists only what waits on the approver.
- **Worker** (`/speckit.workflow-gates.worker`): takes one item through its states to a merged pull request, in its own worktree.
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

- `.specify/memory/workflow.json` replaces the default workflow (`workflow/workflow.default.json`) as a whole: states, WIP limits, exit policies, proof commands, `operatorOnly` commands.
- `.specify/memory/done-checks.json` names your build and test commands.

## Licence

MIT
