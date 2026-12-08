# Records the operator's verdict at a Spec Kit gate, bound to what wf-present.ps1 showed him. Refuses when the shown
# file changed after it was presented, or when nothing was presented. -Close then moves the item to Closed.
# The verdict must also be his own words in a session of this checkout, "<verdict> #<id>" (typed or a card answer), so an
# agent passing the verdict to the run cannot stand in for him. The item record must be unchanged since it was shown.
param([Parameter(Mandatory)]$Id, [Parameter(Mandatory)][ValidateSet('wp', 'names', 'accept')][string]$Gate,
    [Parameter(Mandatory)][string]$Verdict, [switch]$Close, [string]$Root = '.')
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$Id = "$Id".TrimStart('#')
$what = switch ($Gate) { 'accept' { 'result' } 'wp' { 'wp' } default { 'names' } }
$shown = Get-StoredGate $Root $Id $what
if (-not $shown) { Write-Error "#$Id has no presented $what, so the verdict cannot be bound to what the operator saw."; exit 1 }
$file = Join-Path $Root $shown['path']
if (-not (Test-Path $file) -or -not (Test-TextHash $file "$($shown['sha256'])")) { Write-Error "#$Id's $what changed after it was presented; present it again before a verdict."; exit 1 }
if ($shown['recordSha256'] -and -not (Test-TextHash (Join-Path $Root $shown['record']) "$($shown['recordSha256'])")) { Write-Error "#$Id's item record changed after the $what was presented; present it again before a verdict."; exit 1 }
if (-not (Test-OperatorSaid $Root "$Verdict #$Id")) { Write-Error "the operator has not said '$Verdict #$Id' in a session of this checkout; the verdict is not recorded."; exit 1 }
Set-StoredGate $Root $Id $what @{ verdict = $Verdict; at = (Get-Date).ToUniversalTime().ToString('o') }
"#$Id`: $Gate $Verdict, bound to sha256 $($shown['sha256'])"
if ($Close) {
    & pwsh -NoProfile -File (Join-Path $PSScriptRoot 'advance.ps1') -Id $Id -To Closed -Reason "accepted by the operator at the workflow gate"
    exit $LASTEXITCODE
}
exit 0
