# Records the operator's approval of an item at a gate (WP: the work package as written) in the workflow's own
# records (.specify/manager/board-state.json), with his words. Nothing is written on the issue. Run by whoever's session the operator approved in.
#   pwsh .specify/extensions/engineering-checks/scripts/record-approval.ps1 -Id <n> -Name WP -Words "<his words>"
param([Parameter(Mandatory)][string]$Id, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$Words)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
if ($Words.Trim().Length -lt 3) { Write-Error "give the operator's own words approving #$Id; nothing was recorded."; exit 1 }
# A button or fixed label ("Approve as written") is not his words.
if (Test-IsFixedApprovalPhrase $Words) { Write-Error "'$($Words.Trim())' is a button or fixed label, not the operator's own words approving #$Id; nothing was recorded."; exit 1 }
# The words must be his: typed by the operator in a session of this checkout, not written by an agent (#182).
$said = Test-OperatorSaid '.' $Words
if ($null -eq $said) { Write-Error "no session transcript of this checkout was found, so the operator's words cannot be checked; nothing was recorded. Record the approval in the session he gave it in."; exit 1 }
if (-not $said) { Write-Error "'$($Words.Trim())' is not in anything the operator typed in this checkout's sessions in the last 3 days; quote his words exactly. Nothing was recorded."; exit 1 }
Set-StoredApproval $Id $Name $Words.Trim()
# Report success only when the approval reads back from board state (the main checkout's, from any worktree).
$back = Get-StoredApproval $Id $Name
if (-not $back -or "$($back.words)" -ne $Words.Trim()) { Write-Error "#$Id's $Name approval did not reach board state; nothing is recorded."; exit 1 }
"#$Id ${Name} approval recorded"
exit 0
