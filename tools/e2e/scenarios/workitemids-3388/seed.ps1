#Requires -Version 7.0
# workitemids-3388: WorkItemIDs narrows the WIQLQuery result. Four stories are seeded; config.json migrates two of them.
# Their IDs are only known after seeding, so the migration takes them from the environment (printed by this seed):
#   MigrationTools__Processors__0__WorkItemIDs__0 = <first>, __1 = <second>, __2 = 2147480000 (listed, but not in the source).
# config-notfound.json lists only 2147480000, so no item is found and the run must stop with a non-zero exit code.
param([string]$Process = "amte2e-agile")
$ErrorActionPreference = "Stop"
$cfg = Get-Content (Join-Path $PSScriptRoot "config.json") -Raw | ConvertFrom-Json
$Src = $cfg.MigrationTools.Endpoints.Source.Project
$Tgt = $cfg.MigrationTools.Endpoints.Target.Project
$NfTgt = (Get-Content (Join-Path $PSScriptRoot "config-notfound.json") -Raw | ConvertFrom-Json).MigrationTools.Endpoints.Target.Project
Import-Module (Join-Path $PSScriptRoot "..\..\E2EAzDo.psm1") -Force
Import-Module (Join-Path $PSScriptRoot "..\..\E2ESeed.psm1") -Force

Set-E2EOrg nkdagility-adomt-target
$Tgt = (New-E2EProject -Name $Tgt -Process $Process).name
$NfTgt = (New-E2EProject -Name $NfTgt -Process $Process).name
Set-E2EOrg nkdagility-adomt-source
$Src = (New-E2EProject -Name $Src -Process $Process).name

$ids = foreach ($n in "A", "B", "C", "D") {
    (Set-E2EWorkItem $Src "User Story" -Fields ([ordered]@{ "System.Title" = "ids-3388 story $n" })).id
}
Save-E2EState $PSScriptRoot @{ a = $ids[0]; b = $ids[1]; c = $ids[2]; d = $ids[3]; missing = 2147480000 }
"seeded workitemids-3388: A $($ids[0]) B $($ids[1]) C $($ids[2]) D $($ids[3]); migrate A and B with`n  `$env:MigrationTools__Processors__0__WorkItemIDs__0='$($ids[0])'; `$env:MigrationTools__Processors__0__WorkItemIDs__1='$($ids[1])'; `$env:MigrationTools__Processors__0__WorkItemIDs__2='2147480000'"
