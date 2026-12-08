# First step of a Spec Kit workflow run: makes the item current for the scripts that read .specify/items/current.json
# (open-pr.ps1, merge.ps1), then moves it into its first working state through the policy check.
# -Wkr names who works the item when none is recorded (an engine-hosted run: the Approved to Refining policy needs one).
param([Parameter(Mandatory)]$Id, [Parameter(Mandatory)][string]$To, [string]$Root = '.', [string]$Wkr)
$ErrorActionPreference = 'Stop'
$Id = "$Id".TrimStart('#')
$dir = Join-Path $Root '.specify/items'; New-Item -ItemType Directory -Force $dir | Out-Null
@{ number = [int]$Id } | ConvertTo-Json | Set-Content (Join-Path $dir 'current.json') -Encoding utf8
if ($Wkr) {
    Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
    & (Get-Module Workflow) { param($r, $i, $w) $script:StoreRoot = $r; if (-not (Get-StoredWkr $i)) { Set-StoredWkr $i $w } } (Resolve-Path $Root).Path $Id $Wkr
}
Push-Location $Root
try { & pwsh -NoProfile -File (Join-Path $PSScriptRoot 'advance.ps1') -Id $Id -To $To -Reason "started by the workflow run"; exit $LASTEXITCODE }
finally { Pop-Location }
