# Commits the run's work on the item, so the reviews (which read git diff main...HEAD) and the pull request see it.
# Everything changed is committed except the workflow's own local files: .specify/ (run state, reviews, the bug
# workspace) and, where the item's documents are kept as issue artifacts, the item's folder. Nothing to commit passes.
#   pwsh .specify/extensions/engineering-checks/scripts/commit-work.ps1 -Id <issue> -What "<what this commit holds>"
param([Parameter(Mandatory)]$Id, [string]$What = 'the fix')
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$Id = "$Id".TrimStart('#')
$skip = @('.specify/')
if ((Get-ItemDocsMode '.') -eq 'artifacts') { $skip += 'specs/' }
$paths = @(@(git diff --name-only HEAD) + @(git ls-files --others --exclude-standard) | Where-Object { $p = $_; $_ -and -not ($skip | Where-Object { $p.StartsWith($_) }) } | Sort-Object -Unique)
if (-not $paths.Count) { "#${Id}: nothing to commit"; exit 0 }
git add -A -- @paths
if ($LASTEXITCODE -ne 0) { Write-Error "git add failed; nothing was committed."; exit 1 }
$title = try { (gh issue view $Id --json title | ConvertFrom-Json).title } catch { "item $Id" }
git commit -q -m "fix: $title ($What)" -m "Refs #$Id"
if ($LASTEXITCODE -ne 0) { Write-Error "git commit failed (a hook may have refused it); the work is staged, not committed."; exit 1 }
"#${Id}: committed $($paths.Count) file(s): $What"
exit 0
