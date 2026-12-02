# Opens a PR naming the item and attaches the completion report. Idempotent. State is moved by the policy, not here.
# A parent's work package: -Wp <n> opens that WP's own PR from its own branch (topic/<id>-wp<n>-<short name>). The
# parent's spec lists the WP's items under "### WP<n>" (in its "Work packages" section) as #<issue> references; the PR
# names the parent and closes those items, never the parent itself.
param([int]$Wp)
$ErrorActionPreference = 'Stop'
$id = (Get-Content .specify/items/current.json -Raw | ConvertFrom-Json).number
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$title = (gh issue view $id --json title | ConvertFrom-Json).title
$topic = Get-TopicBranch '.' $id
if ($Wp) {
    $record = Get-Content (Get-ItemRecordPath '.' $id) -Raw -ErrorAction SilentlyContinue
    $section = [regex]::Match("$record" -replace "`r`n", "`n", "(?ms)^###\s*WP$Wp\b[^\n]*\n(.*?)(?=^#{2,3}\s|\z)")
    if (-not $section.Success) { Write-Error "#$id's spec has no '### WP$Wp' section listing its items."; exit 1 }
    $items = @([regex]::Matches($section.Groups[1].Value, '#(\d+)') | ForEach-Object { $_.Groups[1].Value } | Where-Object { $_ -ne "$id" } | Select-Object -Unique)
    if (-not $items) { Write-Error "WP$Wp in #$id's spec lists no items (#<issue>)."; exit 1 }
    $head = $topic -replace "^topic/$id-", "topic/$id-wp$Wp-"
    $title = "$($title): WP$Wp"
    $closes = @($items | ForEach-Object { "Closes #$_" })
    $body = "Part of #$id, WP$Wp.`n`n$($closes -join "`n")`n`n"
    $mustClose = $items
}
else {
    $head = $topic
    $body = "Closes #$id`n`n"
    $mustClose = @("$id")
}
if (Test-Path .specify/reviews/completion-report.md) { $body += Get-Content .specify/reviews/completion-report.md -Raw }
git push -u origin "HEAD:refs/heads/$head"
if ($LASTEXITCODE -ne 0) { Write-Error "could not push the branch to $head."; exit 1 }
# A pull request already open from the topic branch, or from this local branch (opened before the topic branch was used).
$existing = gh pr view $head --json number,body,isDraft 2>$null | ConvertFrom-Json
if (-not $existing -and -not $Wp) { $existing = gh pr view --json number,body,isDraft 2>$null | ConvertFrom-Json }
if (-not $existing) { gh pr create --draft --head $head --title $title --body $body; if ($LASTEXITCODE -ne 0) { exit 1 } }
else {
    $missing = @($mustClose | Where-Object { "$($existing.body)" -notmatch "(?i)\b(close[sd]?|fix(e[sd])?|resolve[sd]?)\s*:?\s+#$_\b" })
    if ($missing -and -not $Wp) { Write-Error "PR #$($existing.number) on this branch does not close #$id; it was left unchanged."; exit 1 }
    # A ready PR is made a draft before it changes; if that fails, it is left unchanged.
    if (-not $existing.isDraft) { gh pr ready $existing.number --undo | Out-Null; if ($LASTEXITCODE -ne 0) { Write-Error "PR #$($existing.number) could not be marked draft; it was left unchanged."; exit 1 } }
    gh pr edit $existing.number --body $body | Out-Null; if ($LASTEXITCODE -ne 0) { exit 1 }
}
# Opened as a draft; marked ready only once it is complete.
pwsh -NoProfile -File (Join-Path $PSScriptRoot 'pr-ready.ps1')
if ($LASTEXITCODE -ne 0) { Write-Error 'the PR stays a draft: it is not complete (see above).'; exit 1 }
exit 0
