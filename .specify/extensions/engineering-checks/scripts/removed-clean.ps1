# The simple workflow's policy for removing an item already in progress: nothing is left of it on a branch
# (topic/<id>-*), a pull request or a worktree. Lists what is left; exits 1 if anything is.
param([Parameter(Mandatory)]$Id, [string]$Root = '.')
$ErrorActionPreference = 'Stop'
$Id = "$Id".TrimStart('#')
$left = @()
$left += @(git -C $Root ls-remote --heads origin "refs/heads/topic/$Id-*" "refs/heads/topic/$Id" 2>$null | ForEach-Object { "branch $(($_ -split '\s+')[1])" })
$left += @(git -C $Root branch --list "topic/$Id-*" "topic/$Id" 2>$null | ForEach-Object { "local branch $($_.Trim(' *+'))" })
$left += @(git -C $Root worktree list --porcelain 2>$null | Where-Object { $_ -match "^branch refs/heads/topic/$Id(-|$)" } | ForEach-Object { "worktree on $($_ -replace '^branch refs/heads/', '')" })
Push-Location $Root
try { $prs = gh pr list --state open --json number,headRefName 2>$null; if ($LASTEXITCODE -eq 0 -and $prs) { $left += @("$prs" | ConvertFrom-Json | Where-Object { "$($_.headRefName)" -match "^topic/$Id(-|$)" } | ForEach-Object { "pull request #$($_.number)" }) } } catch { } finally { Pop-Location }
if ($left.Count) { "left for #${Id}:"; $left | ForEach-Object { "  - $_" }; exit 1 }
"nothing is left for #$Id"
exit 0
