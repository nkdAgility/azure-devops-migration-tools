# Records the Output Done evidence (its confidence file) on the item and moves it on through the policy.
# There is no outcome gate here: the live end-to-end proof is the merge queue's required check on the combined
# result (the operator, 2026-12-03).
param([Parameter(Mandatory)][ValidateSet('output')][string]$Gate)
$ErrorActionPreference = 'Stop'
# The item is read once; the evidence is recorded on, and the move made for, that same item.
$id = (Get-Content .specify/items/current.json -Raw | ConvertFrom-Json).number
$conf = ".specify/reviews/$Gate-confidence.md"
if (-not (Test-Path $conf)) { Write-Error "$conf was not written."; exit 1 }
& (Join-Path $PSScriptRoot 'record.ps1') -Section 'Output done evidence' -Body (Get-Content $conf -Raw) -Id $id
& (Join-Path $PSScriptRoot 'advance.ps1') -Reason 'Output Done: automated checks passed and manual validation scored' -Id $id
exit $LASTEXITCODE
