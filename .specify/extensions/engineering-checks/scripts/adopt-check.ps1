# Adoption step 7: every open item is in a valid state, any state over its WIP limit is listed, and the attention list is shown.
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$cfg = Get-WorkflowConfig
$ad = Get-BoardAdapter $cfg
$items = @(& $ad.GetItems)
$names = @($cfg.states | ForEach-Object { $_.name })
$bad = @($items | Where-Object { $_.state -notin $names -or ($_.ContainsKey('stateSet') -and -not $_.stateSet) })
$over = foreach ($s in $cfg.states) { $n = @($items | Where-Object state -eq $s.name).Count; if ($s.wipLimit -and $n -gt $s.wipLimit) { "$($s.name): $n of $($s.wipLimit)" } }
$report = Invoke-WorkflowManager -Config $cfg -Adapter $ad -WhatIf
New-Item -ItemType Directory -Force .specify/manager | Out-Null
Format-AttentionList $report | Set-Content .specify/manager/attention.md -Encoding utf8
Get-Content .specify/manager/attention.md
if ($bad) { "items in no valid state: $(($bad | ForEach-Object { "#$($_.id)" }) -join ', ')" }
# The adoption ignores WIP limits (Martin, 2026-11-30): items go to the state their evidence supports, and the board is
# then worked down until each limit is met. A state over its limit takes no new item until it is back within it.
if ($over) { "over their WIP limit after adoption, to be worked down (nothing new is pulled into them until they are within it): $($over -join '; ')" }
if ($bad) { exit 1 }
"every open item is in a valid state$(if (-not $over) { ' and within its WIP limit' })"
exit 0