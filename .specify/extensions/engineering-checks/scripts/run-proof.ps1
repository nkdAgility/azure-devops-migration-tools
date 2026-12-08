# Runs the repo's end-to-end proof (its "e2eProof" command in .specify/memory/workflow.json) for the current item, as a
# workflow step before the pull request is opened (#266). The proof command records itself with record-proof.ps1 on
# the commit it ran on. A repo with no e2eProof command has nothing to run, and the step passes.
#   pwsh .specify/extensions/engineering-checks/scripts/run-proof.ps1
param([string]$Root = '.')
$ErrorActionPreference = 'Stop'
$wf = Join-Path $Root '.specify/memory/workflow.json'
$cmd = if (Test-Path $wf) { $j = Get-Content $wf -Raw | ConvertFrom-Json; if ($j.PSObject.Properties['e2eProof']) { "$($j.e2eProof)" } else { '' } } else { '' }
if (-not $cmd) { 'no e2eProof command in this repo: nothing to run'; exit 0 }
Push-Location $Root
try { & pwsh -NoProfile -Command $cmd; $code = $LASTEXITCODE } finally { Pop-Location }
if ($code -ne 0) { Write-Error "the end-to-end proof failed (exit $code): fix the change and run the step again"; exit 1 }
exit 0
