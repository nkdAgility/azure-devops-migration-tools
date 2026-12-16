#Requires -Version 7.0
# queries assertions (#3385). After the migration, on the target project:
#  1. every seeded shared query is in Shared Queries/amte2e;
#  2. "mapped area" names the remapped area (Squad B) and returns the migrated story;
#  3. "mapped iteration" names the remapped iteration (Sprint Three) and Sprint 1, and returns the migrated story;
#  4. "mapped state" uses the mapped state (Active), not the source state (Resolved), and returns the migrated story;
#  5. failure path: "conflicting state", whose per-type state maps disagree, keeps its literal ('Closed') as written.
param([string]$Src = "amte2e-qt-src", [string]$Tgt = "amte2e-qt-tgt", [string]$OutFile)
$ErrorActionPreference = "Stop"
Import-Module (Join-Path $PSScriptRoot "..\..\E2EAzDo.psm1") -Force
Import-Module (Join-Path $PSScriptRoot "..\..\E2EAssert.psm1") -Force
$org = "nkdagility-adomt-target"
Set-E2EOrg $org

$results = [System.Collections.Generic.List[object]]::new()
$folder = Invoke-E2ERest "$Tgt/_apis/wit/queries/Shared%20Queries/amte2e?`$depth=1&`$expand=wiql" -Org $org
$queries = @{}; foreach ($q in @($folder.children)) { if ($q) { $queries[$q.name] = $q } }
foreach ($n in "plain open items", "squad next iteration", "squad areas", "mapped area", "mapped iteration", "mapped state", "conflicting state") {
    $results.Add((New-E2EResult "query '$n' migrated" ($queries.Contains($n)) $(if ($queries.Contains($n)) { $queries[$n].wiql } else { "missing" })))
}

function Test-Returns([string]$Name) {
    if (-not $queries.Contains($Name)) { return New-E2EResult "query '$Name' returns the migrated story" $false "query missing" }
    $ids = @((Invoke-E2ERest "$Tgt/_apis/wit/wiql/$($queries[$Name].id)" -Org $org).workItems | ForEach-Object id)
    $titles = if ($ids) { @((Invoke-E2ERest "$Tgt/_apis/wit/workitems?ids=$($ids -join ',')&fields=System.Title" -Org $org).value | ForEach-Object { $_.fields.'System.Title' }) } else { @() }
    New-E2EResult "query '$Name' returns the migrated story" ($titles -contains "qt mapped story") "returned: $($titles -join '; ')"
}
function Test-Wiql([string]$Name, [string]$Check, [scriptblock]$Pass) {
    $w = if ($queries.Contains($Name)) { "$($queries[$Name].wiql)" } else { "" }
    New-E2EResult "query '$Name' $Check" ([bool](& $Pass $w)) $w
}

$results.Add((Test-Wiql "mapped area" "names $Tgt\Squad B" { param($w) $w -match [regex]::Escape("'$Tgt\Squad B'") }))
$results.Add((Test-Returns "mapped area"))
$results.Add((Test-Wiql "mapped iteration" "names $Tgt\Sprint Three and $Tgt\Sprint 1" { param($w) $w -match [regex]::Escape("'$Tgt\Sprint Three'") -and $w -match [regex]::Escape("'$Tgt\Sprint 1'") }))
$results.Add((Test-Returns "mapped iteration"))
$results.Add((Test-Wiql "mapped state" "uses 'Active', not 'Resolved'" { param($w) $w -match "'Active'" -and $w -notmatch "'Resolved'" }))
$results.Add((Test-Returns "mapped state"))
$results.Add((Test-Wiql "conflicting state" "keeps 'Closed' as written" { param($w) $w -match "'Closed'" }))

Write-E2EResults $results $OutFile
if (@($results | Where-Object { -not $_.Pass }).Count) { exit 1 }
exit 0
