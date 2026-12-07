# Staffing: every item in a working state has a worker actually working it. An item in WIP with nobody on it holds a
# slot and moves nothing. For each open item in a state with a WIP limit, or in progress, reports from board state,
# git and the agent's own session files:
#   - start:  no worker is assigned, or its worktree is gone: start a worker session for it (one chat per item);
#   - resume: a worker is assigned but its session has written nothing for -IdleMinutes: send it on, or restart it;
#   - ok:     a worker is assigned and its session is active.
# A child of a parent is worked by the parent's worker. Changes nothing; the manager acts on each line.
#   pwsh .specify/extensions/engineering-checks/scripts/staffing.ps1 [-IdleMinutes 30] [-Json]
# Exits 0 when every working item is staffed and active, 1 when any needs a start or a resume.
param([string]$Root = '.', [int]$IdleMinutes = 30, [switch]$Json)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$cfg = Get-WorkflowConfig -Root $Root
$ad = Get-BoardAdapter $cfg $Root
$full = (Resolve-Path $Root).Path
$items = @(& $ad.GetItems)
$bs = & (Get-Module Workflow) { param($r) $script:StoreRoot = $r; Read-BoardState } $full
$working = @($cfg.states | Where-Object { $_.wipLimit -or $_.category -eq 'In Progress' } | ForEach-Object { $_.name })
# The agent keeps each checkout's session files under a dot folder in the home directory: projects/<path, mangled>.
$projectDirs = @(Get-ChildItem $HOME -Directory -Force -Filter '.*' -ErrorAction SilentlyContinue | ForEach-Object { Join-Path $_.FullName 'projects' } | Where-Object { Test-Path $_ })
function Get-LastSessionWrite([string]$Path) {
    $m = ([IO.Path]::GetFullPath($Path)) -replace '[:\\/.]', '-'
    @($projectDirs | ForEach-Object { Join-Path $_ $m } | Where-Object { Test-Path $_ } | ForEach-Object { Get-ChildItem $_ -Filter *.jsonl -File } | Sort-Object LastWriteTime | Select-Object -Last 1 | ForEach-Object LastWriteTime) | Select-Object -First 1
}
$rows = foreach ($i in $items | Where-Object { $_.state -in $working }) {
    $k = "$($i.id)"
    $isChild = $i -is [System.Collections.IDictionary] -and $i.Contains('parent') -and $i['parent']
    $own = if ($bs.ContainsKey($k)) { $bs[$k] } else { @{} }
    $wkr = $own['wkr']; $wt = $own['worktree']
    if (-not $wkr -and $isChild -and $bs.ContainsKey("$($i['parent'])")) { $p = $bs["$($i['parent'])"]; $wkr = $p['wkr']; $wt = $p['worktree'] }
    $last = if ($wt -and (Test-Path $wt)) { Get-LastSessionWrite $wt } else { $null }
    $idle = if ($last) { [int]((Get-Date) - $last).TotalMinutes } else { $null }
    $action, $why = if (-not $wkr) { 'start', 'no worker is assigned' }
        elseif (-not $wt -or -not (Test-Path $wt)) { 'start', "$wkr has no worktree here$(if ($wt) { " ($wt is gone)" })" }
        elseif ($null -eq $idle) { 'resume', "$wkr has no session in its worktree" }
        elseif ($idle -gt $IdleMinutes) { 'resume', "$wkr's session has written nothing for $idle minutes" }
        else { 'ok', "$wkr active $idle minutes ago" }
    [pscustomobject]@{ id = $i.id; state = $i.state; wkr = "$wkr"; worktree = "$wt"; idleMinutes = $idle; action = $action; why = $why; parent = $(if ($isChild) { $i['parent'] } else { $null }) }
}
$rows = @($rows)
if ($Json) { $rows | ConvertTo-Json -Depth 4 }
else {
    "Staffing: $($rows.Count) items in working states ($($working -join ', '))"
    foreach ($r in $rows) { "- #$($r.id) [$($r.state)] $($r.action.ToUpper()): $($r.why)$(if ($r.parent) { " (item of #$($r.parent))" })" }
    $need = @($rows | Where-Object { $_.action -ne 'ok' })
    if ($need) { ""; "Start a worker chat for each START and send on or restart each RESUME, one chat per item. Starting none is not an option while the item holds a WIP slot." }
}
exit $(if (@($rows | Where-Object { $_.action -ne 'ok' }).Count) { 1 } else { 0 })
