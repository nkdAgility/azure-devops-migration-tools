# Records one gate's evidence (its confidence file) on the item and moves it on through the policy.
param([Parameter(Mandatory)][ValidateSet('output','outcome')][string]$Gate)
$ErrorActionPreference = 'Stop'
# The item is read once; the evidence is recorded on, and the move made for, that same item.
$id = (Get-Content .specify/items/current.json -Raw | ConvertFrom-Json).number
$conf = ".specify/reviews/$Gate-confidence.md"
if (-not (Test-Path $conf)) { Write-Error "$conf was not written."; exit 1 }
$section = if ($Gate -eq 'output') { 'Output done evidence' } else { 'Outcome done' }
$body = Get-Content $conf -Raw
if ($Gate -eq 'outcome') {
    # The outcome checks must have passed for this item, on this commit, in the latest attempt.
    Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
    $report = '.specify/reviews/outcome-checks.md'
    if (-not (Test-Path $report)) { Write-Error "$report was not written: the outcome checks have not passed."; exit 1 }
    if (Test-Path .specify/reviews/outcome-attempt-pending) { Write-Error "an outcome check attempt did not record its start; run the outcome checks again."; exit 1 }
    $r = (Get-Content $report -Raw) -replace "`r`n", "`n"
    $wkr = Get-ItemRecordPath '.' $id
    $history = if (Test-Path $wkr) { (Get-Content $wkr -Raw) -replace "`r`n", "`n" } else { '' }
    $head = git rev-parse HEAD
    # The report itself must be a pass for this item at this commit (an earlier pass on the WKR cannot stand in
    # for a report about another item), and it must close the latest attempt recorded on the WKR.
    $own = [regex]::Match($r, '(?m)^Automated outcome checks \(all passed\) for #(\d+) at ([0-9a-f]{40}) attempt [0-9a-f]+:')
    # A pass on an earlier commit still stands when everything changed since is a sync of nkda-speckit's process files
    # (.specify/, .claude/ and the generated speckit skills), never the product (the operator, 2026-12-03).
    if ($own.Success -and $own.Groups[2].Value -ne $head) {
        $changed = @(git diff --name-only "$($own.Groups[2].Value)" $head 2>$null)
        if ($LASTEXITCODE -eq 0 -and -not @($changed | Where-Object { $_ -notmatch '^(\.specify/|\.claude/)|/skills/speckit-[^/]+/' })) { $head = $own.Groups[2].Value }
    }
    $problem = if (-not $own.Success) { "$report is not a pass report" }
        elseif ($own.Groups[1].Value -ne "$id") { "$report is for #$($own.Groups[1].Value), not #$id" }
        elseif ($own.Groups[2].Value -ne $head) { "$report is for $($own.Groups[2].Value), not the current commit $head" }
        else { Get-OutcomeProblem ($history + "`n" + $r) $id $head }
    if ($problem) { Write-Error "$problem; run the outcome checks again."; exit 1 }
    $body = $r + "`n" + $body
}
& (Join-Path $PSScriptRoot 'record.ps1') -Section $section -Body $body -Id $id
$reason = if ($Gate -eq 'output') { 'Output Done: automated checks passed and manual validation scored' } else { 'Outcome Done: outcome checks passed and real-system validation scored' }
& (Join-Path $PSScriptRoot 'advance.ps1') -Reason $reason -Id $id
exit $LASTEXITCODE