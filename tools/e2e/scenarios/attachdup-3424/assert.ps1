#Requires -Version 7.0
# attachdup-3424 assertions (#3424): migrates the seeded Task unless the proof already has, then re-runs it.
#  1. the first run exits 0 and the target holds each attachment once (notes_v1.txt, plain.txt, long.txt);
#  2. the re-run exits 0, does not report an attachment missing, and the target still holds each attachment once.
# -BuildOutput runs another build (for example main's), as Invoke-MigrationE2E.ps1 takes it.
param([string]$OutFile, [string]$BuildOutput)
$ErrorActionPreference = "Stop"
Import-Module (Join-Path $PSScriptRoot "..\..\E2EAzDo.psm1") -Force
Import-Module (Join-Path $PSScriptRoot "..\..\E2ESeed.psm1") -Force
Import-Module (Join-Path $PSScriptRoot "..\..\E2EAssert.psm1") -Force
$s = Read-E2EState $PSScriptRoot
$cfg = Join-Path ([IO.Path]::GetTempPath()) "amte2e-3424-$($s.Tgt).json"
$j = (Get-Content (Join-Path $PSScriptRoot "config.json") -Raw).Replace("amt3424-asrc", $s.Src).Replace("amt3424-atgt", $s.Tgt) | ConvertFrom-Json
$j.MigrationTools.Processors[0].WIQLQuery = "SELECT [System.Id] FROM WorkItems WHERE [System.TeamProject] = @TeamProject AND [System.Id] = $($s.Item)"
$j | ConvertTo-Json -Depth 20 | Set-Content $cfg -Encoding utf8
$harness = Join-Path $PSScriptRoot "..\..\Invoke-MigrationE2E.ps1"
function Invoke-Run([string]$Name) {
    $dir = Join-Path ([IO.Path]::GetTempPath()) "amte2e-3424-$($s.Tgt)-$Name"
    $build = if ($BuildOutput) { @("-BuildOutput", $BuildOutput) } else { @() }
    $out = @(pwsh -NoProfile -File $harness -Config $cfg -LogDirectory $dir -Item 3424 @build 2>&1 | ForEach-Object { "$_" })
    $code = $LASTEXITCODE
    $log = @(Get-ChildItem $dir -Recurse -File -Filter *.log | Get-Content)
    [pscustomobject]@{ Exit = $code; Summary = ($out | Where-Object { $_ -match 'Work items:' } | Select-Object -Last 1); Log = $log }
}
function Get-Counts {
    $t = Find-E2ETargetItem $s.Tgt $s.Item
    if (-not $t) { return $null }
    $wi = Invoke-E2ERest "_apis/wit/workitems/$($t.id)?`$expand=relations" -Org "nkdagility-adomt-target"
    $c = [ordered]@{ "notes_v1.txt" = 0; "plain.txt" = 0; "long.txt" = 0 }
    foreach ($r in @($wi.relations | Where-Object rel -eq "AttachedFile")) { $c[$r.attributes.name] = 1 + [int]$c[$r.attributes.name] }
    $c
}
function Format-Counts($c) { if (-not $c) { "target not found" } else { ($c.Keys | ForEach-Object { "$_ x$($c[$_])" }) -join ", " } }
function Test-Once($c) { $c -and @($c.Values | Where-Object { $_ -ne 1 }).Count -eq 0 }
$r = @()
# The proof has already run the first migration; run on its own, the assert runs it.
if (-not (Find-E2ETargetItem $s.Tgt $s.Item)) {
    $a = Invoke-Run "first"
    $r += New-E2EResult "first run exits 0" ($a.Exit -eq 0) "exit $($a.Exit); $($a.Summary)"
}
$c1 = Get-Counts
$r += New-E2EResult "after the first run the target holds each attachment once" (Test-Once $c1) (Format-Counts $c1)
$b = Invoke-Run "rerun"
$c2 = Get-Counts
$missing = @($b.Log | Where-Object { $_ -match 'missing attachment' })
$r += New-E2EResult "re-run exits 0" ($b.Exit -eq 0) "exit $($b.Exit); $($b.Summary)"
$r += New-E2EResult "re-run reports no attachment missing" ($missing.Count -eq 0) $(if ($missing) { ($missing[0] -replace '^.*\| ', '') } else { "none" })
$r += New-E2EResult "after the re-run the target still holds each attachment once" (Test-Once $c2) (Format-Counts $c2)
Remove-Item $cfg -ErrorAction SilentlyContinue
exit (Write-E2EResults $r $OutFile)
