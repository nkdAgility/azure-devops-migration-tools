# The worker's one next step for its item, read from the board, the item's evidence and its recorded wait. Changes
# nothing. Run it at the start of every turn and do the step it prints.
#   pwsh .specify/extensions/engineering-checks/scripts/next.ps1 [-Id <n>] [-Json]
# Prints one line: the step, "waiting on <who>: <what>" (a recorded wait stands: say it and end the turn), or
# "nothing to do: ..." (the item is finished).
param([int]$Id, [string]$Root = '.', [switch]$Json)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
if (-not $Id) {
    $cur = Join-Path $Root '.specify/items/current.json'
    if (Test-Path $cur) { $Id = [int](Get-Content $cur -Raw | ConvertFrom-Json).number }
}
if (-not $Id) { Write-Error 'no item: this checkout has no .specify/items/current.json; name it with -Id <n>'; exit 1 }
$cfg = Get-WorkflowConfig -Root $Root
$ad = Get-BoardAdapter $cfg $Root
$item = & $ad.GetItem $Id
if (-not $item) { Write-Error "#$Id is not an item on the board"; exit 1 }
$full = (Resolve-Path $Root).Path
$n = & (Get-Module Workflow) { param($c, $i, $a, $r) $script:StoreRoot = $r; Get-NextStep $c $i $a $r } $cfg $item $ad $full
if ($Json) { [ordered]@{ id = $Id; state = $item.state; kind = $n.kind; text = $n.text } | ConvertTo-Json -Compress } else { $n.text }
exit 0
