# The blind review and the completion report, checked before Building > In review (Output Done 6 and 7).
#   review-done.ps1 -Record   run right after the blind reviewer writes .specify/reviews/blind-review.md: keeps its hash
#                             and the commit it reviewed in board state. A second, different file for the same commit is
#                             refused: the review was edited after the reviewer wrote it.
#   review-done.ps1           the check: the review exists, has no open findings, is the file the reviewer wrote (same
#                             hash) and reviewed the current commit; the completion report exists.
#   review-done.ps1 -Brief    writes .specify/reviews/review-inputs.md, the list of this item's inputs the reviewer reads
#                             and names in its Read: section; the workflow runs it before the blind review starts.
param([switch]$Record, [switch]$Brief, [string]$Root = '.')
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$review = Join-Path $Root '.specify/reviews/blind-review.md'
$report = Join-Path $Root '.specify/reviews/completion-report.md'
$id = (Get-Content (Join-Path $Root '.specify/items/current.json') -Raw | ConvertFrom-Json).number
$head = "$(git -C $Root rev-parse HEAD 2>$null)".Trim()
# The inputs a blind review reads and names in its Read: section (#284): the issue, the repo's rules and the diff always,
# and the spec, plan and contracts where the item has them. Each with the pattern that finds it named, and its line.
function Get-ReviewInputs {
    $folder = Get-ItemFolder $Root $id
    $rel = if ($folder) { [IO.Path]::GetRelativePath((Resolve-Path $Root).Path, $folder) -replace '\\', '/' } else { $null }
    $in = [ordered]@{
        'the issue'        = @{ pat = "(?i)\bissue\b|#$id\b|/issues/$id\b"; line = "- the issue: #$id" }
        "the repo's rules" = @{ pat = '(?i)\brules?\b|constitution|claude\.md|agents?\.md'; line = "- the repo's rules: its agent rule files and .specify/memory/constitution.md" }
        'the diff'         = @{ pat = '(?i)\bdiff\b'; line = '- the diff: git diff origin/main...HEAD' }
    }
    if ($folder -and (Test-Path (Join-Path $folder 'spec.md'))) { $in['the spec'] = @{ pat = '(?i)spec\.md|\bspec\b'; line = "- the spec: $rel/spec.md" } }
    if ($folder -and (Test-Path (Join-Path $folder 'plan.md'))) { $in['the plan'] = @{ pat = '(?i)plan\.md|\bplan\b'; line = "- the plan: $rel/plan.md" } }
    if ($folder -and (Test-Path (Join-Path $folder 'contracts'))) { $in['the contracts'] = @{ pat = '(?i)\bcontracts?\b'; line = "- the contracts: $rel/contracts/" } }
    $in
}
if ($Brief) {
    $lines = @((Get-ReviewInputs).Values | ForEach-Object { $_.line })
    $out = Join-Path $Root '.specify/reviews/review-inputs.md'
    New-Item -ItemType Directory -Force (Split-Path $out) | Out-Null
    Set-Content $out (@("Inputs for the blind review of #$id. Read each one. End the review with a Read: section that lists them, then the line Open findings: N, the number of findings still open.", '') + $lines)
    $lines
    exit 0
}
if (-not (Test-Path $review)) { Write-Error "no blind review: .specify/reviews/blind-review.md was not written (run the blind review)."; exit 1 }
$hash = (Get-FileHash $review -Algorithm SHA256).Hash
$kept = & (Get-Module Workflow) { param($i) $s = Read-BoardState; (Get-ItemRecord $s $i)['blindReview'] } $id
if ($Record) {
    # The review ends with its count, 'Open findings: N'. A review without one is not recorded; one recorded without it
    # (before this check) counts as no review, so the review step runs again for the same commit.
    if (-not (@(Get-Content $review) | Where-Object { $_ -match '^\s*\**Open findings:?\**:?\s*\d+\s*\.?\s*$' })) {
        if ($kept -and "$($kept['hash'])" -eq $hash) { & (Get-Module Workflow) { param($i) $s = Read-BoardState; (Get-ItemRecord $s $i).Remove('blindReview'); Write-BoardState $s } $id }
        Write-Error "the blind review has no 'Open findings: N' line, so it is not a review: run the blind review step again."
        exit 1
    }
    # The review ends with a 'Read:' section naming each input it read (#284): the issue, the repo's rules and the diff
    # always, and the spec, plan and contracts where the item has them. A review that misses one is not recorded.
    $rt = (Get-Content $review -Raw) -replace "`r`n", "`n"
    $rm = [regex]::Match($rt, '(?ms)^[ \t]*(#+[ \t]*)?\**Read:?\**:?(?<b>.*)\z')
    $missing = @()
    if (-not $rm.Success -or -not $rm.Groups['b'].Value.Trim()) { $missing = @('the Read: section') }
    else {
        $b = $rm.Groups['b'].Value
        $need = Get-ReviewInputs
        $missing = @($need.Keys | Where-Object { $b -notmatch $need[$_].pat })
    }
    if ($missing.Count) {
        # Fix, not redo: a review that read an input but did not list it is kept. Add the lines, then record it again.
        $add = @(if ($missing -contains 'the Read: section') { 'Read:'; (Get-ReviewInputs).Values | ForEach-Object { $_.line } } else { $need.Keys | Where-Object { $missing -contains $_ } | ForEach-Object { $need[$_].line } })
        [Console]::Error.WriteLine("the blind review does not list $($missing -join ', '). If the reviewer read it, add these lines at the end of .specify/reviews/blind-review.md and run review-done.ps1 -Record again; only a review that did not read it is run again:`n$($add -join "`n")")
        exit 1
    }
    # One review per head commit (#284): a second, different review of a commit already reviewed is refused. The same
    # file recorded again is the same review.
    if ($kept -and "$($kept['head'])" -eq $head -and "$($kept['hash'])" -ne $hash) { Write-Error "a blind review of $($head.Substring(0,7)) is already recorded, and there is one review per head commit: fix its findings together in one commit, then review that commit."; exit 1 }
    if ($kept -and "$($kept['head'])" -eq $head) { "blind review of $($head.Substring(0,7)) already recorded" ; & pwsh -NoProfile -File (Join-Path $PSScriptRoot 'open-findings.ps1') -File $review; exit $LASTEXITCODE }
    & (Get-Module Workflow) { param($i, $h, $c) $s = Read-BoardState; (Get-ItemRecord $s $i)['blindReview'] = @{ hash = $h; head = $c; at = (Get-Date).ToUniversalTime().ToString('o') }; Write-BoardState $s } $id $hash $head
    "blind review of $($head.Substring(0,7)) recorded"
    # Recording is the review step's own check too: open findings fail it.
    & pwsh -NoProfile -File (Join-Path $PSScriptRoot 'open-findings.ps1') -File $review
    exit $LASTEXITCODE
}
$fail = [System.Collections.Generic.List[string]]::new()
if (-not $kept) { $fail.Add('the blind review was never recorded (review-done.ps1 -Record runs right after the reviewer writes it)') }
elseif ("$($kept['hash'])" -ne $hash) { $fail.Add('blind-review.md differs from the file the reviewer wrote: it was edited afterwards') }
elseif ("$($kept['head'])" -ne $head -and -not (Test-NoCodeChange $Root "$($kept['head'])" $head (Get-WorkflowConfig))) { $fail.Add("the blind review is of $("$($kept['head'])".Substring(0,7)), not the current commit $($head.Substring(0,7)): review the latest code again") }
& pwsh -NoProfile -File (Join-Path $PSScriptRoot 'open-findings.ps1') -File $review 2>&1 | Out-Null
if ($LASTEXITCODE -ne 0) { $fail.Add('the blind review has open findings') }
if (-not (Test-Path $report) -or -not "$(Get-Content $report -Raw)".Trim()) { $fail.Add('no completion report: .specify/reviews/completion-report.md') }
if ($fail.Count) { Write-Error ($fail -join '; '); exit 1 }
"blind review and completion report ok"
exit 0
