# A WKR's watch on its item. Run it on a timer (or when woken). It records answers to open questions,
# sets or clears 'blocked', and prints what changed as JSON so the WKR can act on it.
# Usage: watch.ps1 -Id 123 [-Root .] [-Once]
# Each run is one look: -Once says so, for a caller that asks for a single pass (it never loops).
param([Parameter(Mandatory)]$Id, [string]$Root = '.', [switch]$Once)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$cfg = Get-WorkflowConfig -Root $Root
Sync-ItemWatch -Config $cfg -Id $Id -Root $Root | ConvertTo-Json -Depth 4
exit 0