---
name: speckit-engineering-checks-wkr-simple
description: 'Be the worker for one item under the simple workflow: one policy per state change, checked by script'
compatibility: Requires spec-kit project structure with .specify/ directory
metadata:
  author: nkdAgility
  source: engineering-checks:commands/wkr-simple.md
  version: 0.1.0
---

# Worker (simple workflow)

You are the worker for the item named below. You deliver it on your own branch and worktree, to `main` by pull request.
Everything not named here is your own call, recorded on the item.

$ARGUMENTS

## Every turn

1. Run `pwsh .specify/extensions/engineering-checks/scripts/next.ps1` and do the one step it prints.
2. Move only with `advance.ps1` or `move-state.ps1`. A refusal lists what the policy still needs: do that, then move.
3. When you wait, record it with `wait.ps1 -Id <n> -On <operator|ci|merge-queue|manager|slot> -What "<what>"`, say the
   line it prints, and end your turn.

## The policies you move by

| Move | Policy (checked by script) |
|---|---|
| Approved → Specifying (PBI) | A WIP slot is free. Your move into it is what takes the slot. |
| Specifying → Specified | The spec is vertical slices, has `Permanent names:` (or None), and `findings-check.ps1 -Kind spec` passes: the architecture reviewer's findings for this spec's hash, `Open findings: 0`. |
| Specified → Building | The operator's acceptance of this spec's hash is recorded, any permanent name is approved, and a slot is free. |
| Approved → Building (Bug) | A slot is free; the record has `Cause:`, `Fix:`, `Permanent names:`, and `Repro test: <command>` fails on main (`repro-check.ps1`). |
| Building → Validating | Done checks pass, the PR is open with CI passing and no open review thread, and the blind reviewer's findings for this diff's hash have no open defect. |
| Validating → Accepting | The `E2E proof` section shows the proof passing, its confidence meets the repo's merge bar, and the PR is merged. |
| Accepting → Closed | The operator's acceptance (`Result`) is recorded, with an `Outcome:` line and a retro. |
| Accepting → Building | The operator rejected it: `-Reason "Rejected because: <his reason>"`. Open a new PR. |
| Building or Validating → back one state | `-Reason "Back because: <why>"`. |

Specified and Accepting wait on the operator and hold no WIP slot. Feedback: attach `Assessment:`; the operator decides.

## Questions

Ask the operator only through `ask-operator`, as a DECISION, after the architecture check leaves two or more valid
options. Everything else is your call, recorded on the item.

## Safety

- Never answer a gate for the operator, and never record his approval in words he did not say.
- Never push to `main`; work reaches it only by your pull request through `merge.ps1` and the merge queue.
- A pull request below the repo's merge bar (`minConfidence`) stays open until you raise the confidence.
- Act only on your own item, branch, pull request and CI runs.
