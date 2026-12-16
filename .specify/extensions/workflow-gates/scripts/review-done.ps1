# The blind review and the completion report, checked before Building > In review (Output Done 6 and 7).
#   review-done.ps1 -Record   run right after the blind reviewer writes .specify/reviews/blind-review.md: keeps its hash
#                             and the commit it reviewed in board state. A second, different file for the same commit is
#                             refused: the review was edited after the reviewer wrote it.
#   review-done.ps1           the check: the review exists, has no open findings, is the file the reviewer wrote (same
#                             hash) and reviewed the current commit; the completion report exists.
param([switch]$Record, [string]$Root = '.')
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$review = Join-Path $Root '.specify/reviews/blind-review.md'
$report = Join-Path $Root '.specify/reviews/completion-report.md'
$id = (Get-Content (Join-Path $Root '.specify/items/current.json') -Raw | ConvertFrom-Json).number
$head = "$(git -C $Root rev-parse HEAD 2>$null)".Trim()
if (-not (Test-Path $review)) { Write-Error "no blind review: .specify/reviews/blind-review.md was not written (run the blind review)."; exit 1 }
$hash = (Get-FileHash $review -Algorithm SHA256).Hash
$kept = & (Get-Module Workflow) { param($i) $s = Read-BoardState; (Get-ItemRecord $s $i)['blindReview'] } $id
if ($Record) {
    # The review ends with a 'Read:' section naming each input it read (#284): the issue, the repo's rules and the diff
    # always, and the spec, plan and contracts where the item has them. A review that misses one is not recorded.
    $rt = (Get-Content $review -Raw) -replace "`r`n", "`n"
    $rm = [regex]::Match($rt, '(?ms)^[ \t]*(#+[ \t]*)?\**Read:?\**:?(?<b>.*)\z')
    $missing = @()
    if (-not $rm.Success -or -not $rm.Groups['b'].Value.Trim()) { $missing = @('the Read: section') }
    else {
        $b = $rm.Groups['b'].Value
        $folder = Get-ItemFolder $Root $id
        $need = [ordered]@{ 'the issue' = "(?i)\bissue\b|#$id\b|/issues/$id\b"; "the repo's rules" = '(?i)\brules?\b|constitution|claude\.md|agents?\.md'; 'the diff' = '(?i)\bdiff\b' }
        if ($folder -and (Test-Path (Join-Path $folder 'spec.md'))) { $need['the spec'] = '(?i)spec\.md|\bspec\b' }
        if ($folder -and (Test-Path (Join-Path $folder 'plan.md'))) { $need['the plan'] = '(?i)plan\.md|\bplan\b' }
        if ($folder -and (Test-Path (Join-Path $folder 'contracts'))) { $need['the contracts'] = '(?i)\bcontracts?\b' }
        $missing = @($need.Keys | Where-Object { $b -notmatch $need[$_] })
    }
    if ($missing.Count) { [Console]::Error.WriteLine("the blind review does not list what it read, or missed $($missing -join ', '): run it again; a refused review is not the commit's one review."); exit 1 }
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
