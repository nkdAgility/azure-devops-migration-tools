#Requires -Version 7.0
# historical-3509: #3509. Revisions on area and iteration paths that were deleted from the source go under
# <TargetProject>\Historical\{old path}; a path still in the source tree is created where it maps to, never under
# Historical. Seeds two User Stories:
#  - story 1 is created on Area "Gone3509" and Iteration "Sprint Gone3509", then both nodes are deleted (Azure DevOps
#    moves the story to the root), so only its history uses them;
#  - story 2 is created on Area "Keep3509", which stays in the source tree;
#  - story 3 is created on Area "Mapped3509", then that node is deleted; config.json maps it to "Renamed3509";
#  - story 4 is created in a second source project, Src2, on its Area "Other3509", then moved into Src, so its first
#    revision is on another project's path.
# Two targets: Tgt for the default (PlaceUnderHistorical), Tgt2 for RemovedPaths: StopRun.
param([string]$Src = "amte2e-3509-src", [string]$Src2 = "amte2e-3509-src2", [string]$Tgt = "amte2e-3509-tgt", [string]$Tgt2 = "amte2e-3509-tgt2", [string]$Process = "amte2e-agile")
$ErrorActionPreference = "Stop"
Import-Module (Join-Path $PSScriptRoot "..\..\E2EAzDo.psm1") -Force
Import-Module (Join-Path $PSScriptRoot "..\..\E2ESeed.psm1") -Force
# Pool projects keep their own names (#3366): -Name is only a label, so use the name each project comes back with.
Set-E2EOrg "nkdagility-adomt-target"; $Tgt = (New-E2EProject -Name $Tgt -Process $Process).name
$Tgt2 = (New-E2EProject -Name $Tgt2 -Process $Process).name
Set-E2EOrg "nkdagility-adomt-source"; $Src = (New-E2EProject -Name $Src -Process $Process).name
$Src2 = (New-E2EProject -Name $Src2 -Process $Process).name

$null = New-E2ENode $Src Areas "Gone3509"
$null = New-E2ENode $Src Areas "Keep3509"
$null = New-E2ENode $Src Areas "Mapped3509"
$null = New-E2ENode $Src2 Areas "Other3509"
$null = New-E2ENode $Src Iterations "Sprint Gone3509" -Start (Get-Date "2025-01-06") -Finish (Get-Date "2025-01-17")

$gone = (Set-E2EWorkItem $Src "User Story" -Fields ([ordered]@{
            "System.Title" = "st3509 story on removed paths"
            "System.AreaPath" = "$Src\Gone3509"
            "System.IterationPath" = "$Src\Sprint Gone3509" })).id
$null = Set-E2EWorkItem -Id $gone -Fields ([ordered]@{ "System.State" = "Active" })
$keep = (Set-E2EWorkItem $Src "User Story" -Fields ([ordered]@{
            "System.Title" = "st3509 story on a kept path"
            "System.AreaPath" = "$Src\Keep3509" })).id
$mapped = (Set-E2EWorkItem $Src "User Story" -Fields ([ordered]@{
            "System.Title" = "st3509 story on a removed, mapped path"
            "System.AreaPath" = "$Src\Mapped3509" })).id
$other = (Set-E2EWorkItem $Src2 "User Story" -Fields ([ordered]@{
            "System.Title" = "st3509 story from another project"
            "System.AreaPath" = "$Src2\Other3509" })).id
$null = Set-E2EWorkItem -Id $other -Fields ([ordered]@{ "System.TeamProject" = $Src; "System.AreaPath" = $Src; "System.IterationPath" = $Src })

# Delete the removed nodes; their work items move to the project root, so the old paths remain only in history.
$areaRoot = Invoke-E2ERest "$Src/_apis/wit/classificationnodes/Areas"
$iterRoot = Invoke-E2ERest "$Src/_apis/wit/classificationnodes/Iterations"
Invoke-E2ERest "$Src/_apis/wit/classificationnodes/Areas/Gone3509?`$reclassifyId=$($areaRoot.id)" -Method DELETE | Out-Null
Invoke-E2ERest "$Src/_apis/wit/classificationnodes/Areas/Mapped3509?`$reclassifyId=$($areaRoot.id)" -Method DELETE | Out-Null
Invoke-E2ERest "$Src/_apis/wit/classificationnodes/Iterations/$([Uri]::EscapeDataString('Sprint Gone3509'))?`$reclassifyId=$($iterRoot.id)" -Method DELETE | Out-Null

Save-E2EState $PSScriptRoot @{ Src = $Src; Src2 = $Src2; Tgt = $Tgt; Tgt2 = $Tgt2; Gone = $gone; Keep = $keep; Mapped = $mapped; Other = $other }
"seeded historical-3509 in ${Src}: story $gone on removed paths, story $keep on Keep3509, story $mapped on Mapped3509, story $other from $Src2; targets $Tgt, $Tgt2"
