# The blind review and the completion report, checked before Building > In review (Output Done 6 and 7).
#   review-done.ps1 -Record   run right after the blind reviewer writes .specify/reviews/blind-review.md: keeps its hash
#                             and the commit it reviewed in board state. A second, different file for the same commit is
#                             refused: the review was edited after the reviewer wrote it.
#   review-done.ps1           the check: the review exists, has no open blockers, is the file the reviewer wrote (same
#                             hash) and reviewed the current commit; the completion report exists, and lists the minor
#                             findings under '## Leftovers'. In escrow (escrow.ps1) open findings and an older review pass.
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
$file = $review
$kept = (Get-StoredItem $Root $id)['blindReview']
$wp = Get-BuildPackage $Root $id
# A later review of the same work package reads only what changed since the last one. A new branch, or the next package,
# starts again with a complete review.
$later = $kept -and [int]$kept['wp'] -eq $wp -and "$($kept['head'])" -ne $head
if ($later) { git -C $Root merge-base --is-ancestor "$($kept['head'])" $head 2>$null; $later = $LASTEXITCODE -eq 0 }
$round = if (-not $kept -or ("$($kept['head'])" -ne $head -and -not $later)) { 1 } else { [Math]::Max(1, [int]$kept['round']) + [int][bool]$later }
if ($Brief) {
    $in = Get-ReviewInputs
    if ($later) { $in['the diff'].line = "- the diff: git diff $($kept['head'])..HEAD, only the files that git diff --name-only origin/main...HEAD lists`n- the last review: .specify/reviews/blind-review.md, for the blockers to check; write yours over it" }
    $lines = @($in.Values | ForEach-Object { $_.line })
    $which = if ($later) { "This is a later review: read only the changes since the last one." } else { "This is the first review: it is complete." }
    $out = Join-Path $Root '.specify/reviews/review-inputs.md'
    New-Item -ItemType Directory -Force (Split-Path $out) | Out-Null
    Set-Content $out (@("Inputs for the blind review of #$id. $which Read each one. End the review with the lines Open blockers: N and Minor findings: N, then a Read: section that lists each input.", '') + $lines)
    $lines
    exit 0
}
if (-not (Test-Path $review)) { Write-Error "no blind review: .specify/reviews/blind-review.md was not written (run the blind review)."; exit 1 }
$hash = (Get-FileHash $review -Algorithm SHA256).Hash
# The result of the review just recorded: open blockers fail the step, and after two rounds of fixes the operator chooses.
function Exit-WithReview([int]$Round) {
    $why = Get-ReviewProblem $file $Root $id
    if (-not $why) { 'no open blockers'; exit 0 }
    if ($Round -ge 3 -and -not (Get-ItemEscrow $Root $id)) { $why += ". That is two rounds of fixes: stop, show the operator the blockers, and ask him to choose: move that part to the next work package, accept the risk (escrow.ps1 -Id $id -Accept), or allow one more round" }
    [Console]::Error.WriteLine($why); exit 1
}
if ($Record) {
    # The review ends with its counts, 'Open blockers: N' and 'Minor findings: N'. A review without them is not recorded; one
    # recorded without any count (before this check) counts as no review, so the review step runs again for the same commit.
    $count = Get-ReviewCount $review
    if (-not (@(Get-Content $review) | Where-Object { $_ -match '^\s*\**Open blockers:?\**:?\s*\d+\s*\.?\s*$' })) {
        if ($kept -and "$($kept['hash'])" -eq $hash -and $count.problem) { Set-StoredItemValue $Root $id 'blindReview' $null }
        Write-Error "the blind review has no 'Open blockers: N' line, so it is not a review: run the blind review step again."
        exit 1
    }
    if ($count.unread.Count) { Write-Error "the blind review is not complete: these files were not read. Have them reviewed, then record it again: $($count.unread -join '; ')"; exit 1 }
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
    if ($kept -and "$($kept['head'])" -eq $head -and "$($kept['hash'])" -ne $hash) { Write-Error "a blind review of $($head.Substring(0,7)) is already recorded, and there is one review per head commit: fix its blockers together in one commit, then review that commit."; exit 1 }
    if ($kept -and "$($kept['head'])" -eq $head) { "blind review of $($head.Substring(0,7)) already recorded"; Exit-WithReview $round }
    Set-StoredItemValue $Root $id 'blindReview' @{ hash = $hash; head = $head; round = $round; wp = $wp; at = (Get-Date).ToUniversalTime().ToString('o') }
    "blind review of $($head.Substring(0,7)) recorded (review $round of this work package)"
    # Recording is the review step's own check too: open blockers fail it.
    Exit-WithReview $round
}
$escrow = Get-ItemEscrow $Root $id
$fail = [System.Collections.Generic.List[string]]::new()
if (-not $kept) { $fail.Add('the blind review was never recorded (review-done.ps1 -Record runs right after the reviewer writes it)') }
elseif ("$($kept['hash'])" -ne $hash) { $fail.Add('blind-review.md differs from the file the reviewer wrote: it was edited afterwards') }
elseif (-not $escrow -and "$($kept['head'])" -ne $head -and -not (Test-NoCodeChange $Root "$($kept['head'])" $head (Get-WorkflowConfig))) { $fail.Add("the blind review is of $("$($kept['head'])".Substring(0,7)), not the current commit $($head.Substring(0,7)): review the latest code again") }
if ($why = Get-ReviewProblem $review $Root $id) { $fail.Add($why) }
if (-not (Test-Path $report) -or -not "$(Get-Content $report -Raw)".Trim()) { $fail.Add('no completion report: .specify/reviews/completion-report.md') }
elseif ($why = Get-LeftoversProblem $report $review $Root $id) { $fail.Add($why) }
if ($fail.Count) { Write-Error ($fail -join '; '); exit 1 }
"blind review and completion report ok"
exit 0
