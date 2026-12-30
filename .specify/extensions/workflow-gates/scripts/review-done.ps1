# The blind review and the completion report, checked before Building > In review (Output Done 6 and 7).
#   review-done.ps1 -Record   run right after the blind reviewer writes .specify/reviews/blind-review.md: keeps its hash
#                             and the commit it reviewed in board state. A second, different file for the same commit is
#                             refused: the review was edited after the reviewer wrote it.
#   review-done.ps1           the check: the review exists, has no open blockers, is the file the reviewer wrote (same
#                             hash) and reviewed the current commit; the completion report exists, and lists the minor
#                             findings under '## Leftovers'. In escrow (escrow.ps1) open findings and an older review pass.
#   review-done.ps1 -Brief    writes .specify/reviews/review-inputs.md, the list of this item's inputs the reviewer reads
#                             and names in its Read: section; the workflow runs it before the blind review starts. The
#                             last report is moved out of the worktree: the reviewer gets only its open blockers.
# Every review is kept, with its commit, round and work package, and its report beside board state, in
# .specify/manager/reviews of the main checkout. So a rebase or a branch that goes back loses no review and no round.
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
$wp = Get-BuildPackage $Root $id
$stored = Get-StoredItem $Root $id
$all = @($stored['blindReviews'] | Where-Object { $_ })
# The one review kept before every review was.
$one = $stored['blindReview']
if ($one -and -not @($all | Where-Object { "$($_['head'])" -eq "$($one['head'])" -and "$($_['hash'])" -eq "$($one['hash'])" }).Count) { $all += $one }
$store = & (Get-Module Workflow) { param($r) $script:StoreRoot = $r; Join-Path (Split-Path (Get-BoardStatePath) -Parent) 'reviews' } (Resolve-Path $Root).Path
function Get-FileSha([string]$Path) { if (Test-Path $Path) { (Get-FileHash $Path -Algorithm SHA256).Hash } else { '' } }
function Get-KeptPath($Entry) { Join-Path $store "$id-$("$($Entry['hash'])".ToLowerInvariant().Substring(0, 16)).md" }
# The report a kept review left, when it is still there unchanged.
function Get-KeptReport($Entry) {
    if ("$($Entry['hash'])".Length -lt 16) { return $null }
    $p = Get-KeptPath $Entry
    if ((Get-FileSha $p) -eq "$($Entry['hash'])") { return $p }
    if ((Get-FileSha $review) -ne "$($Entry['hash'])") { return $null }
    New-Item -ItemType Directory -Force $store | Out-Null; Copy-Item $review $p -Force; $p
}
# Puts a kept review's report back as blind-review.md, over nothing or over another kept review's report. An edited or a new
# report is left as it is, unless -Force.
function Restore-Review($Entry, [switch]$Force) {
    $now = Get-FileSha $review
    if ($now -eq "$($Entry['hash'])") { return $true }
    if ($now -and -not $Force -and -not @($all | Where-Object { "$($_['hash'])" -eq $now }).Count) { return $false }
    if ($now) { @($all | Where-Object { "$($_['hash'])" -eq $now }) | ForEach-Object { Get-KeptReport $_ | Out-Null } }
    $p = Get-KeptReport $Entry
    if (-not $p) { return $false }
    New-Item -ItemType Directory -Force (Split-Path $review) | Out-Null; Copy-Item $p $review -Force; $true
}
$atHead = @($all | Where-Object { "$($_['head'])" -eq $head }) | Select-Object -Last 1
# Rounds are counted by work package, whatever happened to the branch since.
$ofPackage = @($all | Where-Object { [int]$_['wp'] -eq $wp })
$last = [int](($ofPackage | ForEach-Object { [Math]::Max(1, [int]$_['round']) } | Measure-Object -Maximum).Maximum)
$round = if ($atHead) { [Math]::Max(1, [int]$atHead['round']) } else { $last + 1 }
# Every review covers the parts the item touches (item_parts.py). A later one also checks the blockers left open by the
# newest review of this package still on the branch. With none on the branch, or one whose blockers cannot be listed, the review is complete.
$base = $null; $toCheck = @()
if (-not $atHead) {
    for ($i = $ofPackage.Count - 1; $i -ge 0 -and -not $base; $i--) {
        git -C $Root merge-base --is-ancestor "$($ofPackage[$i]['head'])" $head 2>$null
        if ($LASTEXITCODE -eq 0) { $base = $ofPackage[$i] }
    }
    $p = if ($base) { Get-KeptReport $base }
    $c = if ($p) { Get-ReviewCount $p }
    if (-not $c -or $c.problem -or $c.marked.Count -lt $c.blockers) { $base = $null }
    else { $ok = @($stored['acceptedBlockers'] | Where-Object { $_ } | ForEach-Object { $_['line'] }); $toCheck = @($c.marked | Where-Object { $_ -notin $ok }) }
}
if ($Brief) {
    if ($why = Get-RoundHold $Root $id $head 'blind' (Get-WorkflowConfig -Root $Root)) { [Console]::Error.WriteLine("refused: $why"); exit 1 }
    $in = Get-ReviewInputs
    $back = $atHead -and (Restore-Review $atHead)
    # An earlier report is kept with the others and leaves the worktree, so that no reviewer reads it.
    $now = Get-FileSha $review
    if (-not $back -and $now) {
        $known = @($all | Where-Object { "$($_['hash'])" -eq $now }) | Select-Object -Last 1
        if ($known -and (Get-KeptReport $known)) { Remove-Item $review -Force }
    }
    $parts = @(python3 (Join-Path $PSScriptRoot 'item_parts.py') $Root $id $head)
    if ($LASTEXITCODE -ne 0) { Write-Error 'the parts this item touches could not be listed (item_parts.py)'; exit 1 }
    # What was built is compared with the approved design and docs, whether or not the item changed them.
    $wcfg = Get-WorkflowConfig -Root $Root
    $docDirs = @($(if ($wcfg['designer'] -ne $false) { if ($wcfg['designCanvas']) { $wcfg['designCanvas'] } else { 'docs/design-canvas' } }), $(if ($wcfg['docsRoot']) { $wcfg['docsRoot'] } elseif ($wcfg['specRoot']) { $wcfg['specRoot'] } else { 'docs/specs' }) | Where-Object { $_ -and (Test-Path (Join-Path $Root $_)) })
    if ($docDirs.Count) { $in['the design and docs'] = @{ line = "- the approved design and docs of the parts it touches, in $($docDirs -join ' and ')" } }
    $in['the deviations'] = @{ line = "- $(Get-DeviationBrief $Root (Get-WholeWorkId (Get-BoardAdapter $wcfg $Root) $id))" }
    $in['the parts'] = @{ line = "- the parts this item touches, from every pull request of it, merged or not:`n$((@($parts | Where-Object { $_ }) | ForEach-Object { "  $_" }) -join "`n")" }
    if ($base) { $in['the last round'] = @{ line = "- the last round: git diff $($base['head'])..HEAD shows what has changed since`n- the blockers to check:$(if ($toCheck.Count) { "`n" + (@($toCheck | ForEach-Object { "  $_" }) -join "`n") } else { ' none' })" } }
    $lines = @($in.Values | ForEach-Object { $_.line })
    $which = if ($back) { "This commit is already reviewed, and its review is in .specify/reviews/blind-review.md: do not review it again." } elseif ($base) { "This is a later review: it covers all the parts listed, and checks that each listed blocker is fixed." } else { "This is the first review: it is complete." }
    $out = Join-Path $Root '.specify/reviews/review-inputs.md'
    New-Item -ItemType Directory -Force (Split-Path $out) | Out-Null
    Set-Content $out (@("Inputs for the blind review of #$id. $which Read each one. End the review with the lines Open blockers: N and Minor findings: N, then a Read: section that lists each input.", '') + $lines)
    $lines
    exit 0
}
# The check reads the review of the current code: of this commit, or of one with the same code, or else the newest.
$kept = $atHead
if (-not $Record) {
    if (-not $kept -and $all.Count) {
        $cfg = Get-WorkflowConfig
        for ($i = $all.Count - 1; $i -ge 0 -and -not $kept; $i--) { if (Test-NoCodeChange $Root "$($all[$i]['head'])" $head $cfg) { $kept = $all[$i] } }
        if (-not $kept) { $kept = $all[-1] }
    }
    if ($kept) { Restore-Review $kept | Out-Null }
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
        if ($count.problem -and @($all | Where-Object { "$($_['hash'])" -eq $hash }).Count) {
            Set-StoredItemValue $Root $id 'blindReviews' @($all | Where-Object { "$($_['hash'])" -ne $hash })
            Set-StoredItemValue $Root $id 'blindReview' $null
        }
        Write-Error "the blind review has no 'Open blockers: N' line, so it is not a review: run the blind review step again."
        exit 1
    }
    if ($count.problem) { [Console]::Error.WriteLine("the blind review $($count.problem). Have its reviewer correct the report, then record it again. Nothing was recorded."); exit 1 }
    # A report on an earlier commit is not this commit's review: recorded here, it would take its place.
    $of = [regex]::Match("$(Get-Content $review -TotalCount 1)", '(?i)^\s*#.*\bcommit\s+`?(?<c>[0-9a-f]{7,40})\b').Groups['c'].Value.ToLowerInvariant()
    if ($of -and -not $head.StartsWith($of) -and -not (Test-NoCodeChange $Root $of $head (Get-WorkflowConfig -Root $Root))) { [Console]::Error.WriteLine("the blind review is of $($of.Substring(0,7)), not the current commit $($head.Substring(0,7)): have its reviewer cover what changed since and name the commit, then record it. Nothing was recorded."); exit 1 }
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
    # One recorded before the checks above that cannot be counted is no review either, when it names no blocker: the
    # corrected report takes its place and its round. The old report stays in the store.
    if ($kept -and "$($kept['hash'])" -ne $hash) {
        $was = Get-KeptReport $kept; $old = if ($was) { Get-ReviewCount $was }
        if ($old -and $old.problem -and -not $old.blockers -and -not $old.marked.Count) { $all = @($all | Where-Object { -not ("$($_['hash'])" -eq "$($kept['hash'])" -and "$($_['head'])" -eq $head) }); $kept = $null }
    }
    if ($kept -and "$($kept['hash'])" -ne $hash) {
        $put = if (Restore-Review $kept -Force) { ' The recorded review is back in blind-review.md.' } else { '' }
        Write-Error "a blind review of $($head.Substring(0,7)) is already recorded, and there is one review per head commit: fix its blockers together in one commit, then review that commit.$put"; exit 1
    }
    if ($kept) { "blind review of $($head.Substring(0,7)) already recorded"; Exit-WithReview $round }
    $new = @{ hash = $hash; head = $head; round = $round; wp = $wp; at = (Get-Date).ToUniversalTime().ToString('o') }
    Get-KeptReport $new | Out-Null
    Set-StoredItemValue $Root $id 'blindReviews' @($all + $new)
    Set-StoredItemValue $Root $id 'blindReview' $new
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
