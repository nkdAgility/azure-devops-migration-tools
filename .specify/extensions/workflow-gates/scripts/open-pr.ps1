# Opens a PR naming the item and attaches the completion report. Idempotent. State is moved by the policy, not here.
# A parent's work package: -Wp <n> opens that WP's own PR from its own branch (topic/<id>-wp<n>-<short name>). The
# parent's spec lists the WP's items under "### WP<n>" (in its "Work packages" section) as #<issue> references; the PR
# refers to the parent and those items. An item with no sub-issues has "### WP<n>" sections too: its PR refers to the item.
# The package being built is kept, so a later run without -Wp updates the same PR; the first run opens WP1.
param([int]$Wp)
$ErrorActionPreference = 'Stop'
# gh never asks: every value it needs is passed, and a missing one fails instead of waiting for an answer.
$env:GH_PROMPT_DISABLED = '1'
$id = (Get-Content .specify/items/current.json -Raw | ConvertFrom-Json).number
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$title = (gh issue view $id --json title | ConvertFrom-Json).title
$topic = Get-TopicBranch '.' $id
# Only a Bug is finished when its pull request merges. Any other item still has Validating and its Outcome Done ahead,
# so the PR refers to it without a closing keyword: GitHub must not close its issue at merge.
$cfg = Get-WorkflowConfig -Root '.'; $ad = Get-BoardAdapter $cfg '.'
# Never a closing keyword: the merge must not close the item; it closes when it reaches Closed (the operator, #133).
function Get-ItemLink($n) { "Refs #$n" }
$record = Get-Content (Get-ItemRecordPath '.' $id) -Raw -ErrorAction SilentlyContinue
$packages = Get-ItemPackages '.' $id
if (-not $Wp) { $Wp = Get-CurrentPackage '.' $id }
# The first section is opened by default only where the sections are the item's own, not a parent's lists of issues.
if (-not $Wp -and $packages.total -and "$record" -match '(?m)^###[ \t]+WP1\b[^\n]*\n(?<b>[\s\S]*?)(?=^#{2,3}\s|\z)' -and $Matches['b'] -notmatch '#\d+') { $Wp = 1 }
if ($Wp) {
    $section = [regex]::Match(("$record" -replace "`r`n", "`n"), "(?ms)^###\s*WP$Wp\b[^\n]*\n(.*?)(?=^#{2,3}\s|\z)")
    # Without the record (removed before ready), the packages counted from it earlier still say which there are.
    if (-not $section.Success -and ("$record" -or $Wp -gt $packages.total)) { Write-Error "#$id's spec has no '### WP$Wp' section."; exit 1 }
    $items = @([regex]::Matches($section.Groups[1].Value, '#(\d+)') | ForEach-Object { $_.Groups[1].Value } | Where-Object { $_ -ne "$id" } | Select-Object -Unique)
    $isParent = Test-IsParent (& $ad.GetItem $id)
    if (-not $items -and $isParent) { Write-Error "WP$Wp in #$id's spec lists no items (#<issue>)."; exit 1 }
    if (-not $isParent) { $items = @() }
    Set-StoredItemValue '.' $id 'workPackage' @{ current = $Wp; total = [Math]::Max($Wp, [int]$packages.total) }
    $head = Get-TopicBranch '.' $id
    $title = "$($title): WP$Wp"
    $closes = @(@($id) + $items | ForEach-Object { Get-ItemLink $_ })
    $body = "Part of #$id, WP$Wp.`n`n$($closes -join "`n")`n`n"
    $mustClose = $items
}
else {
    $head = $topic
    $body = "$(Get-ItemLink $id)`n`n"
    $mustClose = @("$id")
}
if (Test-Path .specify/reviews/completion-report.md) { $body += Get-Content .specify/reviews/completion-report.md -Raw }
# One item, one pull request: an open one for the item on another branch (one opened by hand on a branch a brief
# named, say) stops this one before anything is pushed. A work package's own PR is the item's, not another.
"open-pr: checking #$id has no open pull request on another branch"
$pulls = gh api -X GET 'repos/{owner}/{repo}/pulls' -f state=open -f per_page=100 2>$null | ConvertFrom-Json
if ($LASTEXITCODE -ne 0) { Write-Error "could not list the open pull requests to check #$id has no other."; exit 1 }
# A PR from this local branch (opened before the topic branch was used) is this one, and is updated below.
$local = git symbolic-ref --short -q HEAD 2>$null
$other = @(Get-OtherItemPrs @($pulls) $id $head | Where-Object { $Wp -or "$($_.head.ref)" -ne "$local" })
if ($other) { Write-Error "#$id already has an open pull request on another branch: $(($other | ForEach-Object { "#$($_.number) ($($_.head.ref))" }) -join ', '). One item has one PR: close it, or work on its branch."; exit 1 }
# Nothing more is pushed to an open pull request until the app says Auto-fix is on for it.
$mine = @($pulls | Where-Object { $_ -and "$($_.head.ref)" -eq $head }) | Select-Object -First 1
if ($mine) {
    $afRepo = "$(gh repo view --json nameWithOwner --jq .nameWithOwner 2>$null)".Trim()
    if ((Test-AutoFixOn '.' $afRepo ([int]$mine.number)) -eq $false) { Write-Error "Turn Auto-fix on for this pull request first. If the app refuses, tell your manager. Nothing was pushed."; exit 1 }
}
# Work committed on the local main and not on GitHub is another chat's: it never travels in an item's pull request.
$notMine = @(git rev-list --no-merges origin/main..HEAD 2>$null)
if ($notMine.Count -and (git rev-parse -q --verify refs/heads/main 2>$null)) {
    $onMain = @(git rev-list --no-merges origin/main..refs/heads/main 2>$null)
    $notMine = @($notMine | Where-Object { $_ -in $onMain })
    if ($notMine.Count) { Write-Error "nothing was pushed: this branch carries $($notMine.Count) commit(s) from the local main that are not on GitHub: $((@($notMine | Select-Object -First 5) | ForEach-Object { git log -1 --format='%h %s' $_ }) -join '; '). Merge only origin/main into your branch; approved docs go up in their own pull request (docs-pr.ps1)."; exit 1 }
}
$theirs = @(Get-OtherItemCommits '.' $id @('origin/main..HEAD') $ad)
if ($theirs.Count) { Write-Error "nothing was pushed: this branch carries another item's unmerged work: $(@($theirs | Select-Object -First 5) -join '; '). Each item is separate: take it out first."; exit 1 }
# Only the designer and the architect change docs, and theirs reach main in their own pull request.
$dcfg = if (Test-Path .specify/memory/workflow.json) { Get-Content .specify/memory/workflow.json -Raw | ConvertFrom-Json -AsHashtable } else { $null }
$docsBy = if ($dcfg) { @(Get-BranchDocs '.' $dcfg) } else { @() }
if ($docsBy.Count) { Write-Error "The branch changes docs, which only the designer and the architect change: $($docsBy -join ', '). Put them back as they are on origin/main, and send the architect (or, for the design folder, the designer) a request. Nothing was pushed."; exit 1 }
# Each step says what it is doing, so a slow step is never mistaken for a hang.
"open-pr: pushing to $head"
git push -u origin "HEAD:refs/heads/$head"
if ($LASTEXITCODE -ne 0) { Write-Error "could not push the branch to $head."; exit 1 }
# A pull request already open from the topic branch, or from this local branch (opened before the topic branch was used).
# Only an open one: a merged or closed PR on the same branch is finished, and a follow-up opens a new one (#294).
$existing = @(gh pr list --head $head --state open --json number,body,isDraft 2>$null | ConvertFrom-Json) | Select-Object -First 1
if (-not $existing -and -not $Wp) { $existing = @(gh pr view --json number,body,isDraft,state 2>$null | ConvertFrom-Json | Where-Object { $_.state -eq 'OPEN' }) | Select-Object -First 1 }
if (-not $existing) { "open-pr: creating the draft PR"; $base = (gh repo view --json defaultBranchRef --jq .defaultBranchRef.name); gh pr create --draft --base $base --head $head --title $title --body $body; if ($LASTEXITCODE -ne 0) { exit 1 } }
else {
    $missing = @($mustClose | Where-Object { "$($existing.body)" -notmatch "(?i)\b(close[sd]?|fix(e[sd])?|resolve[sd]?|refs?)\s*:?\s+#$_\b" })
    if ($missing -and -not $Wp) { Write-Error "PR #$($existing.number) on this branch does not refer to #$id; it was left unchanged."; exit 1 }
    # A ready PR is made a draft before it changes; if that fails, it is left unchanged.
    if (-not $existing.isDraft) { gh pr ready $existing.number --undo | Out-Null; if ($LASTEXITCODE -ne 0) { Write-Error "PR #$($existing.number) could not be marked draft; it was left unchanged."; exit 1 } }
    "open-pr: updating PR #$($existing.number)"
    gh pr edit $existing.number --body $body | Out-Null; if ($LASTEXITCODE -ne 0) { exit 1 }
}
# Always left a draft: it is marked ready only through pr-ready.ps1, once the policies for In review pass (real-system
# checks included). The draft is opened at the first push, so the work is visible from the start.
"open-pr: PR $(gh pr view $head --json url --jq .url 2>$null) (draft)"
# The local branch (agent/...) is not the PR's head (topic/...): a plain git push would make a stray branch of the local
# name (#278). Later commits reach the PR by running this script again, which pushes HEAD to the topic branch.
if ("$local" -and "$local" -ne $head) { "open-pr: this branch ($local) is not the PR head ($head); push later commits by running open-pr.ps1 again, never git push." }
exit 0
