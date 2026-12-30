# Escrow: the operator tells a worker to get its work package merged with findings still open. Only the operator gives it,
# by typing 'escrow #<id>' in the worker's session. pr-ready.ps1 and merge.ps1 then pass with open findings, an unfinished
# hand check and part of the spec not built, listed under '## Leftovers' in the completion report. The build, the tests, CI,
# the end-to-end proof, and a blocker for lost data, security or privacy still hold it. It ends when the
# package has merged and the item has moved to In review.
#   escrow.ps1 -Id <n> -Words "<his words>"                                   puts the item in escrow; the words are the whole
#                                                                             of his latest turn and start 'escrow #<n>'
#   escrow.ps1 -Id <n> -Accept "<part of the blocker's line>" -Words "<his words>"   records that he accepts that one blocker,
#                                                                             in escrow or after two rounds of fixes
#   escrow.ps1 -Id <n>                                                        says whether the item is in escrow
[CmdletBinding()]
param([Parameter(Mandatory)][string]$Id, [string]$Words, [string]$Accept, [string]$Root = '.')
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$Id = $Id.TrimStart('#')
function Stop-Refused([string]$Why) { [Console]::Error.WriteLine("refused: $Why"); exit 1 }
$escrow = Get-ItemEscrow $Root $Id
if (-not $Words) {
    if ($Accept) { Stop-Refused "give the operator's words accepting it (-Words)" }
    if ($escrow) { "#$Id is in escrow since $($escrow['at']): '$($escrow['words'])'" } else { $end = Get-EscrowEnd $Root $Id; "#$Id is not in escrow$(if ($end) { ": it has ended, as $end" })" }
    exit 0
}
$Words = $Words.Trim()
# Only the item this checkout works on: escrow is typed in its own worker's session.
$cur = Join-Path $Root '.specify/items/current.json'
$mine = if (Test-Path $cur) { "$((Get-Content $cur -Raw | ConvertFrom-Json).number)" } else { '' }
if ($mine -ne $Id) { Stop-Refused "this worktree's item is $(if ($mine) { "#$mine" } else { 'not set' }), not #$Id" }
# His whole latest turn, so words taken from a longer message ('do not escrow #12') are never enough.
$said = Test-OperatorSaid $Root $Words -Latest
if ($null -eq $said) { Stop-Refused "no session transcript of this checkout was found, so the operator's words cannot be checked" }
if (-not $said) { Stop-Refused "'$Words' is not the whole of the operator's latest turn in this checkout; quote it exactly" }
if ($Accept) {
    $held = @('blind-review.md', "arch-review-$Id.md" | ForEach-Object { Join-Path $Root ".specify/reviews/$_" } | Where-Object { Test-Path $_ } | ForEach-Object { (Get-ReviewCount $_).marked })
    $hit = @($held | Where-Object { $_.Contains($Accept.Trim(), [StringComparison]::OrdinalIgnoreCase) } | Select-Object -Unique)
    if ($hit.Count -ne 1) { Stop-Refused "'$Accept' is in $($hit.Count) open blockers; name exactly one of: $($held -join ' | ')" }
    $kept = @((Get-StoredItem $Root $Id)['acceptedBlockers'] | Where-Object { $_ -and $_['line'] -ne $hit[0] })
    Set-StoredItemValue $Root $Id 'acceptedBlockers' @($kept + @{ line = $hit[0]; words = $Words; at = (Get-Date).ToUniversalTime().ToString('o') })
    "accepted by the operator for #${Id}: $($hit[0])"
    exit 0
}
if ($Words -notmatch "(?i)^escrow\s+#$Id\b") { Stop-Refused "his words do not start 'escrow #$Id': escrow is his to give, in those words" }
Set-StoredItemValue $Root $Id 'escrow' @{ words = $Words; wp = (Get-BuildPackage $Root $Id); at = (Get-Date).ToUniversalTime().ToString('o') }
"#$Id is in escrow: change only what a failing build, test, CI check or end-to-end proof needs, list what is left under '## Leftovers' in the completion report, and merge"
exit 0
