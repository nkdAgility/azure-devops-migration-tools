# The facts for a status report: one row per WP that has a WKR or is In Progress, read from the board, the
# manager's board state, each item's record and GitHub. It cannot see the WKR sessions: the manager adds each WKR's
# state (working, waiting on Martin, waiting on CI, stuck) from its session tools, and says where a WKR's own account
# disagrees with these facts.
#   pwsh .specify/extensions/engineering-checks/scripts/status.ps1 [-Root <repo>] [-Json]
param([string]$Root = '.', [switch]$Json)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$cfg = Get-WorkflowConfig -Root $Root
$ad = Get-BoardAdapter $cfg $Root
$now = (Get-Date).ToUniversalTime()
function Format-Age($t) { if (-not $t) { return '' }; $m = [int]($now - ([datetime]$t).ToUniversalTime()).TotalMinutes; if ($m -lt 60) { "$m min" } elseif ($m -lt 2880) { "$([int]($m / 60)) h" } else { "$([int]($m / 1440)) d" } }

$inProgress = @($cfg.states | Where-Object { $_.category -eq 'In Progress' } | ForEach-Object { $_.name })
$all = @(& $ad.GetItems)
# The item helpers are the module's own (not exported): the rows are gathered inside it.
$rows = & (Get-Module Workflow) {
param($all, $Root, $inProgress, $now)
function Format-Age($t) { if (-not $t) { return '' }; $m = [int]($now - ([datetime]$t).ToUniversalTime()).TotalMinutes; if ($m -lt 60) { "$m min" } elseif ($m -lt 2880) { "$([int]($m / 60)) h" } else { "$([int]($m / 1440)) d" } }
$script:StoreRoot = $Root
foreach ($i in $all) {
    $wkr = Get-StoredWkr $i.id
    $ev = Get-ItemEvidence $i $Root
    if (-not $wkr) { $m = [regex]::Match($ev, '(?m)^WKR:\s*(\S+)'); if ($m.Success) { $wkr = $m.Groups[1].Value } }
    if (-not $wkr -and $i.state -notin $inProgress) { continue }
    # A stored label such as [WKR#530][Refining] carries the state from when it was stored: show the board's state now.
    if ($wkr) { $wkr = "$wkr" -replace '^(\[WKR[^\]]*\])\[[^\]]*\]', "`$1[$($i.state)]" }
    $iroot = Get-ItemRoot $i $Root
    $branch = Get-TopicBranch $iroot $i.id
    $pr = $null
    Push-Location $Root; try { $all2 = gh pr view $branch --json number,isDraft,state,statusCheckRollup 2>&1 } finally { Pop-Location }
    if ($LASTEXITCODE -eq 0) { $pr = (($all2 | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] }) -join "`n") | ConvertFrom-Json }
    $ci = if ($pr -and $pr.statusCheckRollup) {
        $c = @($pr.statusCheckRollup)
        # A check run has status and conclusion; a status context has state.
        $v = @($c | ForEach-Object { $q = $_.PSObject.Properties; if ($q['conclusion'] -and $q['conclusion'].Value) { $q['conclusion'].Value } elseif ($q['status'] -and $q['status'].Value -ne 'COMPLETED') { 'RUNNING' } elseif ($q['state']) { $q['state'].Value } })
        if ($v | Where-Object { $_ -in 'FAILURE', 'CANCELLED', 'TIMED_OUT', 'ERROR', 'ACTION_REQUIRED' }) { 'failing' }
        elseif ($v | Where-Object { $_ -in 'RUNNING', 'PENDING', 'EXPECTED', 'QUEUED' }) { 'running' } else { 'passing' }
    } else { '' }
    $blocked = @($i.tags | Where-Object { $_ -match '^(blocked|outcome-check-failed|spec-reconcile-required|more-information-needed)' })
    [ordered]@{
        wkr       = if ($wkr) { "$wkr" } else { '(none)' }
        item      = $i.id
        title     = $i.title
        state     = $i.state
        inState   = Format-Age (Get-StateSince $i)
        lastSeen  = Format-Age (Get-LastActivity $i $Root)
        questions = @(Get-OpenQuestions $ev | ForEach-Object { $_.id })
        blocked   = $blocked
        pr        = if ($pr) { "#$($pr.number) $(if ($pr.state -ne 'OPEN') { $pr.state.ToLower() } elseif ($pr.isDraft) { 'draft' } else { 'ready' })" } else { '' }
        ci        = $ci
    }
}
} $all $Root $inProgress $now
$rows = @($rows)
# WP n/m: each WKR's WPs, in item order.
foreach ($g in ($rows | Group-Object { $_.wkr })) {
    $n = 0; foreach ($r in ($g.Group | Sort-Object { [int]$_.item })) { $n++; $r.wp = "$n/$($g.Count)" }
}
$wip = foreach ($s in $cfg.states | Where-Object { $_.category -eq 'In Progress' }) {
    $c = @($all | Where-Object { $_.state -eq $s.name }).Count
    "$($s.name) $c$(if ($s.wipLimit) { "/$($s.wipLimit)" })"
}
$entry = @($cfg.states | Where-Object { $_.category -eq 'Proposed' } | Select-Object -Last 1 | ForEach-Object { $_.name })
$queued = @($all | Where-Object { $_.state -in $entry }).Count
$runs = @()
Push-Location $Root; try { $out = gh run list --limit 50 --json status,name,headBranch 2>$null } finally { Pop-Location }
if ($LASTEXITCODE -eq 0 -and $out) { $runs = @(("$out" | ConvertFrom-Json) | Where-Object { $_.status -ne 'completed' }) }

if ($Json) { [ordered]@{ rows = $rows; wip = @($wip); queued = $queued; runs = $runs } | ConvertTo-Json -Depth 6; exit 0 }

$ask = @($rows | Where-Object { $_.questions.Count -or $_.blocked.Count })
"## Waiting on Martin"
if ($ask) { $ask | ForEach-Object { "- $($_.wkr) #$($_.item): $((@($_.questions) + @($_.blocked)) -join ', ')" } } else { '- nothing recorded on the items (the manager adds QUESTIONs asked in chat)' }
''
"## WIP: $(@($wip) -join ' · ') · waiting in $($entry -join ', '): $queued"
"## Paid runs going: $($runs.Count)$(if ($runs) { ' (' + (($runs | ForEach-Object { "$($_.name) on $($_.headBranch)" }) -join '; ') + ')' })"
''
'| WKR | WP | Item | State (for) | Worker state | Last activity | PR | CI | Worker''s next step |'
'|---|---|---|---|---|---|---|---|---|'
foreach ($r in ($rows | Sort-Object { $_.wkr }, { [int]$_.item })) {
    "| $($r.wkr) | $($r.wp) | #$($r.item) $($r.title) | $($r.state) ($($r.inState)) | (not checked) | $($r.lastSeen) | $($r.pr) | $($r.ci) | (not checked) |"
}
exit 0
