# One manager pass: pulls work into free slots, reports work whose policy passes (its worker moves it),
# finds hung work, and writes what is waiting on the operator to .specify/manager/attention.md.
# Prints the report as JSON. The harness starts or resumes the WKRs the report's actions name.
# -ReadOnly prints only the staffing actions still to take (start-wkr, resume-wkr), changing nothing: the manager's
# stop hook reads it.
param([string]$Root = '.', [switch]$WhatIf, [switch]$ReadOnly)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$cfg = Get-WorkflowConfig -Root $Root
if ($ReadOnly) {
    $ad = Get-BoardAdapter $cfg $Root
    @{ actions = @(Get-StaffingActions $cfg $Root $ad) } | ConvertTo-Json -Depth 4
    exit 0
}
# Adoption must be complete before any pass: without the docs plan and the systems list, every item fails at In review.
$docsRoot = if ($cfg.ContainsKey('docsRoot') -and $cfg.docsRoot) { "$($cfg.docsRoot)".TrimEnd('/') } elseif ($cfg.ContainsKey('specRoot') -and $cfg.specRoot) { "$($cfg.specRoot)".TrimEnd('/') } else { 'docs/specs' }
$missing = @(@('.specify/adopt/docs-plan.md', "$docsRoot/systems.md") | Where-Object { -not (Test-Path (Join-Path $Root $_)) })
if ($missing) { Write-Error "adoption incomplete: $($missing -join ', ') missing. Start a worker to finish adoption (adopt-docs) before any other item."; exit 1 }
# A finished item's worktree and local branch are deleted at every pass, before anything is started.
$adW = Get-BoardAdapter $cfg $Root
$old = if ($WhatIf) { @{ deleted = @(); held = @(Get-FinishedWorktrees $cfg $adW $Root | ForEach-Object { @{ id = $_.id; path = $_.path; ask = $false; why = 'deleted by a pass' } }) } } else { Remove-FinishedWorktrees $cfg $adW $Root }
$report = Invoke-WorkflowManager -Config $cfg -Root $Root -WhatIf:$WhatIf
$report['finishedWorktrees'] = $old
foreach ($h in @($old.held | Where-Object { $_.ask })) { $report.attention += @{ kind = 'finished-worktree'; id = $h.id; path = $h.path; detail = $h.why } }
# No worker starts while one still exists: the starts are listed again once it is gone.
if (@($old.held).Count) { $report.actions = @($report.actions | Where-Object { $_.action -ne 'start-wkr' }) }
$dir = Join-Path $Root '.specify/manager'; New-ManagerDir $dir
# Staffing is part of the pass: every item in a WIP slot with no live worker is a start-wkr or resume-wkr action,
# unless it rightly waits (a recorded wait, a blocked tag, a state that waits on the operator).
$adS = Get-BoardAdapter $cfg $Root
$have = @($report.actions | ForEach-Object { "$($_.id)" })
foreach ($a in @(Get-StaffingActions $cfg $Root $adS)) { if ("$($a.id)" -notin $have) { $report.actions += $a } }
# archive: workers whose item is finished (Closed or Removed) and that hold nothing outstanding: no branch with
# commits not on main, no open pull request, no worktree changes (#178). Each is still cleared by archive-check.ps1
# before it is archived; a worker not listed here is never offered for archive.
$ad = Get-BoardAdapter $cfg $Root
$report['archive'] = @(& (Get-Module Workflow) {
    param($cfg, $ad, $Root)
    $script:StoreRoot = $Root
    foreach ($i in @(& $ad.GetItems)) {
        $w = Get-StoredWkr $i.id
        if (-not $w -or -not (Test-IsFinished $cfg $i.state)) { continue }
        if (-not @(Get-ItemOutstandingWork -Root $Root -Id $i.id -Worktree (Get-StoredWorktree $i.id) -Finished).Count) { @{ id = $i.id; wkr = "$w"; state = $i.state } }
    }
} $cfg $ad $Root)
# workers: the facts a check-in asks for, read from git, GitHub and board state rather than judged each pass (#184):
# each worker's item and state, its last move and when, its branch's last commit and when, and its pull request.
$report['workers'] = @(& (Get-Module Workflow) {
    param($cfg, $ad, $Root)
    $script:StoreRoot = $Root
    $bs = Read-BoardState
    Push-Location $Root
    try { $prs = @(gh api -X GET 'repos/{owner}/{repo}/pulls' -f state=open -f per_page=100 2>$null | ConvertFrom-Json) } finally { Pop-Location }
    git -C $Root fetch -q origin '+refs/heads/topic/*:refs/remotes/origin/topic/*' 2>$null
    foreach ($i in @(& $ad.GetItems)) {
        $k = "$($i.id)"; if (-not $bs.ContainsKey($k) -or -not $bs[$k]['wkr']) { continue }
        $mv = @($bs[$k]['moves']) | Where-Object { $_ } | Select-Object -Last 1
        $br = @(git -C $Root for-each-ref --format='%(refname:short)' "refs/remotes/origin/topic/$k" "refs/remotes/origin/topic/$k-*" 2>$null) | Select-Object -First 1
        $last = if ($br) { git -C $Root log -1 --format='%cI %s' $br 2>$null } else { $null }
        $pr = @($prs | Where-Object { "$($_.head.ref)" -match "^topic/$k(-|$)" }) | Select-Object -First 1
        [ordered]@{ id = $i.id; wkr = "$($bs[$k]['wkr'])"; state = $i.state
            lastMove = if ($mv) { "$($mv['from']) -> $($mv['to']) at $($mv['at'])" } else { $null }
            branch = if ($br) { "$br".Replace('origin/', '') } else { $null }; lastCommit = $last
            pr = if ($pr) { "#$($pr.number)$(if ($pr.draft) { ' draft' })" } else { $null } }
    }
} $cfg $ad $Root)
$report['waitingOnOperator'] = @(Get-OperatorWaits $cfg $ad $Root)
Format-AttentionList $report | Set-Content (Join-Path $dir 'attention.md') -Encoding utf8
$report | ConvertTo-Json -Depth 6
exit 0