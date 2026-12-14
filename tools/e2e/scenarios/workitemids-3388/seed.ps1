#Requires -Version 7.0
# workitemids-3388: #3388. WorkItemIDs narrows the WIQLQuery result. Seeds four User Stories (A to D) in the source,
# and two target projects: Tgt for config.json (no WorkItemIDs, so all four migrate, as before the change) and IdsTgt
# for the runs assert.ps1 makes with WorkItemIDs set.
param([string]$Src = "amt3388-isrc", [string]$Tgt = "amt3388-itgt", [string]$IdsTgt = "amt3388-iidstgt", [string]$Process = "amte2e-agile")
$ErrorActionPreference = "Stop"
Import-Module (Join-Path $PSScriptRoot "..\..\E2EAzDo.psm1") -Force
Import-Module (Join-Path $PSScriptRoot "..\..\E2ESeed.psm1") -Force
# Pool projects keep their own names (#3366): -Name is only a label, so use the name each project comes back with.
Set-E2EOrg "nkdagility-adomt-target"
$Tgt = (New-E2EProject -Name $Tgt -Process $Process).name
$IdsTgt = (New-E2EProject -Name $IdsTgt -Process $Process).name
Set-E2EOrg "nkdagility-adomt-source"; $Src = (New-E2EProject -Name $Src -Process $Process).name
$ids = foreach ($n in "A", "B", "C", "D") {
    (Set-E2EWorkItem $Src "User Story" -Fields ([ordered]@{ "System.Title" = "ids-3388 story $n" })).id
}
Save-E2EState $PSScriptRoot @{ Src = $Src; Tgt = $Tgt; IdsTgt = $IdsTgt; a = $ids[0]; b = $ids[1]; c = $ids[2]; d = $ids[3]; missing = 2147480000 }
"seeded workitemids-3388 in ${Src}: A $($ids[0]) B $($ids[1]) C $($ids[2]) D $($ids[3]); targets $Tgt, $IdsTgt"
