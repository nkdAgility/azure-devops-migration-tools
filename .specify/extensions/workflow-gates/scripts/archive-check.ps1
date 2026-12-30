# The only way a worker's session may be archived: checks, from git and GitHub, that its item holds nothing outstanding,
# and only then lets the archive through. The guard refuses every archive of a session this has not cleared in the last
# 15 minutes. Never offer, propose or perform an archive without it (the operator, 2026-12-07, nkda-speckit #178).
#   pwsh .specify/extensions/workflow-gates/scripts/archive-check.ps1 -Id <item> -Session <local_... session id>
# It clears the archive when the item is finished (Closed or Removed) or handed back (in the entry state with no worker),
# and no branch, pull request or worktree holds work not on main. Otherwise it says what is outstanding.
param([Parameter(Mandatory)][int]$Id, [Parameter(Mandatory)][string]$Session, [string]$Root = '.')
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
if ($Session -notmatch '^[\w-]+$') { "refused: '$Session' is not a session id"; exit 1 }
$cfg = Get-WorkflowConfig -Root $Root
$item = & (Get-BoardAdapter $cfg $Root).GetItem $Id
if (-not $item) { "refused: #$Id is not an item on the board"; exit 1 }
$full = (Resolve-Path $Root).Path
$wkr = & (Get-Module Workflow) { param($r, $i) $script:StoreRoot = $r; Get-StoredWkr $i } $full $Id
$wt = & (Get-Module Workflow) { param($r, $i) $script:StoreRoot = $r; Get-StoredWorktree $i } $full $Id
$handedBack = $item.state -eq (Get-EntryState $cfg) -and -not $wkr
if (-not (Test-IsFinished $cfg $item.state) -and -not $handedBack) { "refused: #$Id is in $($item.state); it is not finished or handed back, so its session is not archived and is not offered for archive"; exit 1 }
$out = @(Get-ItemOutstandingWork -Root $Root -Id $Id -Worktree $wt -Finished:(Test-IsFinished $cfg $item.state))
if ($out.Count) { "refused: #$Id still holds work that is not on main, so its session is not archived and is not offered for archive:"; $out | ForEach-Object { "  - $_" }; exit 1 }
$common = git -C $Root rev-parse --git-common-dir 2>$null
$main = if ($LASTEXITCODE -eq 0 -and $common) { Split-Path ([IO.Path]::GetFullPath($(if ([IO.Path]::IsPathRooted($common)) { $common } else { Join-Path $full $common }))) -Parent } else { $full }
$dir = Join-Path $main '.specify/manager/archive-ok'; New-ManagerDir (Join-Path $main '.specify/manager'); New-Item -ItemType Directory -Force $dir | Out-Null
@{ item = $Id; state = $item.state; at = (Get-Date).ToUniversalTime().ToString('o') } | ConvertTo-Json -Compress | Set-Content (Join-Path $dir "$Session.json") -Encoding utf8
"cleared: #$Id is $($item.state) and nothing is outstanding; session $Session may be archived in the next 15 minutes"
exit 0
