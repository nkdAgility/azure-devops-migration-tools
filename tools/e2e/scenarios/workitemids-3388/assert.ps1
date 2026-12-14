#Requires -Version 7.0
# workitemids-3388 assertions, after config.json ran with A, B and the missing ID listed: exactly A and B are in the
# target, C and D are not, the log warns about the missing ID, and the not-found run (config-notfound.json, if it ran
# first against its own target) migrated nothing. The caller checks the exit codes: 0 for config.json, non-zero for config-notfound.json.
param([string]$OutFile, [Parameter(Mandatory)][string]$LogDirectory)
$ErrorActionPreference = "Stop"
$cfg = Get-Content (Join-Path $PSScriptRoot "config.json") -Raw | ConvertFrom-Json
$Tgt = $cfg.MigrationTools.Endpoints.Target.Project
$NfTgt = (Get-Content (Join-Path $PSScriptRoot "config-notfound.json") -Raw | ConvertFrom-Json).MigrationTools.Endpoints.Target.Project
Import-Module (Join-Path $PSScriptRoot "..\..\E2EAssert.psm1") -Force
Import-Module (Join-Path $PSScriptRoot "..\..\E2ESeed.psm1") -Force
Import-Module (Join-Path $PSScriptRoot "..\..\E2EAzDo.psm1") -Force
$s = Read-E2EState $PSScriptRoot
$r = @()

foreach ($k in "a", "b") {
    $t = Find-E2ETargetItem -Project $Tgt -SourceId $s.$k -Org nkdagility-adomt-target
    $r += New-E2EResult "listed item $($s.$k) migrated" ($null -ne $t) "target $($t.id)"
}
foreach ($k in "c", "d") {
    $t = Find-E2ETargetItem -Project $Tgt -SourceId $s.$k -Org nkdagility-adomt-target
    $r += New-E2EResult "unlisted item $($s.$k) not migrated" ($null -eq $t) "target $($t.id)"
}
$tgtItems = @(Get-E2EAllWorkItems $Tgt -Org nkdagility-adomt-target)
$r += New-E2EResult "only the two listed items are in the target" ($tgtItems.Count -eq 2) "$($tgtItems.Count) target items"
$nfItems = @(Get-E2EAllWorkItems $NfTgt -Org nkdagility-adomt-target)
$r += New-E2EResult "not-found run migrated nothing" ($nfItems.Count -eq 0) "$($nfItems.Count) target items in $NfTgt"

$log = Get-ChildItem $LogDirectory -Recurse -Filter "migration2*.log" | Sort-Object LastWriteTime | Select-Object -Last 1
$text = if ($log) { Get-Content $log.FullName -Raw } else { "" }
$r += New-E2EResult "run log found" ($null -ne $log) "LogDirectory $LogDirectory"
$r += New-E2EResult "missing ID $($s.missing) reported" ($text -match "WorkItemIDs lists $($s.missing)") ""
$r += New-E2EResult "selection of 2 reported" ($text -match "narrows the query result to 2 work items") ""
exit (Write-E2EResults $r $OutFile)
