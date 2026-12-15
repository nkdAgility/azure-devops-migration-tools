# Runs only the end-to-end tests named, even a single one, so a change can be checked in minutes while iterating.
# It uses the repo's "e2eTargeted" command in .specify/memory/workflow.json, with {scenarios} replaced by -Scenarios.
# A targeted run is kept on the item as evidence and is never the proof: pushing the branch for review still needs
# the full proof (the repo's "e2eProof" command), which stands until code changes.
#   pwsh -NoProfile -File .specify/extensions/engineering-checks/scripts/proof-targeted.ps1 -Scenarios "<test or filter>"
param([Parameter(Mandatory)][string]$Scenarios, [int]$Id, [string]$Root = '.')
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$wf = Join-Path $Root '.specify/memory/workflow.json'
$j = if (Test-Path $wf) { Get-Content $wf -Raw | ConvertFrom-Json } else { $null }
$cmd = if ($j -and $j.PSObject.Properties['e2eTargeted']) { "$($j.e2eTargeted)" } else { '' }
if (-not $cmd) { Write-Error "this repo has no e2eTargeted command in .specify/memory/workflow.json, so tests cannot be run one at a time here: run the full proof ($(if ($j) { $j.e2eProof }))"; exit 1 }
if ($cmd -notmatch '\{scenarios\}') { Write-Error "e2eTargeted in workflow.json has no {scenarios} placeholder: '$cmd'"; exit 1 }
if (-not $Id) { $cur = Join-Path $Root '.specify/items/current.json'; if (Test-Path $cur) { $Id = [int](Get-Content $cur -Raw | ConvertFrom-Json).number } }
$run = $cmd.Replace('{scenarios}', "'" + $Scenarios.Replace("'", "''") + "'")
$env:NKDA_PROOF_TARGETED = '1'
Push-Location $Root
try { & pwsh -NoProfile -Command $run; $code = $LASTEXITCODE } finally { Pop-Location; Remove-Item Env:NKDA_PROOF_TARGETED -ErrorAction SilentlyContinue }
if ($Id) {
    $sha = "$(git -C $Root rev-parse HEAD 2>$null)".Trim()
    & (Get-Module Workflow) { param($r, $i, $h, $s, $ok) $script:StoreRoot = $r; Add-StoredTargetedRun $i $h $s $ok } (Resolve-Path $Root).Path $Id $sha $Scenarios ($code -eq 0)
}
if ($code -ne 0) { Write-Error "targeted run failed (exit $code): $Scenarios"; exit 1 }
"targeted run passed: $Scenarios. It is not the proof: pushing for review needs the full proof."
exit 0
