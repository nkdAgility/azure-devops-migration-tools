# procdef-defaults (#3454): ProcessDefinitionProcessor with Processes or ProcessMaps left out.
#   config.json                      Processes names amt3454-scratch only, ProcessMaps omitted. main: NullReferenceException
#                                    (ProcessMaps.ContainsKey), non-zero exit. Fixed: exit 0, amt3454-scratch in the target.
#   config-processes-omitted.json    Processes omitted. Run on main only: NullReferenceException (Processes.Count) before
#                                    any write. Not run on the fix: it would write every custom source process to the
#                                    shared target org. Unit tests (ProcessSelectionTests) cover it.
#   config-both-set.json             both set (map to amt3454-scratch-tgt); exit 0 on main and on the fix.
# Run cleanup.ps1 afterwards: it deletes the scratch processes and projects in both orgs.
$ErrorActionPreference = "Stop"
Import-Module (Join-Path $PSScriptRoot "..\..\E2EAzDo.psm1") -Force
Import-Module (Join-Path $PSScriptRoot "..\..\E2EProcess.psm1") -Force
$srcOrg = "nkdagility-adomt-source"; $tgtOrg = "nkdagility-adomt-target"; $Process = "amt3454-scratch"

Set-E2EOrg $tgtOrg
foreach ($leftover in $Process, "amt3454-scratch2", "amt3454-scratch-tgt") {
    if (Get-E2EProcessId $leftover $tgtOrg) { throw "Process $leftover already exists in $tgtOrg; run cleanup.ps1 first." }
}
New-E2EProject -Name "amt3454-tgt" -Process "amte2e-agile" -Org $tgtOrg | Out-Null

Set-E2EOrg $srcOrg
$procId = New-E2EBaseProcess -Name $Process -Wits @("User Story") -Org $srcOrg
# A second process with its own customised User Story: the two types share a name (config-two-processes.json).
$proc2Id = New-E2EBaseProcess -Name "amt3454-scratch2" -Wits @("User Story") -Org $srcOrg
New-E2EProject -Name "amt3454-src" -Process $Process -Org $srcOrg | Out-Null
"seeded procdef-defaults: process $Process ($procId) in $srcOrg"
