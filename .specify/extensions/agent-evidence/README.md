# Agent Evidence

Make an agent prove its work: fresh-context reviews, labelled claims, and approvals bound to a hash of exactly what the approver saw.

## Commands

| Command | What it does |
|---|---|
| `speckit.agent-evidence.blind-review` | A second agent reviews the diff, the item and the rules, never the worker's reasoning. |
| `speckit.agent-evidence.claims-check` | Labels every claim verified, documented, inference or unknown. |
| `speckit.agent-evidence.cold-read` | A reader who didn't write the text says what they understood. |
| `speckit.agent-evidence.confidence` | Scores one gate's manual validation as a confidence figure, with reasons. |
| `speckit.agent-evidence.completion-report` | What was done, how it was tested, what wasn't done. |
| `speckit.agent-evidence.ask-approver` | Decides whether to ask at all, then asks so the answer needs only the message. |

## Scripts

`approval-preview`, `approval-bind`, `approval-apply` and `approval-check` record an approval in the approver's own words, with the sha256 of what was shown, and re-check it at the gate.

## Requirements

Spec Kit 1.5.x and PowerShell 7.4 or later (Windows, Linux or macOS; CI tests on Linux).

## Install

```powershell
specify extension add agent-evidence --from https://github.com/nkdAgility/spec-kit-definition-of-workflow/releases/download/vX.Y.Z/agent-evidence-X.Y.Z.zip
```

## Licence

MIT
