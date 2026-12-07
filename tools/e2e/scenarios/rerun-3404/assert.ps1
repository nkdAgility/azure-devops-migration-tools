#Requires -Version 7.0
# rerun-3404 assertions (#3404): migrates the seeded stories unless the proof already has, then:
#  1. every target story is Resolved, the State the FieldValueMap gives;
#  2. an unchanged re-run exits 0 and fails nothing;
#  3. after one target story is set to Closed, a State no map gives, a re-run exits non-zero and names its State.
# -BuildOutput runs another build (for example main's), as Invoke-MigrationE2E.ps1 takes it.
param([string]$OutFile, [string]$BuildOutput)
$ErrorActionPreference = "Stop"
Import-Module (Join-Path $PSScriptRoot "..\..\E2EAzDo.psm1") -Force
Import-Module (Join-Path $PSScriptRoot "..\..\E2ESeed.psm1") -Force
Import-Module (Join-Path $PSScriptRoot "..\..\E2EAssert.psm1") -Force
$s = Read-E2EState $PSScriptRoot
$cfg = Join-Path ([IO.Path]::GetTempPath()) "amte2e-3404-$($s.Tgt).json"
(Get-Content (Join-Path $PSScriptRoot "config.json") -Raw).Replace("amte2e-3404-src", $s.Src).Replace("amte2e-3404-tgt", $s.Tgt) | Set-Content $cfg -Encoding utf8
$harness = Join-Path $PSScriptRoot "..\..\Invoke-MigrationE2E.ps1"
function Invoke-Run([string]$Name) {
    $dir = Join-Path ([IO.Path]::GetTempPath()) "amte2e-3404-$($s.Tgt)-$Name"
    $build = if ($BuildOutput) { @("-BuildOutput", $BuildOutput) } else { @() }
    $out = @(pwsh -NoProfile -File $harness -Config $cfg -LogDirectory $dir -Item 3404 @build 2>&1 | ForEach-Object { "$_" })
    $code = $LASTEXITCODE
    $log = @(Get-ChildItem $dir -Recurse -File -Filter *.log | Get-Content)
    [pscustomobject]@{ Exit = $code; Summary = ($out | Where-Object { $_ -match 'Work items:' } | Select-Object -Last 1); Log = $log }
}
function Get-Targets { @($s.Items | ForEach-Object { Find-E2ETargetItem $s.Tgt $_ } | Where-Object { $_ }) }
Set-E2EOrg "nkdagility-adomt-target"
$r = @()
# The proof has already run the first migration; run on its own, the assert runs it.
if ((Get-Targets).Count -eq 0) {
    $a = Invoke-Run "first"
    $r += New-E2EResult "first run exits 0" ($a.Exit -eq 0) "exit $($a.Exit); $($a.Summary)"
}
$t = Get-Targets
$states = @($t | ForEach-Object { (Invoke-E2ERest "_apis/wit/workitems/$($_.id)?fields=System.State" -Org "nkdagility-adomt-target").fields.'System.State' })
$r += New-E2EResult "every target story is Resolved" ($t.Count -eq $s.Items.Count -and @($states | Where-Object { $_ -ne 'Resolved' }).Count -eq 0) ($states -join ", ")
$b = Invoke-Run "rerun"
$r += New-E2EResult "unchanged re-run exits 0 and fails nothing" ($b.Exit -eq 0 -and $b.Summary -match ' 0 failed') "exit $($b.Exit); $($b.Summary)"
$null = Set-E2EWorkItem -Id $t[0].id -Fields ([ordered]@{ "System.State" = "Closed" }) -Org "nkdagility-adomt-target"
$c = Invoke-Run "broken"
$named = @($c.Log | Where-Object { $_ -match "State is 'Closed' but source revision \d+ is 'Active' \(mapped 'Resolved'\)" })
$r += New-E2EResult "re-run after a wrong State exits non-zero and names it" ($c.Exit -ne 0 -and $named.Count -gt 0) "exit $($c.Exit); $($c.Summary)"
Remove-Item $cfg -ErrorAction SilentlyContinue
exit (Write-E2EResults $r $OutFile)
