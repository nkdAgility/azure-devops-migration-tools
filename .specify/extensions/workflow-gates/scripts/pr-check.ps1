# The simple workflow's pull request policy before Validating: the item's pull request (head topic/<id>-*) is open,
# every check has passed and no review thread is open. -PrJson takes gh's output instead of calling gh (tests).
param([Parameter(Mandatory)]$Id, [string]$Root = '.', [string]$PrJson)
$ErrorActionPreference = 'Stop'
$Id = "$Id".TrimStart('#')
if (-not $PrJson) {
    Push-Location $Root
    try { $PrJson = gh pr list --state open --json number,headRefName,statusCheckRollup,reviewDecision,latestReviews 2>$null; if ($LASTEXITCODE -ne 0) { 'cannot read pull requests'; exit 1 } } finally { Pop-Location }
}
$pr = @("$PrJson" | ConvertFrom-Json | Where-Object { "$($_.headRefName)" -match "^topic/$Id(-|$)" }) | Select-Object -First 1
if (-not $pr) { "no open pull request for #$Id"; exit 1 }
$bad = @(@($pr.statusCheckRollup) | Where-Object { $_ } | Where-Object {
    $p = $_.PSObject.Properties
    $c = if ($p['conclusion'] -and $p['conclusion'].Value) { "$($p['conclusion'].Value)" } elseif ($p['state']) { "$($p['state'].Value)" } else { '' }
    $c -notin 'SUCCESS', 'NEUTRAL', 'SKIPPED'
})
if ($bad.Count) { "#$($pr.number): $($bad.Count) check(s) not passed"; exit 1 }
if ($pr.PSObject.Properties['reviewDecision'] -and "$($pr.reviewDecision)" -eq 'CHANGES_REQUESTED') { "#$($pr.number) has an open review thread (changes requested)"; exit 1 }
"#$($pr.number) is open with CI passing and no open review thread"
exit 0
