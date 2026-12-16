# Records the operator's approval in the workflow's own records (.specify/manager/board-state.json), with his words.
# Nothing is written on the issue. Run by whoever's session the operator approved in.
#   An item at a gate (WP: the work package as written):
#     pwsh .specify/extensions/engineering-checks/scripts/record-approval.ps1 -Id <n> -Name WP -Words "<his words>"
#   A change to the repo's own workflow or rules (route 3, spec/change-routes.md), bound to the exact text of each file
#   as it stands now, in the main checkout. The commit carrying that text may then go straight to main as 'workflow: ...':
#     pwsh .specify/extensions/engineering-checks/scripts/record-approval.ps1 -Change <finding> -Files <path>[,<path>] -Words "<his words>"
param([string]$Id, [string]$Name, [string]$Change, [string[]]$Files, [Parameter(Mandatory)][string]$Words)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$what = if ($Change) { "change $Change" } else { "#$Id" }
if ($Change) {
    if (-not @($Files | Where-Object { $_ }).Count) { Write-Error "name the files the operator approved (-Files); nothing was recorded."; exit 1 }
    $gitDir = "$(git rev-parse --git-dir 2>$null)".Trim(); $common = "$(git rev-parse --git-common-dir 2>$null)".Trim()
    if ($gitDir -and $common -and ([IO.Path]::GetFullPath($gitDir) -ne [IO.Path]::GetFullPath($common))) { Write-Error "a change to the repo's workflow or rules is made in the main checkout, never in a worktree; nothing was recorded."; exit 1 }
    $bad = @($Files | Where-Object { -not (Test-RepoRuleFile $_) })
    if ($bad.Count) { Write-Error "not the repo's own workflow or rules (route 3): $($bad -join ', '). A change to anything nkda-speckit syncs goes to the nkda-speckit session; nothing was recorded."; exit 1 }
} elseif (-not $Id -or -not $Name) { Write-Error "give -Id and -Name, or -Change and -Files; nothing was recorded."; exit 1 }
if ($Words.Trim().Length -lt 3) { Write-Error "give the operator's own words approving $what; nothing was recorded."; exit 1 }
# The words must be his: typed or clicked by the operator in a session of this checkout, not written by an agent (#182).
# A button or fixed label ("Accept as written") counts only as the whole of his latest turn, so it answers the gate just shown.
$said = if (Test-IsFixedApprovalPhrase $Words) { Test-OperatorSaid '.' $Words -Latest } else { Test-OperatorSaid '.' $Words }
if ($null -eq $said) { Write-Error "no session transcript of this checkout was found, so the operator's words cannot be checked; nothing was recorded. Record the approval in the session he gave it in."; exit 1 }
if (-not $said) { Write-Error "'$($Words.Trim())' is not in anything the operator typed in this checkout's sessions in the last 3 days; quote his words exactly. Nothing was recorded."; exit 1 }
if ($Change) {
    $blobs = @{}
    foreach ($f in $Files) {
        $rel = ($f.Replace('\', '/') -replace '^\./', '')
        if (-not (Test-Path $rel)) { Write-Error "$rel does not exist; nothing was recorded."; exit 1 }
        $blobs[$rel] = "$(git hash-object -- $rel)".Trim()
    }
    Add-StoredChange $Change $Words.Trim() $blobs
    $back = Get-StoredChange $Change
    if (-not $back -or "$($back.words)" -ne $Words.Trim()) { Write-Error "change $Change's approval did not reach board state; nothing is recorded."; exit 1 }
    "change $Change approval recorded for $(@($blobs.Keys) -join ', '): commit exactly this text as 'workflow: <what changed>' and push it to main"
    exit 0
}
Set-StoredApproval $Id $Name $Words.Trim()
# Report success only when the approval reads back from board state (the main checkout's, from any worktree).
$back = Get-StoredApproval $Id $Name
if (-not $back -or "$($back.words)" -ne $Words.Trim()) { Write-Error "#$Id's $Name approval did not reach board state; nothing is recorded."; exit 1 }
"#$Id ${Name} approval recorded"
exit 0
