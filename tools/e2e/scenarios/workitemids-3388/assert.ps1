#Requires -Version 7.0
# workitemids-3388 assertions (#3388):
#  1. config.json (no WorkItemIDs) into Tgt: all four stories migrate, as before the change. The proof has already run
#     it; run on its own, the assert runs it.
#  2. not found: WorkItemIDs lists only an ID that is not in the source, into IdsTgt: the run exits non-zero and
#     IdsTgt stays empty.
#  3. happy path: WorkItemIDs lists A, B and the missing ID, into IdsTgt: exits 0, only A and B reach IdsTgt, the log
#     warns about the missing ID and reports a selection of 2.
# -BuildOutput runs another build (for example main's), as Invoke-MigrationE2E.ps1 takes it.
param([string]$OutFile, [string]$BuildOutput)
$ErrorActionPreference = "Stop"
Import-Module (Join-Path $PSScriptRoot "..\..\E2EAzDo.psm1") -Force
Import-Module (Join-Path $PSScriptRoot "..\..\E2ESeed.psm1") -Force
Import-Module (Join-Path $PSScriptRoot "..\..\E2EAssert.psm1") -Force
$s = Read-E2EState $PSScriptRoot
$to = "nkdagility-adomt-target"
$harness = Join-Path $PSScriptRoot "..\..\Invoke-MigrationE2E.ps1"
function Invoke-Run([string]$Name, [string]$Target, [int[]]$Ids) {
    $j = (Get-Content (Join-Path $PSScriptRoot "config.json") -Raw).Replace("amt3388-isrc", $s.Src).Replace("amt3388-itgt", $Target) | ConvertFrom-Json
    $j.MigrationTools.Processors[0].WorkItemIDs = @($Ids)
    $cfg = Join-Path ([IO.Path]::GetTempPath()) "amte2e-3388-$Target-$Name.json"
    $j | ConvertTo-Json -Depth 20 | Set-Content $cfg -Encoding utf8
    $dir = Join-Path ([IO.Path]::GetTempPath()) "amte2e-3388-$Target-$Name-$([Guid]::NewGuid().ToString('N').Substring(0, 8))"
    $build = if ($BuildOutput) { @("-BuildOutput", $BuildOutput) } else { @() }
    $out = @(pwsh -NoProfile -File $harness -Config $cfg -LogDirectory $dir -Item 3388 @build 2>&1 | ForEach-Object { "$_" })
    $code = $LASTEXITCODE
    Remove-Item $cfg -ErrorAction SilentlyContinue
    $log = (@(Get-ChildItem $dir -Recurse -File -Filter "migration*.log" | Get-Content) -join "`n")
    [pscustomobject]@{ Exit = $code; Summary = ($out | Where-Object { $_ -match 'Work items:' } | Select-Object -Last 1); Log = $log }
}
function Get-Titles([string]$Project) { @(Get-E2EAllWorkItems $Project -Org $to | ForEach-Object { $_.fields.'System.Title' } | Sort-Object) -join ", " }
$r = @()

if (@(Get-E2EAllWorkItems $s.Tgt -Org $to).Count -eq 0) {
    $base = Invoke-Run "baseline" $s.Tgt @()
    $r += New-E2EResult "without WorkItemIDs the run exits 0" ($base.Exit -eq 0) "exit $($base.Exit); $($base.Summary)"
}
$all = @(Get-E2EAllWorkItems $s.Tgt -Org $to)
$r += New-E2EResult "without WorkItemIDs all four stories migrate" ($all.Count -eq 4) "$($all.Count) in $($s.Tgt): $(Get-Titles $s.Tgt)"

$nf = Invoke-Run "notfound" $s.IdsTgt @($s.missing)
$nfItems = @(Get-E2EAllWorkItems $s.IdsTgt -Org $to)
$r += New-E2EResult "only a missing ID listed: the run exits non-zero" ($nf.Exit -ne 0) "exit $($nf.Exit); $($nf.Summary)"
$r += New-E2EResult "only a missing ID listed: nothing migrates" ($nfItems.Count -eq 0) "$($nfItems.Count) in $($s.IdsTgt): $(Get-Titles $s.IdsTgt)"
$r += New-E2EResult "only a missing ID listed: the log says none was returned" ($nf.Log -match "None of the work items listed in WorkItemIDs") ""

$ok = Invoke-Run "selected" $s.IdsTgt @($s.a, $s.b, $s.missing)
$r += New-E2EResult "A, B and a missing ID listed: the run exits 0" ($ok.Exit -eq 0) "exit $($ok.Exit); $($ok.Summary)"
foreach ($k in "a", "b") { $t = Find-E2ETargetItem -Project $s.IdsTgt -SourceId $s.$k -Org $to; $r += New-E2EResult "listed item $($s.$k) migrated" ($null -ne $t) "target $($t.id)" }
foreach ($k in "c", "d") { $t = Find-E2ETargetItem -Project $s.IdsTgt -SourceId $s.$k -Org $to; $r += New-E2EResult "unlisted item $($s.$k) not migrated" ($null -eq $t) "target $($t.id)" }
$sel = @(Get-E2EAllWorkItems $s.IdsTgt -Org $to)
$r += New-E2EResult "only the two listed stories are in the target" ($sel.Count -eq 2) "$($sel.Count) in $($s.IdsTgt): $(Get-Titles $s.IdsTgt)"
$r += New-E2EResult "missing ID $($s.missing) warned about" ($ok.Log -match "WorkItemIDs lists $($s.missing)") ""
$r += New-E2EResult "selection of 2 reported" ($ok.Log -match "narrows the query result to 2 work items") ""
exit (Write-E2EResults $r $OutFile)
