#Requires -Version 7.0
# historical-3509 assertions (#3509). Migrates the seeded stories unless the proof already has, then:
#  1. the first run (default RemovedPaths: PlaceUnderHistorical) exits 0;
#  2. the target has Area\Historical\Gone3509 and Iteration\Historical\Sprint Gone3509, the iteration without dates;
#  3. story 1's revisions are saved on those Historical paths;
#  4. Keep3509, still in the source tree, is created at the top of the target's areas and not under Historical;
#  5. a mapped removed path goes to its mapping, and another project's path keeps its project name after Historical;
#  6. a re-run exits 0 and creates no node under Historical;
#  7. with RemovedPaths: StopRun into Tgt2, the run exits non-zero, names the missing paths and creates no Historical node.
# -BuildOutput runs another build (for example main's), as Invoke-MigrationE2E.ps1 takes it.
param([string]$OutFile, [string]$BuildOutput)
$ErrorActionPreference = "Stop"
Import-Module (Join-Path $PSScriptRoot "..\..\E2EAzDo.psm1") -Force
Import-Module (Join-Path $PSScriptRoot "..\..\E2ESeed.psm1") -Force
Import-Module (Join-Path $PSScriptRoot "..\..\E2EAssert.psm1") -Force
$s = Read-E2EState $PSScriptRoot
$harness = Join-Path $PSScriptRoot "..\..\Invoke-MigrationE2E.ps1"
$org = "nkdagility-adomt-target"
Set-E2EOrg $org

function New-Config([string]$Tgt, [string]$RemovedPaths) {
    $cfg = Join-Path ([IO.Path]::GetTempPath()) "amte2e-3509-$Tgt-$RemovedPaths.json"
    $text = (Get-Content (Join-Path $PSScriptRoot "config.json") -Raw).Replace("amte2e-3509-src", $s.Src).Replace("amte2e-3509-tgt", $Tgt).Replace('"PlaceUnderHistorical"', "`"$RemovedPaths`"")
    # StopRun is the behaviour before #3509: with CreateMissingPaths on, that created the old path under the target
    # project and carried on, so the strict stop needs CreateMissingPaths off as well.
    if ($RemovedPaths -eq "StopRun") { $text = $text.Replace('"CreateMissingPaths": true', '"CreateMissingPaths": false') }
    $text | Set-Content $cfg -Encoding utf8
    $cfg
}
function Invoke-Run([string]$Cfg, [string]$Name) {
    $dir = Join-Path ([IO.Path]::GetTempPath()) "amte2e-3509-$Name-$([Guid]::NewGuid().ToString('N').Substring(0, 8))"
    $build = if ($BuildOutput) { @("-BuildOutput", $BuildOutput) } else { @() }
    $out = @(pwsh -NoProfile -File $harness -Config $Cfg -LogDirectory $dir -Item 3509 @build 2>&1 | ForEach-Object { "$_" })
    $code = $LASTEXITCODE
    $log = @(Get-ChildItem $dir -Recurse -File -Filter *.log | Get-Content)
    [pscustomobject]@{ Exit = $code; Summary = ($out | Where-Object { $_ -match 'Work items:' } | Select-Object -Last 1); Log = $log }
}
function Get-Tree([string]$Project, [string]$Group) {
    $root = Invoke-E2ERest "$Project/_apis/wit/classificationnodes/${Group}?`$depth=10" -Org $org
    $all = [System.Collections.Generic.List[object]]::new()
    $walk = { param($n) $all.Add($n); foreach ($c in @($n.children)) { if ($c) { & $walk $c } } }
    & $walk $root
    $all
}
function Find-Node($Tree, [string]$Path) { $Tree | Where-Object { $_.path -ieq $Path } | Select-Object -First 1 }

$r = @()
$cfg = New-Config $s.Tgt "PlaceUnderHistorical"
if (-not (Find-E2ETargetItem $s.Tgt $s.Gone)) {
    $a = Invoke-Run $cfg "first"
    $r += New-E2EResult "first run exits 0" ($a.Exit -eq 0) "exit $($a.Exit); $($a.Summary)"
}
$areas = Get-Tree $s.Tgt "Areas"; $iters = Get-Tree $s.Tgt "Iterations"
$histArea = Find-Node $areas "\$($s.Tgt)\Area\Historical\Gone3509"
$histIter = Find-Node $iters "\$($s.Tgt)\Iteration\Historical\Sprint Gone3509"
$r += New-E2EResult "removed area and iteration are under Historical" ($null -ne $histArea -and $null -ne $histIter) "area: $($histArea.path); iteration: $($histIter.path)"
$r += New-E2EResult "the Historical iteration has no dates" ($histIter -and -not $histIter.attributes.startDate -and -not $histIter.attributes.finishDate) "attributes: $($histIter.attributes | ConvertTo-Json -Compress)"

$t1 = Find-E2ETargetItem $s.Tgt $s.Gone
$revs = @(if ($t1) { Get-E2ERevisions $t1.id -Org $org })
$onHist = @($revs | Where-Object { $_.fields.'System.AreaPath' -ieq "$($s.Tgt)\Historical\Gone3509" -and $_.fields.'System.IterationPath' -ieq "$($s.Tgt)\Historical\Sprint Gone3509" })
$r += New-E2EResult "story 1's early revisions are saved on the Historical paths" ($onHist.Count -gt 0) "revisions on Historical: $($onHist.Count) of $($revs.Count); paths: $(@($revs | ForEach-Object { $_.fields.'System.AreaPath' + ' | ' + $_.fields.'System.IterationPath' }) -join '; ')"

$keep = Find-Node $areas "\$($s.Tgt)\Area\Keep3509"
$keepHist = Find-Node $areas "\$($s.Tgt)\Area\Historical\Keep3509"
$t2 = Find-E2ETargetItem $s.Tgt $s.Keep
$t2Area = if ($t2) { (Invoke-E2ERest "_apis/wit/workitems/$($t2.id)?fields=System.AreaPath" -Org $org).fields.'System.AreaPath' }
$r += New-E2EResult "a path still in the source tree is not placed under Historical" ($null -ne $keep -and $null -eq $keepHist -and $t2Area -ieq "$($s.Tgt)\Keep3509") "Keep3509 node: $($keep.path); under Historical: $($keepHist.path); story 2 area: $t2Area"

$renamed = Find-Node $areas "\$($s.Tgt)\Area\Renamed3509"
$mappedHist = Find-Node $areas "\$($s.Tgt)\Area\Historical\Mapped3509"
$t3 = Find-E2ETargetItem $s.Tgt $s.Mapped
$t3Areas = @(if ($t3) { Get-E2ERevisions $t3.id -Org $org | ForEach-Object { $_.fields.'System.AreaPath' } })
$r += New-E2EResult "a mapped removed path goes where the mapping says, not under Historical" ($null -ne $renamed -and $null -eq $mappedHist -and $t3Areas -contains "$($s.Tgt)\Renamed3509") "Renamed3509 node: $($renamed.path); under Historical: $($mappedHist.path); story 3 areas: $($t3Areas -join '; ')"

$otherHist = Find-Node $areas "\$($s.Tgt)\Area\Historical\$($s.Src2)\Other3509"
$t4 = Find-E2ETargetItem $s.Tgt $s.Other
$t4Areas = @(if ($t4) { Get-E2ERevisions $t4.id -Org $org | ForEach-Object { $_.fields.'System.AreaPath' } })
$r += New-E2EResult "another project's path keeps its project name after Historical" ($null -ne $otherHist -and $t4Areas -contains "$($s.Tgt)\Historical\$($s.Src2)\Other3509") "node: $($otherHist.path); story 4 areas: $($t4Areas -join '; ')"

$b = Invoke-Run $cfg "rerun"
$created0 = @($b.Log | Where-Object { $_ -match 'nodes created under Historical: 0' })
$r += New-E2EResult "a re-run exits 0 and creates nothing under Historical" ($b.Exit -eq 0 -and $created0.Count -gt 0) "exit $($b.Exit); count lines: $(@($b.Log | Where-Object { $_ -match 'placed under Historical' }) -join ' / ')"

$cfg2 = New-Config $s.Tgt2 "StopRun"
$c = Invoke-Run $cfg2 "stoprun"
$missing = @($c.Log | Where-Object { $_ -match 'MISSING Area or Iteration Paths|Missing Iterations in Target' })
$hist2 = Find-Node (Get-Tree $s.Tgt2 "Areas") "\$($s.Tgt2)\Area\Historical"
$r += New-E2EResult "StopRun exits non-zero, names the missing paths and creates no Historical node" ($c.Exit -ne 0 -and $missing.Count -gt 0 -and $null -eq $hist2) "exit $($c.Exit); missing-path lines: $($missing.Count); Historical in Tgt2: $($hist2.path)"

Remove-Item $cfg, $cfg2 -ErrorAction SilentlyContinue
exit (Write-E2EResults $r $OutFile)
