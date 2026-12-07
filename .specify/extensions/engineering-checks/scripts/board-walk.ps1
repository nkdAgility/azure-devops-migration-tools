# Board walk: walks every open item and checks the board against what git and GitHub physically show, then lists each
# place they disagree with the one step that reconciles it. Changes nothing: the manager takes each step through its
# own script (handback.ps1, move-state.ps1), and puts any that needs the operator's word to the operator.
#   pwsh .specify/extensions/engineering-checks/scripts/board-walk.ps1 [-Root <repo>]
# Writes .specify/manager/board-walk.md and prints it. Exits 0 when the board is in step, 1 when anything needs reconciling.
param([string]$Root = '.')
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$cfg = Get-WorkflowConfig -Root $Root
$ad = Get-BoardAdapter $cfg $Root
$full = (Resolve-Path $Root).Path
$items = @(& $ad.GetItems)
$entry = Get-EntryState $cfg
$build = Get-BuildState $cfg

# What git and GitHub show, read once: every topic branch and its commits not on main, and every open pull request.
git -C $Root fetch -q origin main '+refs/heads/topic/*:refs/remotes/origin/topic/*' 2>$null
if ($LASTEXITCODE -ne 0) { Write-Error 'could not fetch origin/main and the topic branches'; exit 1 }
$ahead = @{}
foreach ($b in @(git -C $Root for-each-ref --format='%(refname:short)' 'refs/remotes/origin/topic/' 2>$null)) {
    if ($b -match '^origin/topic/(\d+)') { $n = [int](git -C $Root rev-list --count "origin/main..$b"); if ($n -gt 0) { $ahead[$Matches[1]] = @(@($ahead[$Matches[1]]) + "$($b -replace '^origin/', '') ($n ahead)" | Where-Object { $_ }) } }
}
Push-Location $Root
try { $pulls = @(gh api -X GET 'repos/{owner}/{repo}/pulls' -f state=open -f per_page=100 --paginate 2>$null | ConvertFrom-Json) } finally { Pop-Location }
if ($LASTEXITCODE -ne 0) { Write-Error 'could not list the open pull requests'; exit 1 }

$rows = [Collections.Generic.List[object]]::new()
$fixes = [Collections.Generic.List[string]]::new()
$state = & (Get-Module Workflow) { param($r) $script:StoreRoot = $r; Read-BoardState } $full
foreach ($i in $items) {
    $k = "$($i.id)"
    $wkr = if ($state.ContainsKey($k)) { $state[$k]['wkr'] } else { $null }
    $wt = if ($state.ContainsKey($k)) { $state[$k]['worktree'] } else { $null }
    $isChild = $i -is [System.Collections.IDictionary] -and $i.Contains('parent') -and $i['parent']
    $prs = @($pulls | Where-Object { "$($_.head.ref)" -match "^topic/$k(-|$)" -or "$($_.body)" -match "(?i)\b(close[sd]?|fix(e[sd])?|resolve[sd]?|refs?)\s*:?\s+#$k\b" } | ForEach-Object { "#$($_.number)$(if ($_.draft) { ' draft' })" })
    $work = @(@($ahead[$k]) | Where-Object { $_ })
    $started = $work.Count -or $prs.Count
    $def = Get-StateDef $cfg $i.state
    $p = [Collections.Generic.List[string]]::new()
    if (-not $i.stateSet) { $p.Add("no state is set (Status '$($i.oldStatus)')"); $fixes.Add("#${k}: set its state: move-state.ps1 -Id $k -To $entry -Reason 'state was unset'") }
    if ($ad.ContainsKey('StatusFor') -and $i.stateSet -and $i.status -and $i.status -ne (& $ad.StatusFor $i.state)) { $p.Add("Status shows '$($i.status)' but the state is $($i.state)"); $fixes.Add("#${k}: the manager pass sets Status back to match $($i.state)") }
    if (Test-BeforeBuilding $cfg $i.state) {
        if ($started) { $p.Add("in $($i.state) but work exists: $(@($work + $prs) -join ', ')"); $fixes.Add("#${k}: work has started before $build; ask the operator whether to finish it or move it on, never hand it back") }
        elseif ($wkr -and $def.wipLimit) { } # a worker on a pre-Building state with a WIP limit is normal
        elseif ($wkr -and $i.state -eq $entry) { $p.Add("in $entry but $wkr holds it"); $fixes.Add("#${k}: release it: handback.ps1 -Id $k -Reason '<why>'") }
        if ($def.wipLimit -and -not $wkr) { $p.Add("in $($i.state) with no worker"); $fixes.Add("#${k}: nobody is working it: start its worker, or hand it back: handback.ps1 -Id $k -Reason '<why>' (only on the operator's word)") }
    }
    elseif ((Get-StateDef $cfg $i.state).category -eq 'In Progress' -and -not $isChild) {
        if (-not $started -and (Get-StateIndex @($cfg.order) $i.state) -gt (Get-StateIndex @($cfg.order) $build)) { $p.Add("in $($i.state) but no branch or pull request holds its work"); $fixes.Add("#${k}: check where its work is before it moves on") }
        if (-not $wkr) { $p.Add("in $($i.state) with no worker"); $fixes.Add("#${k}: resume or start its worker") }
    }
    $rows.Add([pscustomobject]@{ id = $k; state = $i.state; wkr = "$wkr"; parent = $(if ($isChild) { "#$($i['parent'])" } else { '' }); work = (@($work + $prs) -join ', '); problems = (@($p) -join '; ') })
}

# WIP: each limited state's count, as the manager counts it (a parent's items share its slot, Expedite is not held).
$wip = [Collections.Generic.List[string]]::new()
foreach ($s in @($cfg.states | Where-Object { $_.wipLimit })) {
    $in = @($items | Where-Object { $_.state -eq $s.name -and -not ($_ -is [System.Collections.IDictionary] -and $_.Contains('parent') -and $_['parent']) -and -not (Test-IsExpedited $cfg $_) })
    $line = "$($s.name): $($in.Count) of $($s.wipLimit)"
    if ($in.Count -gt $s.wipLimit) { $line += " - OVER by $($in.Count - $s.wipLimit): $(($in | ForEach-Object { "#$($_.id)" }) -join ', ')"; $fixes.Add("$($s.name) is over its limit: nothing new is pulled into it; the operator decides which of $(($in | ForEach-Object { "#$($_.id)" }) -join ', ') to hand back") }
    $wip.Add($line)
}

$bad = @($rows | Where-Object { $_.problems })
$md = @("# Board walk", "", "Walked $($items.Count) open items at $((Get-Date).ToUniversalTime().ToString('yyyy-MM-dd HH:mm'))Z against git and GitHub.", "", "## WIP", "") + @($wip | ForEach-Object { "- $_" }) + @("", "## Out of step ($($bad.Count))", "")
$md += if ($bad) { @('| Item | State | Worker | Parent | Work not on main | Problem |', '|---|---|---|---|---|---|') + @($bad | ForEach-Object { "| #$($_.id) | $($_.state) | $($_.wkr) | $($_.parent) | $($_.work) | $($_.problems) |" }) } else { @('None.') }
$md += @("", "## To reconcile", "") + $(if ($fixes.Count) { @($fixes | Select-Object -Unique | ForEach-Object { "- $_" }) } else { @('Nothing.') })
$dir = Join-Path $full '.specify/manager'; New-ManagerDir $dir
$md -join "`n" | Set-Content (Join-Path $dir 'board-walk.md') -Encoding utf8
$md -join "`n"
exit $(if ($fixes.Count) { 1 } else { 0 })
