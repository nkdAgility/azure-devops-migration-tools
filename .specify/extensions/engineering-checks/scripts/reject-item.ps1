# An item the operator rejects from the parent leaves it: it is removed as a sub-issue of the worker's parent and becomes an
# item of its own, specified on its own. Its state is not changed. Drop it from its WP in the parent's spec, and tell
# the manager.
#   pwsh .specify/extensions/engineering-checks/scripts/reject-item.ps1 -Id <item>
param([Parameter(Mandatory)][int]$Id)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$parent = (Get-Content .specify/items/current.json -Raw | ConvertFrom-Json).number
$cfg = Get-WorkflowConfig -Root '.'
$item = & (Get-BoardAdapter $cfg '.').GetItem $Id
if (-not ($item -is [System.Collections.IDictionary] -and $item.Contains('parent') -and "$($item['parent'])" -eq "$parent")) { Write-Error "#$Id is not a sub-issue of your parent #$parent; nothing was changed."; exit 1 }
$repo = $cfg.board.repo
$dbId = gh api "repos/$repo/issues/$Id" --jq '.id'
if ($LASTEXITCODE -ne 0 -or -not $dbId) { Write-Error "#$Id could not be read."; exit 1 }
gh api -X DELETE "repos/$repo/issues/$parent/sub_issue" -F sub_issue_id=$dbId | Out-Null
if ($LASTEXITCODE -ne 0) { Write-Error "#$Id could not be removed from #$parent."; exit 1 }
"#$Id is no longer an item of #$parent; drop it from its WP in the spec and tell your manager"
exit 0
