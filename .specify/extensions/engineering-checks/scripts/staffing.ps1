# Staffing: every item in a working state has a worker actually working it. An item in WIP with nobody on it holds a
# slot and moves nothing. For each open item in a state with a WIP limit, or in progress, reports from board state,
# git's worktree list and the agent's own session files:
#   - start:  no worker is assigned, or no worktree holds the item: start a worker session for it (one chat per item);
#   - resume: a worker is assigned but no session in any worktree holding the item has written for -IdleMinutes;
#   - ok:     a worker is assigned and its session is active.
# A worktree holds the item when board state names it, or its .specify/items/current.json names the item, so a
# restarted worker in a new worktree is seen (#188). A child of a parent is worked by the parent's worker.
# Changes nothing; manager.ps1 lists the same rows as its start-wkr and resume-wkr actions.
#   pwsh .specify/extensions/engineering-checks/scripts/staffing.ps1 [-IdleMinutes 30] [-Json]
# Exits 0 when every working item is staffed and active, 1 when any needs a start or a resume.
param([string]$Root = '.', [int]$IdleMinutes = 30, [switch]$Json)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$cfg = Get-WorkflowConfig -Root $Root
$ad = Get-BoardAdapter $cfg $Root
$items = @(& $ad.GetItems)
$rows = @(Get-StaffingRows $cfg $Root $items $IdleMinutes)
$working = @($cfg.states | Where-Object { $_.wipLimit -or $_.category -eq 'In Progress' } | ForEach-Object { $_.name })
if ($Json) { $rows | ConvertTo-Json -Depth 4 }
else {
    "Staffing: $($rows.Count) items in working states ($($working -join ', '))"
    foreach ($r in $rows) { "- #$($r.id) [$($r.state)] $($r.action.ToUpper()): $($r.why)$(if ($r.parent) { " (item of #$($r.parent))" })" }
}
exit $(if (@($rows | Where-Object { $_.action -ne 'ok' }).Count) { 1 } else { 0 })
