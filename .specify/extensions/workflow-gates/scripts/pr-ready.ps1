# The only way a pull request is marked ready (the guard refuses `gh pr ready` everywhere else).
# It checks, in this order, and marks the PR ready only if all pass:
#   1. the working tree is clean (nothing uncommitted or untracked);
#   2. the branch has a remote branch and matches it (nothing unpushed, nothing to pull);
#   3. the shared copies under .specify/extensions/ match their source (nkda-speckit's extensions/);
#   4. the item meets the policy for In review (the build and tests included); for a parent, each of its items the
#      pull request names ('Refs #n') is in In review or past it;
#   5. the PR's required CI checks have passed. The end-to-end scenarios run in the merge queue, on the combined result.
# The source is NKDA_SPECKIT_SOURCE, or `sharedSource` in .specify/memory/workflow.json, relative to the
# repo's main checkout. In the source repo itself there are no copies to compare.
[CmdletBinding()]  # an unknown parameter is an error, never ignored
param([int]$Number)
$ErrorActionPreference = 'Stop'
$fail = [Collections.Generic.List[string]]::new()

$dirty = @(git status --porcelain -uall)
if ($LASTEXITCODE -ne 0) { Write-Error 'git status failed; the working tree is not known.'; exit 1 }
# The item's own local working copies are never committed, so they are not uncommitted work: the run state under
# .specify/items/ and Spec Kit's run state, and, where the item's documents are kept as issue artifacts, the item's folder. Only untracked
# files there are left out; a tracked change in them still counts.
# Spec Kit's own run state (.specify/workflows/runs/) is local too: a run paused at a gate is kept, never committed.
# So are the files step-setup.ps1 writes before a step (.specify/step-setup.json, .specify/step-baseline.json).
# So are the review files (.specify/reviews/), which the checks below require, and the bug workspace (.specify/bugs/,
# bug-workspace.ps1): neither ever reaches main. Untracked Spec Kit skill folders (.<agent>/skills/speckit-*), which
# Spec Kit writes during a run, are skipped as commit-work.ps1 skips them.
$local = @('.specify/items/', '.specify/workflows/runs/', '.specify/reviews/', '.specify/bugs/', '.specify/step-setup.json', '.specify/step-baseline.json')
try {
    Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
    if ((Get-ItemDocsMode '.') -eq 'artifacts' -and (Test-Path .specify/items/current.json)) {
        $cid = (Get-Content .specify/items/current.json -Raw | ConvertFrom-Json).number
        $folder = Get-ItemFolder '.' $cid
        if ($folder) { $local += ([IO.Path]::GetRelativePath((Get-Location).Path, (Resolve-Path $folder).Path).Replace('\', '/').TrimEnd('/') + '/') }
    }
} catch { }
# In "artifacts" mode no item folder is ever committed (a tracked one fails below), so every untracked specs/<n>-<name>/
# is a working copy: a worker on a parent holds its children's folders too, not only the one current.json names.
$artifacts = try { (Get-ItemDocsMode '.') -eq 'artifacts' } catch { $false }
$dirty = @($dirty | Where-Object { $p = $_.Substring(3).Trim('"'); -not ($_.StartsWith('?? ') -and (($local | Where-Object { $p.StartsWith($_) }) -or ($artifacts -and $p -match '^specs/\d+-[^/]+/') -or $p -match '^\.[^/]+/skills/speckit-')) })
if ($dirty) { $fail.Add("the working tree has uncommitted changes: $(($dirty | ForEach-Object { $_.Substring(3) }) -join ', ')") }

git fetch -q 2>$null
if ($LASTEXITCODE -ne 0) { Write-Error 'git fetch failed: the remote branch cannot be checked, so the PR is not marked ready.'; exit 1 }
# This checkout's pull request: the one open from the item's topic branch (topic/<item folder>, as open-pr.ps1 pushes
# it), else the one for the branch's upstream. Its head branch is what the checkout must match, whatever the upstream says.
$pr = $null
if (Test-Path .specify/items/current.json) {
    Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
    $cid = (Get-Content .specify/items/current.json -Raw | ConvertFrom-Json).number
    $topic = Get-TopicBranch '.' $cid
    $pr = gh pr view $topic --json number,headRefName,body 2>$null | ConvertFrom-Json
}
if (-not $pr) { $pr = gh pr view --json number,headRefName,body 2>$null | ConvertFrom-Json }
# Auto-fix is on for every open pull request; the app's own answer in this checkout's chats says so.
if ($pr) {
    $afRepo = "$(gh repo view --json nameWithOwner --jq .nameWithOwner 2>$null)".Trim()
    if ((Test-AutoFixOn '.' $afRepo ([int]$pr.number)) -eq $false) { $fail.Add("Turn Auto-fix on for this pull request first. If the app refuses, tell your manager.") }
}
# The pull request names its item, so the board links them: a hand-edited description that lost the line is not ready.
if ($pr -and $cid -and "$($pr.body)" -notmatch "(?i)\brefs?\s+#$cid\b") { $fail.Add("PR #$($pr.number) does not name its item #$cid in its description as 'Refs #$cid': put the line back") }
# A closing keyword would close the item at merge, before it reaches Closed (the operator, #133).
if ($pr -and $cid -and "$($pr.body)" -match "(?i)\b(close[sd]?|fix(e[sd])?|resolve[sd]?)\s*:?\s+#$cid\b") { $fail.Add("PR #$($pr.number) closes #$cid on merge ('$($Matches[0])'): use 'Refs #$cid'; the item closes when it reaches Closed") }
$up = if ($pr) { "origin/$($pr.headRefName)" } else { git rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>$null }
$remote = if ($up) { git rev-parse --verify -q "$up" 2>$null } else { $null }
if (-not $remote) { $fail.Add("the branch has no remote branch$(if ($up) { " ($up)" }): push it first") }
else {
    $head = git rev-parse HEAD
    if ($head -ne $remote) {
        $ahead = git rev-list --count "$up..HEAD"; $behind = git rev-list --count "HEAD..$up"
        $fail.Add("the branch does not match $up ($ahead unpushed, $behind not pulled)")
    }
}

$isSource = Test-Path 'extensions/workflow-gates/extension.yml'
if (-not $isSource) {
    $src = $env:NKDA_SPECKIT_SOURCE
    if (-not $src -and (Test-Path .specify/memory/workflow.json)) {
        $c = Get-Content .specify/memory/workflow.json -Raw | ConvertFrom-Json
        if ($c.PSObject.Properties['sharedSource'] -and $c.sharedSource) {
            $main = Split-Path (Resolve-Path (git rev-parse --git-common-dir)).Path -Parent
            $src = if ([IO.Path]::IsPathRooted($c.sharedSource)) { $c.sharedSource } else { Join-Path $main $c.sharedSource }
        }
    }
    if (-not $src -or -not (Test-Path (Join-Path $src 'extensions'))) { $fail.Add('the shared copies cannot be checked: set NKDA_SPECKIT_SOURCE or sharedSource in .specify/memory/workflow.json') }
    else {
        Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
        # Checked against the nkda-speckit commit the repo last synced (sharedCommit), not the live checkout, so work
        # in progress in nkda-speckit never blocks an item. With no sharedCommit, the live checkout is used.
        $sc = ''
        if (Test-Path .specify/memory/workflow.json) { $wc = Get-Content .specify/memory/workflow.json -Raw | ConvertFrom-Json; if ($wc.PSObject.Properties['sharedCommit']) { $sc = "$($wc.sharedCommit)" } }
        try { foreach ($d in (Get-SharedDriftAt $src (Get-Location).Path $sc)) { $fail.Add("shared file differs from its source$(if ($sc) { " at $($sc.Substring(0, 7))" }): $d (tell the nkda-speckit session; only it syncs)") } }
        catch { $fail.Add("the shared copies cannot be checked: $($_.Exception.Message)") }
    }
}

# Specs are not kept (the operator): once the item is built, the item's folder, specs/<issue>-<name>/, is
# reconciled into the docs and deleted in this pull request, before it is marked ready.
if (Test-Path .specify/items/current.json) {
    $curId = (Get-Content .specify/items/current.json -Raw | ConvertFrom-Json).number
    Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
    if ((Get-ItemDocsMode '.') -eq 'artifacts') {
        # The item's documents are artifacts on its issue: the folder is a local copy that is never in git, and the
        # issue must hold every file of it as it is now.
        $tracked = @(git ls-files -- "specs/$curId-*" 2>$null)
        if ($tracked) { $fail.Add("the item's folder is tracked on this branch ($($tracked -join ', ')); in this repo it is kept as artifacts on #$curId. Remove it from git (git rm --cached) in this pull request") }
        try { Publish-ItemDocs '.' $curId | Out-Null; $drift = @(Get-ItemDocsDrift '.' $curId); if ($drift) { $fail.Add("#$curId's artifacts do not match the working copy: $($drift -join ', ')") } }
        catch { $fail.Add("#$curId's artifacts could not be checked: $_") }
    } else {
        $left = Get-ChildItem specs -Directory -Filter "$curId-*" -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($left) { $fail.Add("specs/$($left.Name)/ is still here: reconcile what was decided and built into the docs, then delete the folder in this pull request") }
    }
}
# No temporary Spec Kit or workflow file reaches main: a bug or idea assessment, a review file, or an older item record.
$temp = @(git ls-files -- .specify/bugs .specify/assessments .specify/reviews .specify/wkr 2>$null)
if ($temp) { $fail.Add("temporary workflow files are tracked on this branch: $($temp -join ', '). Fold what matters into the item's record or the docs, then remove them (git rm) in this pull request") }

# The blind review has run with no open blockers (or the item is in escrow), and the completion report is written, before the PR is ready (#160).
if ((Test-Path .specify/items/current.json) -and -not $isSource) {
    $br = '.specify/reviews/blind-review.md'
    if (-not (Test-Path $br)) { $fail.Add("the blind review has not run ($br is missing)") }
    else {
        # Get-ReviewProblem is the one reader of the counts: the review's Read: section may come before or after them.
        if ($why = Get-ReviewProblem $br '.' $curId) { $fail.Add($why) }
    }
    if (-not (Test-Path .specify/reviews/completion-report.md)) { $fail.Add('the completion report has not been written (.specify/reviews/completion-report.md is missing)') }
    elseif ($why = Get-LeftoversProblem '.specify/reviews/completion-report.md' $br '.' $curId) { $fail.Add($why) }
    # Escrow never passes a home path (it names a person) that this change adds.
    if (Get-ItemEscrow '.' $curId) {
        $added = @(git diff --name-only --diff-filter=ACMR 'origin/main...HEAD' 2>$null | ForEach-Object {
            $p = $_; $tmp = [IO.Path]::GetTempFileName()
            [IO.File]::WriteAllLines($tmp, [string[]]@(git diff -U0 'origin/main...HEAD' -- $p | Where-Object { $_ -match '^\+(?!\+\+)' } | ForEach-Object { $_.Substring(1) }))
            @{ rel = $p; path = $tmp }
        })
        $personal = @(Get-PersonalDataProblems '.' $added | Where-Object { $_ -match 'home path' } | ForEach-Object { $_ -replace ' line \d+', '' } | Select-Object -Unique)
        $added | ForEach-Object { Remove-Item $_.path -ErrorAction SilentlyContinue }
        if ($personal.Count) { $fail.Add("the change adds personal data: $($personal -join '; ')") }
    }
}

# Only the designer and the architect change docs, and theirs reach main in their own pull request.
$dcfg = if (Test-Path .specify/memory/workflow.json) { Get-Content .specify/memory/workflow.json -Raw | ConvertFrom-Json -AsHashtable } else { $null }
if ($dcfg) { Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force; $docsBy = @(Get-BranchDocs '.' $dcfg)
    if ($docsBy.Count) { $fail.Add("the branch changes docs, which only the designer and the architect change: $($docsBy -join ', '). Put them back as they are on origin/main, and send the architect (or, for the design folder, the designer) a request") } }
# Nothing merges until the operator has approved the small changes made to the spec while building, whatever the item's state.
if (-not $fail.Count -and (Test-Path .specify/items/current.json)) {
    Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
    # A parent's are approved once, after its last package.
    $sid = Get-CurrentItemId '.'; $batch = try { Test-InBatch (Get-BoardAdapter (Get-WorkflowConfig -Root '.') '.') $sid } catch { $false }
    if (-not $batch -and ($why = Get-SmallSpecChangeProblem '.' $sid)) { $fail.Add($why) }
}

# Ready means the item is in In review, or its move there passes.
if (-not $fail.Count -and (Test-Path .specify/items/current.json) -and -not (Test-Path 'extensions/workflow-gates/extension.yml')) {
    $rid = (Get-Content .specify/items/current.json -Raw | ConvertFrom-Json).number
    # An item in In review has met that gate. One past it (Validating, Delivering) met it for an earlier pull request, so
    # this one is checked against the same policy as if the item were still being built. So is a work package built in In review.
    # A parent never enters In review: its work package is checked by its items.
    $past = $false; $byItems = $false; $later = $null
    try {
        $rcfg = Get-WorkflowConfig -Root '.'; $rad = Get-BoardAdapter $rcfg '.'; $ritem = & $rad.GetItem "$rid"
        $byItems = Test-ReadyByItems $rcfg $ritem
        if (-not $byItems) { $past = Test-InReviewOrPast $rcfg $ritem }
        if ($past -and ("$($ritem.state)" -ne 'In review' -or (Test-LaterPackage '.' $rid))) {
            $as = @{}; foreach ($k in $ritem.Keys) { $as[$k] = $ritem[$k] }; $as.state = Get-BuildState $rcfg
            $later = Test-Move -Config $rcfg -Item $as -To 'In review' -Adapter $rad -Root '.' -Reason 'pr-ready check'
        }
    } catch { if ($past) { $later = @{ failures = @("could not be checked: $_"); skipped = @() } } }
    if ($byItems) {
        try { foreach ($p in @(Get-ParentPackageProblems $rcfg $rad $ritem "$($pr.body)")) { $fail.Add($p) } }
        catch { $fail.Add("#$rid's items could not be checked: $_") }
    }
    elseif ($later) { $lw = @(@($later.failures) + @($later.skipped) | Where-Object { $_ }); if ($lw.Count) { $fail.Add("#$rid is in $($ritem.state), and this pull request does not meet the policies for In review: $($lw -join '; ')") } }
    elseif (-not $past) { $chk = pwsh -NoProfile -File (Join-Path $PSScriptRoot 'move-state.ps1') -Id $rid -To 'In review' -Reason 'pr-ready check' -WhatIf -RunScripts
    if ($LASTEXITCODE -ne 0) { $fail.Add("#$rid does not meet the policies for In review yet: $(($chk | Select-Object -Skip 1) -join ' ')") } }
}
if (-not $fail.Count -and $pr) {
    # At least one end-to-end scenario relevant to the change must have run on the PR's head commit, through the
    # repo's harness (its e2eProof command, recorded by record-proof.ps1); CI does not run them (#266).
    try {
        Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
        $pj = if (Test-Path .specify/memory/workflow.json) { Get-Content .specify/memory/workflow.json -Raw | ConvertFrom-Json } else { $null }
        $pcfg = @{ e2eProof = $(if ($pj -and $pj.PSObject.Properties['e2eProof']) { "$($pj.e2eProof)" } else { '' }) }
        $head = "$(gh pr view $pr.number --json headRefOid --jq .headRefOid 2>$null)".Trim()
        $pid0 = if (Test-Path .specify/items/current.json) { (Get-Content .specify/items/current.json -Raw | ConvertFrom-Json).number } else { $null }
        if ($pcfg.e2eProof) {
            if (-not $head -or -not $pid0) { $fail.Add('the pull request head or the item could not be read, so its end-to-end proof cannot be checked') }
            elseif ($why = Get-E2EProofProblem $pcfg $pid0 $head) { $fail.Add($why) }
        }
    } catch { $fail.Add("the end-to-end proof could not be checked: $_") }
}
if (-not $fail.Count -and $pr) {
    # The PR's own CI must have passed (failing or still running both stop it).
    $ci = gh pr checks $pr.number --required 2>&1
    if ($LASTEXITCODE -ne 0) { $fail.Add("the pull request's required CI checks have not passed: $(($ci | Select-Object -First 5) -join '; ')") }
}

if ($fail.Count) { $fail | ForEach-Object { Write-Error "not ready: $_" -ErrorAction Continue }; exit 1 }
# Only this branch's own PR is marked ready: the checks above were run on this branch.
$mine = $pr
if (-not $mine) { Write-Error 'this branch has no open pull request.'; exit 1 }
if ($Number -and $Number -ne $mine.number) { Write-Error "PR #$Number is not this branch's pull request (#$($mine.number)); only the branch that passed the checks can be marked ready."; exit 1 }
gh pr ready $mine.number
if ($LASTEXITCODE -ne 0) { exit 1 }
# The leftovers are kept for the operator's answer: the reviews folder does not outlive the worktree.
if ($curId) { $lo = Get-Leftovers '.specify/reviews/completion-report.md'; if ($null -ne $lo) { Set-StoredLeftovers '.' $curId $lo } }
# The guard's cached answer for this branch said draft: it is ready now, so the guard reads it again.
$gd = git rev-parse --absolute-git-dir 2>$null; if ($gd) { Remove-Item (Join-Path $gd 'nkda-guard-pr.json') -ErrorAction SilentlyContinue }
exit 0
