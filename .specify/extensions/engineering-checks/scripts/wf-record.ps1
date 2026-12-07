# Records the operator's verdict at a Spec Kit gate, bound to what wf-present.ps1 showed him. Refuses when the shown
# file changed after it was presented, or when nothing was presented. -Close then moves the item to Closed.
# The verdict reaches the run only through `specify workflow resume <run> -i <gate>_verdict=<choice>`, run by the operator.
param([Parameter(Mandatory)]$Id, [Parameter(Mandatory)][ValidateSet('names', 'accept')][string]$Gate,
    [Parameter(Mandatory)][string]$Verdict, [switch]$Close, [string]$Root = '.')
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$Id = "$Id".TrimStart('#')
$what = if ($Gate -eq 'accept') { 'result' } else { 'names' }
$shown = Get-StoredGate $Root $Id $what
if (-not $shown) { Write-Error "#$Id has no presented $what, so the verdict cannot be bound to what the operator saw."; exit 1 }
$file = Join-Path $Root $shown['path']
if (-not (Test-Path $file) -or -not (Test-TextHash $file "$($shown['sha256'])")) { Write-Error "#$Id's $what changed after it was presented; present it again before a verdict."; exit 1 }
Set-StoredGate $Root $Id $what @{ verdict = $Verdict; at = (Get-Date).ToUniversalTime().ToString('o') }
"#$Id`: $Gate $Verdict, bound to sha256 $($shown['sha256'])"
if ($Close) {
    & pwsh -NoProfile -File (Join-Path $PSScriptRoot 'advance.ps1') -Id $Id -To Closed -Reason "accepted by the operator at the workflow gate"
    exit $LASTEXITCODE
}
exit 0
