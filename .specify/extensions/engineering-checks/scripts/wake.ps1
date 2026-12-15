# Wakes a worker when what its item waits on changes (#332). The harness sends no event when CI passes, a pull request
# merges or another item closes, so a worker that records such a wait starts this in the background (run_in_background)
# and ends its turn: the harness wakes the worker when it exits. It exits as soon as the recorded wait clears (CI
# finished, the other item closed, the item moved on), the item's pull request changes (its checks finish, it merges, it
# is closed, it leaves the merge queue), or -Hours pass, and prints what changed.
#   pwsh .specify/extensions/engineering-checks/scripts/wake.ps1 -Id <n> [-Hours 8] [-PollSeconds 60]
param([int]$Id, [double]$Hours = 8, [int]$PollSeconds = 60, [string]$Root = '.')
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
if (-not $Id) {
    $cur = Join-Path $Root '.specify/items/current.json'
    if (Test-Path $cur) { $Id = [int](Get-Content $cur -Raw | ConvertFrom-Json).number }
}
if (-not $Id) { Write-Error 'name the item: wake.ps1 -Id <n>'; exit 1 }
$full = (Resolve-Path $Root).Path
$cfg = Get-WorkflowConfig -Root $Root
$ad = Get-BoardAdapter $cfg $Root
# The item's pull request, as one comparable line: state, draft, queue and the outcome of its checks.
function Get-PrLine {
    $raw = gh pr list --state all --json number,state,headRefName,isDraft,mergeStateStatus,statusCheckRollup 2>$null
    if ($LASTEXITCODE -ne 0) { return $null }
    $pr = @("$raw" | ConvertFrom-Json | Where-Object { "$($_.headRefName)" -match "^topic/$Id(-|$)" } | Sort-Object number -Descending) | Select-Object -First 1
    if (-not $pr) { return 'none' }
    $checks = @($pr.statusCheckRollup | ForEach-Object { if ($_.conclusion) { "$($_.conclusion)" } elseif ($_.state) { "$($_.state)" } else { "$($_.status)" } })
    $run = if (@($checks | Where-Object { $_ -in 'IN_PROGRESS', 'QUEUED', 'PENDING', 'EXPECTED', 'WAITING' }).Count) { 'running' } elseif (@($checks | Where-Object { $_ -in 'FAILURE', 'ERROR', 'CANCELLED', 'TIMED_OUT', 'ACTION_REQUIRED' }).Count) { 'failed' } elseif ($checks.Count) { 'passed' } else { 'none' }
    "#$($pr.number) $($pr.state) draft=$($pr.isDraft) merge=$($pr.mergeStateStatus) checks=$run"
}
function Get-WaitLine {
    try { $item = & $ad.GetItem $Id } catch { return $null }
    $w = & (Get-Module Workflow) { param($c, $i, $a, $r) $script:StoreRoot = $r; Get-ItemWait $c $i $a $r } $cfg $item $ad $full
    if ($w) { Format-Wait $w } else { 'none' }
}
$wait0 = Get-WaitLine; $pr0 = Get-PrLine
"watching #${Id}: $wait0; pull request $pr0"
$until = (Get-Date).AddHours($Hours)
while ((Get-Date) -lt $until) {
    Start-Sleep -Seconds $PollSeconds
    $wait = Get-WaitLine; $pr = Get-PrLine
    if ($null -eq $wait -or $null -eq $pr) { continue }  # a failed read (a rate limit) is not a change
    if ($wait -ne $wait0 -or $pr -ne $pr0) {
        "#$Id changed: wait '$wait0' -> '$wait'; pull request '$pr0' -> '$pr'. Act on it now: run next.ps1 for the next step."
        exit 0
    }
}
"#$Id has not changed in $Hours hours ($wait0; pull request $pr0): check why, then record the wait again and start wake.ps1 again"
exit 0
