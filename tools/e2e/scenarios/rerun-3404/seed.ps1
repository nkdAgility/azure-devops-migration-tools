#Requires -Version 7.0
# rerun-3404: #3404. A re-run compared the target's State with the source's raw State, so a story whose State a
# FieldValueMap changed (Active -> Resolved in config.json) failed every re-run. Seeds 5 User Stories, each moved
# New -> Active so they have two revisions.
param([string]$Src = "amte2e-3404-src", [string]$Tgt = "amte2e-3404-tgt", [string]$Process = "amte2e-agile", [int]$Count = 5)
$ErrorActionPreference = "Stop"
Import-Module (Join-Path $PSScriptRoot "..\..\E2EAzDo.psm1") -Force
Import-Module (Join-Path $PSScriptRoot "..\..\E2ESeed.psm1") -Force
# Pool projects keep their own names (#3366): -Name is only a label, so use the name each project comes back with.
Set-E2EOrg "nkdagility-adomt-target"; $Tgt = (New-E2EProject -Name $Tgt -Process $Process).name
Set-E2EOrg "nkdagility-adomt-source"; $Src = (New-E2EProject -Name $Src -Process $Process).name
$ids = @(for ($i = 1; $i -le $Count; $i++) {
    $id = (Set-E2EWorkItem $Src "User Story" -Fields ([ordered]@{ "System.Title" = "st3404 story $i" })).id
    $null = Set-E2EWorkItem -Id $id -Fields ([ordered]@{ "System.State" = "Active" })
    $id })
Save-E2EState $PSScriptRoot @{ Src = $Src; Tgt = $Tgt; Items = $ids }
"seeded rerun-3404 in ${Src}: $($ids.Count) Active stories; target $Tgt"
