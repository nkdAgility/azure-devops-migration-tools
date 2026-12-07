# Records why an item waits, so no agent waits silently: one line in board state that staffing, the stop hooks and
# the manager read. A wait clears itself once its condition is gone (the item moves on, the operator's approval is
# recorded, the state frees a slot, CI finishes, the other item closes); the worker clears it when it resumes.
#   pwsh .specify/extensions/engineering-checks/scripts/wait.ps1 -Id <n> -On <operator|ci|merge-queue|manager|slot|item #m> -What "<one line>"
#   pwsh .specify/extensions/engineering-checks/scripts/wait.ps1 -Id <n> -Clear
# Prints the line to end the turn with: "waiting on <who>: <what>".
param([int]$Id, [string]$On, [string]$What, [switch]$Clear, [string]$Root = '.')
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
if (-not $Id) {
    $cur = Join-Path $Root '.specify/items/current.json'
    if (Test-Path $cur) { $Id = [int](Get-Content $cur -Raw | ConvertFrom-Json).number }
}
if (-not $Id) { Write-Error 'name the item: wait.ps1 -Id <n>'; exit 1 }
$full = (Resolve-Path $Root).Path
if ($Clear) {
    & (Get-Module Workflow) { param($r, $i) $script:StoreRoot = $r; Clear-StoredWait $i } $full $Id
    "#$Id no longer waits"
    exit 0
}
if (-not $On -or -not "$What".Trim()) { Write-Error 'say who the item waits on and what for: wait.ps1 -Id <n> -On <who> -What "<one line>"'; exit 1 }
if ($On -notin 'operator', 'ci', 'merge-queue', 'manager', 'slot' -and $On -notmatch '^item\s*#?\d+$') { Write-Error "-On is one of operator, ci, merge-queue, manager, slot, or 'item #<n>'; '$On' is none of them"; exit 1 }
$cfg = Get-WorkflowConfig -Root $Root
$item = & (Get-BoardAdapter $cfg $Root).GetItem $Id
if (-not $item) { Write-Error "#$Id is not an item on the board"; exit 1 }
& (Get-Module Workflow) { param($r, $i, $o, $w, $s) $script:StoreRoot = $r; Set-StoredWait $i $o $w $s } $full $Id $On $What.Trim() "$($item.state)"
Format-Wait @{ on = $On; what = $What.Trim() }
exit 0
