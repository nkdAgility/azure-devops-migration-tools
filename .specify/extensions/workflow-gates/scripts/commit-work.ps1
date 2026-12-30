# Commits the run's work on the item, so the reviews (which read git diff main...HEAD) and the pull request see it.
# Everything changed is committed except the workflow's own local files: .specify/ (run state, reviews, the bug
# workspace) and, where the item's documents are kept as issue artifacts, the item's folder. Nothing to commit passes.
#   pwsh .specify/extensions/workflow-gates/scripts/commit-work.ps1 -Id <issue> -What "<what this commit holds>"
param([Parameter(Mandatory)]$Id, [string]$What = 'the fix')
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$Id = "$Id".TrimStart('#')
$skip = @('.specify/')
if ((Get-ItemDocsMode '.') -eq 'artifacts') { $skip += 'specs/' }
# Untracked Spec Kit skill folders (.agents/skills/speckit-*) are written by Spec Kit and the nkda-speckit sync, never
# by a worker: they are never part of an item's commit (GameKnights #56, ADMT WKR-3505).
$untracked = @(git ls-files --others --exclude-standard | Where-Object { $_ -notmatch '^\.agents/skills/speckit-' })
$paths = @(@(git diff --name-only HEAD) + $untracked | Where-Object { $p = $_; $_ -and -not ($skip | Where-Object { $p.StartsWith($_) }) } | Sort-Object -Unique)
if (-not $paths.Count) { "#${Id}: nothing to commit"; exit 0 }
$dcfg = if (Test-Path .specify/memory/workflow.json) { Get-Content .specify/memory/workflow.json -Raw | ConvertFrom-Json -AsHashtable } else { $null }
$docsBy = @($paths | Where-Object { Get-DocOwner $_ $dcfg })
if ($docsBy.Count) { Write-Error "Only the designer and the architect change docs, so nothing was committed: $($docsBy -join ', '). Put them back as they are, and send the architect (or, for the design folder, the designer) a request."; exit 1 }
git add -A -- @paths
if ($LASTEXITCODE -ne 0) { Write-Error "git add failed; nothing was committed."; exit 1 }
$title = try { (gh issue view $Id --json title | ConvertFrom-Json).title } catch { "item $Id" }
git commit -q -m "fix: $title ($What)" -m "Refs #$Id"
if ($LASTEXITCODE -ne 0) { Write-Error "git commit failed (a hook may have refused it); the work is staged, not committed."; exit 1 }
"#${Id}: committed $($paths.Count) file(s): $What"
exit 0
