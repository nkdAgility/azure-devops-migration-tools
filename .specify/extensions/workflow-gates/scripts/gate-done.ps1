# Records the Output Done evidence (its confidence file) on the item, keeps its confidence in board state (merge.ps1
# reads it there: the reviews file is removed before the pull request is marked ready), and moves it on through the policy.
# There is no outcome gate here: the end-to-end scenarios run in the merge queue, on the combined result
# (the operator, 2026-12-03).
param([Parameter(Mandatory)][ValidateSet('output')][string]$Gate)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
# The item is read once; the evidence is recorded on, and the move made for, that same item.
$id = (Get-Content .specify/items/current.json -Raw | ConvertFrom-Json).number
$conf = ".specify/reviews/$Gate-confidence.md"
if (-not (Test-Path $conf)) { Write-Error "$conf was not written."; exit 1 }
$text = Get-Content $conf -Raw
$m = [regex]::Match($text, '(?im)^Confidence:\s*(\d{1,3})\s*%')
if (-not $m.Success) { Write-Error "$conf has no 'Confidence: N%' line."; exit 1 }
Set-StoredConfidence $id $Gate ([int]$m.Groups[1].Value)
& (Join-Path $PSScriptRoot 'record.ps1') -Section 'Output done evidence' -Body $text -Id $id
& (Join-Path $PSScriptRoot 'advance.ps1') -Reason 'Output Done: automated checks passed and manual validation scored' -Id $id
exit $LASTEXITCODE
