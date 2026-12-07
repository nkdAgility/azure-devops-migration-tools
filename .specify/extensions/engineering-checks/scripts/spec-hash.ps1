# Prints a spec's sha256 as the workflow computes it (UTF-8, line endings as LF), for the Fable assessment's
# 'Spec sha256:' line, which auto-approve.ps1 checks against the spec (#182).
#   pwsh .specify/extensions/engineering-checks/scripts/spec-hash.ps1 <spec>
param([Parameter(Mandatory)][string]$Path)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
if (-not (Test-Path $Path)) { Write-Error "no file at $Path"; exit 1 }
Get-TextHash (Resolve-Path $Path).Path
exit 0
