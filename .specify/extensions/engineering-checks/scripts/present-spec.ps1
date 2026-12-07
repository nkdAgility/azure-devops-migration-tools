# Records the version of a spec the operator is being shown, so spec-agreed.ps1 can bind his approval to it.
# For an item whose spec is not spec.md (a bug's item.md, say), where spec-to-item.ps1 does not apply.
# A spec already presented and unchanged is not presented again, so an approval he has given still stands.
param([Parameter(Mandatory)][string]$Path, [int]$Id)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
if (-not $Id) { $Id = (Get-Content .specify/items/current.json -Raw | ConvertFrom-Json).number }
if (-not (Test-Path $Path)) { Write-Error "$Path does not exist."; exit 1 }
$full = (Resolve-Path $Path).Path
$rel = [IO.Path]::GetRelativePath((Get-Location), $full).Replace('\', '/')
$st = Get-StoredSpec '.' $Id
if ($st -and $st.approval) { Write-Error "#$Id already has a recorded spec approval; a changed spec needs a new presentation through the review gate."; exit 1 }
if ($st -and $st.presented -and (Test-TextHash $full "$($st.presented['sha256'])")) { "#$Id`: $rel is already presented, unchanged."; exit 0 }
Set-StoredSpecPresented '.' $Id $rel (Get-TextHash $full)
"#$Id`: presented $rel"
exit 0
