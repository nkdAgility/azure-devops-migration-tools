# Hands an item that has not started building back to the backlog, in one step, so the manager never works it out:
#   1. checks it physically: its state is before Building, and git and GitHub show no outstanding work (a branch with
#      commits not on main, an open pull request, a worktree with changes or commits not pushed); any of these refuses;
#   2. records the hand-back, and the state it was in, in the item's record (item.md);
#   3. removes it from its parent, if it has one;
#   4. moves it to the entry state (Proposed) and releases its worker, so it no longer holds a WIP slot.
# The manager runs it, in the main checkout. -WhatIf reports what it would do and changes nothing.
#   pwsh .specify/extensions/engineering-checks/scripts/handback.ps1 -Id <item> -Reason "<why>" [-WhatIf]
param([Parameter(Mandatory)][int]$Id, [Parameter(Mandatory)][string]$Reason, [string]$Root = '.', [switch]$WhatIf)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
if (Test-Path (Join-Path $Root '.specify/items/current.json')) { "refused: this is a worker's checkout; the manager hands items back, from the main checkout"; exit 1 }
$cfg = Get-WorkflowConfig -Root $Root
$ad = Get-BoardAdapter $cfg $Root
$item = & $ad.GetItem $Id
if (-not $item) { "refused: #$Id is not an item on the board"; exit 1 }
$entry = Get-EntryState $cfg
if (-not (Test-BeforeBuilding $cfg $item.state) -and $item.state -ne $entry) { "refused: #$Id is in $($item.state), which is not before $(Get-BuildState $cfg); it has started building and is not handed back"; exit 1 }

$wt = & (Get-Module Workflow) { param($r, $i) $script:StoreRoot = $r; Get-StoredWorktree $i } (Resolve-Path $Root).Path $Id
$out = @(Get-ItemOutstandingWork -Root $Root -Id $Id -Worktree $wt)
if ($out.Count) { "refused: #$Id still holds work that is not on main:"; $out | ForEach-Object { "  - $_" }; "Finish it or ask the operator; nothing was changed."; exit 1 }

$parent = if ($item -is [System.Collections.IDictionary] -and $item.Contains('parent') -and $item['parent']) { $item['parent'] } else { $null }
$wkr = & (Get-Module Workflow) { param($r, $i) $script:StoreRoot = $r; Get-StoredWkr $i } (Resolve-Path $Root).Path $Id
if ($WhatIf) {
    "would hand #$Id back: $($item.state) -> $entry$(if ($parent) { ", out of parent #$parent" })$(if ($wkr) { ", releasing $wkr" }); nothing is outstanding"
    exit 0
}

# 2. The record says where the item stood and why it came back.
$rec = Get-ItemRecordPath $Root $Id
if (Test-Path $rec) {
    $at = (Get-Date).ToUniversalTime().ToString('yyyy-MM-dd HH:mm') + 'Z'
    $note = "`n## Handed back`n`n- At: $at`n- From: $($item.state)$(if ($parent) { ", item of #$parent" })`n- Worker: $(if ($wkr) { $wkr } else { 'none' })`n- Building had not started; no branch, pull request or worktree held work not on main.`n- Reason: $Reason`n"
    Add-Content $rec $note -Encoding utf8
    "recorded the hand-back in $([IO.Path]::GetRelativePath((Resolve-Path $Root).Path, $rec))"
}
# 3. Out of its parent.
if ($parent -and $cfg.board.adapter -eq 'github') {
    $repo = if ($cfg.board['repo']) { $cfg.board['repo'] } else { (gh repo view --json nameWithOwner | ConvertFrom-Json).nameWithOwner }
    $dbId = gh api "repos/$repo/issues/$Id" --jq '.id'
    if ($LASTEXITCODE -ne 0 -or -not $dbId) { "failed: #$Id could not be read to remove it from #$parent"; exit 1 }
    gh api -X DELETE "repos/$repo/issues/$parent/sub_issue" -F sub_issue_id=$dbId | Out-Null
    if ($LASTEXITCODE -ne 0) { "failed: #$Id could not be removed from #$parent"; exit 1 }
    "removed #$Id from parent #$parent; drop it from its WP in #$parent's spec"
}
# 4. Back to the entry state, and its worker released.
if ($item.state -ne $entry) {
    $r = Move-WorkItem -Config $cfg -Id $Id -To $entry -Reason "Handed back: $Reason" -Adapter $ad -Root $Root -HandBack
    if (-not $r.ok) { "failed: #$Id could not move to ${entry}:"; $r.failures | ForEach-Object { "  - $_" }; exit 1 }
    "moved #$Id $($r.from) -> $entry (HandBack)"
}
& (Get-Module Workflow) { param($r, $i) $script:StoreRoot = $r; Set-StoredWkr $i $null; Set-StoredWorktree $i $null } (Resolve-Path $Root).Path $Id
if ($wkr) { "released $wkr; its session holds nothing outstanding for #$Id" }
exit 0
