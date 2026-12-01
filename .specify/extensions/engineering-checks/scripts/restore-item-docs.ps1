# Brings back the current item's local working copy from its issue, in "artifacts" mode: a new worktree has none,
# since the item's folder is never in git, and without it the guard cannot check the item's scope. A local file that
# differs from its artifact is kept, never overwritten. With "files" it does nothing.
#   pwsh .specify/extensions/engineering-checks/scripts/restore-item-docs.ps1 [-Id <issue>]
param($Id)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
if ((Get-ItemDocsMode '.') -ne 'artifacts') { "restore-item-docs: itemDocs is 'files'; nothing to restore."; exit 0 }
# The item: -Id, else the current item, else the worker's branch (topic/<id>-<name>).
if (-not $Id -and (Test-Path .specify/items/current.json)) { $Id = (Get-Content .specify/items/current.json -Raw | ConvertFrom-Json).number }
if (-not $Id) { $b = git rev-parse --abbrev-ref HEAD 2>$null; if ("$b" -match '^topic/(\d+)-') { $Id = $Matches[1] } }
if (-not $Id) { Write-Error 'restore-item-docs: no item: pass -Id <issue>.'; exit 1 }
$r = @((Get-ItemDocsRepoArgs '.'))
$all = gh issue view $Id @r --json title 2>&1
if ($LASTEXITCODE -ne 0) { Write-Error "restore-item-docs: could not read #${Id}: $all"; exit 1 }
$title = ((($all | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] }) -join "`n") | ConvertFrom-Json).title
$res = Restore-ItemDocs '.' $Id $title
if ($res.kept.Count) { "restore-item-docs: kept the local copy of $($res.kept -join ', '): it differs from #$Id's artifact. Publish it (publish-item-docs.ps1) or remove it, then run this again." }
if ($res.restored.Count) { "restore-item-docs: restored from #${Id}: $($res.restored -join ', ')" }
elseif (-not $res.kept.Count) { "restore-item-docs: the local copy already matches #$Id's artifacts (or it has none yet)." }
exit 0
