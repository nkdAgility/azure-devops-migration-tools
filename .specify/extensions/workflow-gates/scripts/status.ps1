# The facts for a status report: one row per WP that has a WKR or is In Progress, read from the board, the
# manager's board state, each item's record and GitHub. It cannot see the WKR sessions: the manager adds each WKR's
# state (working, waiting on the operator, waiting on CI, stuck) from its session tools, and says where a WKR's own account
# disagrees with these facts.
#   pwsh .specify/extensions/workflow-gates/scripts/status.ps1 [-Root <repo>]
# It prints JSON only (-Json is still accepted and changes nothing).
param([string]$Root = '.', [switch]$Json)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$cfg = Get-WorkflowConfig -Root $Root
$ad = Get-BoardAdapter $cfg $Root
$now = (Get-Date).ToUniversalTime()
function Format-Age($t) { if (-not $t) { return '' }; $m = [int]($now - ([datetime]$t).ToUniversalTime()).TotalMinutes; if ($m -lt 60) { "$m min" } elseif ($m -lt 2880) { "$([int]($m / 60)) h" } else { "$([int]($m / 1440)) d" } }

$inProgress = @($cfg.states | Where-Object { $_.category -eq 'In Progress' } | ForEach-Object { $_.name })
$all = @(& $ad.GetItems)
# Every pull request read once, with its checks, rather than one call per row (#185).
Push-Location $Root
try { $prs = @(gh pr list --state open --limit 200 --json number,isDraft,state,headRefName,statusCheckRollup 2>$null | ConvertFrom-Json) } finally { Pop-Location }
# Each row's open questions, read in parallel: reading an item's record from its issue takes seconds (#185).
$rowIds = & (Get-Module Workflow) { param($all, $Root, $inProgress) $script:StoreRoot = $Root; @($all | Where-Object { (Get-StoredWkr $_.id) -or $_.state -in $inProgress } | ForEach-Object { $_.id }) } $all $Root $inProgress
$modulePath = Join-Path $PSScriptRoot '..\workflow\Workflow.psm1'
$fullRoot = (Resolve-Path $Root).Path
$questions = @{}
@($all | Where-Object { $_.id -in $rowIds }) | ForEach-Object -ThrottleLimit 8 -Parallel {
    Import-Module $using:modulePath -Force
    $q = & (Get-Module Workflow) { param($i, $r) $script:StoreRoot = $r; @(Get-OperatorQuestions (Get-ItemEvidence $i $r) $i | ForEach-Object { $_.id }) } $_ $using:fullRoot
    [pscustomobject]@{ id = "$($_.id)"; q = @($q) }
} | ForEach-Object { $questions[$_.id] = @($_.q) }
# The item helpers are the module's own (not exported): the rows are gathered inside it.
$rows = & (Get-Module Workflow) {
param($all, $Root, $inProgress, $now, $prs, $questions)
function Format-Age($t) { if (-not $t) { return '' }; $m = [int]($now - ([datetime]$t).ToUniversalTime()).TotalMinutes; if ($m -lt 60) { "$m min" } elseif ($m -lt 2880) { "$([int]($m / 60)) h" } else { "$([int]($m / 1440)) d" } }
$script:StoreRoot = $Root
foreach ($i in $all) {
    $wkr = Get-StoredWkr $i.id
    # Only board rows are read further: the evidence read is slow, and most open issues are not rows (#185).
    if (-not $wkr -and $i.state -notin $inProgress) { continue }
    # A stored label such as [WKR#530][Refining] carries the state from when it was stored: show the board's state now.
    if ($wkr) { $wkr = "$wkr" -replace '^(\[(?:WKR|BUG|PBI|FBK)[^\]]*\])\[[^\]]*\]', "`$1[$($i.state)]" }
    # The item's pull request, from the one read of all of them: the one on its topic/<id> branch, open first (#185).
    $pr = @($prs | Where-Object { "$($_.headRefName)" -match "^topic/$($i.id)(-|$)" } | Sort-Object { $_.state -ne 'OPEN' }) | Select-Object -First 1
    $ci = if ($pr -and $pr.statusCheckRollup) {
        $c = @($pr.statusCheckRollup)
        # A check run has status and conclusion; a status context has state.
        $v = @($c | ForEach-Object { $q = $_.PSObject.Properties; if ($q['conclusion'] -and $q['conclusion'].Value) { $q['conclusion'].Value } elseif ($q['status'] -and $q['status'].Value -ne 'COMPLETED') { 'RUNNING' } elseif ($q['state']) { $q['state'].Value } })
        if ($v | Where-Object { $_ -in 'FAILURE', 'CANCELLED', 'TIMED_OUT', 'ERROR', 'ACTION_REQUIRED' }) { 'failing' }
        elseif ($v | Where-Object { $_ -in 'RUNNING', 'PENDING', 'EXPECTED', 'QUEUED' }) { 'running' } else { 'passing' }
    } else { '' }
    $blocked = @($i.tags | Where-Object { $_ -match '^(blocked|spec-reconcile-required|more-information-needed)' })
    [ordered]@{
        wkr       = if ($wkr) { "$wkr" } else { '(none)' }
        item      = $i.id
        title     = $i.title
        type      = $i.type
        state     = $i.state
        inState   = Format-Age (Get-StateSince $i)
        lastSeen  = Format-Age (Get-LastActivity $i $Root)
        questions = @($questions["$($i.id)"])
        blocked   = $blocked
        pr        = if ($pr) { "#$($pr.number) $(if ($pr.state -ne 'OPEN') { $pr.state.ToLower() } elseif ($pr.isDraft) { 'draft' } else { 'ready' })" } else { '' }
        ci        = $ci
    }
}
} $all $Root $inProgress $now $prs $questions
$rows = @($rows)
# WP n/m: each WKR's WPs, in item order.
foreach ($g in ($rows | Group-Object { $_.wkr })) {
    $n = 0; foreach ($r in ($g.Group | Sort-Object { [int]$_.item })) { $n++; $r.wp = "$n/$($g.Count)" }
}
$wip = foreach ($s in $cfg.states | Where-Object { $_.category -eq 'In Progress' }) {
    $c = Get-WipCount $all $s.name
    "$($s.name) $c$(if ($s.wipLimit) { "/$($s.wipLimit)" })"
}
# When the board's parents could not be read, every item counts on its own: the wip line says so.
$pw = if ($ad.ContainsKey('ParentsWarning')) { & $ad.ParentsWarning } else { $null }
if ($pw) { $wip = @(@($wip) + @("$pw")) }
$entry = @($cfg.states | Where-Object { $_.category -eq 'Proposed' } | Select-Object -Last 1 | ForEach-Object { $_.name })
$queued = @($all | Where-Object { $_.state -in $entry }).Count
$runs = @()
Push-Location $Root; try { $out = gh run list --limit 50 --json status,name,headBranch 2>$null } finally { Pop-Location }
if ($LASTEXITCODE -eq 0 -and $out) { $runs = @(("$out" | ConvertFrom-Json) | Where-Object { $_.status -ne 'completed' }) }

# Facts only, as data: the manager draws the cards from them.
[ordered]@{ rows = $rows; wip = @($wip); queued = $queued; runs = $runs } | ConvertTo-Json -Depth 6
exit 0
