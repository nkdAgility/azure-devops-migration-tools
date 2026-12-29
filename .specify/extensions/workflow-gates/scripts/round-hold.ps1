# Whether a new round of the architecture check may start on a work item (arch_gate.py asks): exit 1 and why when the blind
# review has not reported on the last round yet.
#   round-hold.ps1 -Id <n> -Root <the item's worktree>
param([Parameter(Mandatory)][string]$Id, [string]$Root = '.')
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$head = "$(git -C $Root rev-parse HEAD)".Trim()
$wf = Join-Path $Root '.specify/memory/workflow.json'
$cfg = if (Test-Path $wf) { Get-Content $wf -Raw | ConvertFrom-Json -AsHashtable } else { @{} }
if ($why = Get-RoundHold $Root $Id $head 'arch' $cfg) { $why; exit 1 }
exit 0
