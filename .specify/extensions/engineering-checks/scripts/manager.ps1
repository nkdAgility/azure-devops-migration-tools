# One manager pass: pulls work into free slots, reports work whose policy passes (its worker moves it),
# finds hung work, and writes what is waiting on the operator to .specify/manager/attention.md.
# Prints the report as JSON. The harness starts or resumes the WKRs the report's actions name.
param([string]$Root = '.', [switch]$WhatIf)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$cfg = Get-WorkflowConfig -Root $Root
# Adoption must be complete before any pass: without the docs plan and the systems list, every item fails at In review.
$docsRoot = if ($cfg.ContainsKey('docsRoot') -and $cfg.docsRoot) { "$($cfg.docsRoot)".TrimEnd('/') } elseif ($cfg.ContainsKey('specRoot') -and $cfg.specRoot) { "$($cfg.specRoot)".TrimEnd('/') } else { 'docs/specs' }
$missing = @(@('.specify/adopt/docs-plan.md', "$docsRoot/systems.md") | Where-Object { -not (Test-Path (Join-Path $Root $_)) })
if ($missing) { Write-Error "adoption incomplete: $($missing -join ', ') missing. Start a worker to finish adoption (adopt-docs) before any other item."; exit 1 }
$report = Invoke-WorkflowManager -Config $cfg -Root $Root -WhatIf:$WhatIf
$dir = Join-Path $Root '.specify/manager'; New-ManagerDir $dir
# archive: workers whose item is finished (Closed or Removed) and whose branch has no open pull request.
$ad = Get-BoardAdapter $cfg $Root
$report['archive'] = @(& (Get-Module Workflow) {
    param($cfg, $ad, $Root)
    $script:StoreRoot = $Root
    foreach ($i in @(& $ad.GetItems)) {
        $w = Get-StoredWkr $i.id
        if (-not $w -or -not (Test-IsFinished $cfg $i.state)) { continue }
        Push-Location $Root; try { $open = gh pr list --head (Get-TopicBranch $Root $i.id) --state open --json number 2>$null | ConvertFrom-Json } finally { Pop-Location }
        if (-not @($open).Count) { @{ id = $i.id; wkr = "$w"; state = $i.state } }
    }
} $cfg $ad $Root)
Format-AttentionList $report | Set-Content (Join-Path $dir 'attention.md') -Encoding utf8
$report | ConvertTo-Json -Depth 6
exit 0