# Items never move back. A stuck item keeps its state and is tagged `blocked` plus one tag saying why, so the
# manager and the worker know what needs doing:
#   spec-reconcile-required  the agreed spec cannot be met as written; the worker revises it for the operator's approval
#   more-information-needed  waiting for an answer the worker cannot find itself
# -Clear removes `blocked` and the reason tag once the cause is settled; with no -Why it removes every reason.
#   set-blocked.ps1 -Why spec-reconcile-required [-Id 123]
#   set-blocked.ps1 -Why spec-reconcile-required -Holds "src/Seating/**,src/a.cs"   only this product code is locked; the
#                                                                                   rest of the work carries on
#   set-blocked.ps1 -Clear [-Why spec-reconcile-required] [-Id 123]
param([ValidateSet('spec-reconcile-required', 'more-information-needed')][string]$Why, [switch]$Clear, [int]$Id, [string[]]$Holds)
if (-not $Why -and -not $Clear) { Write-Error "Say why it is blocked: -Why spec-reconcile-required or -Why more-information-needed."; exit 1 }
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$cfg = Get-WorkflowConfig
$ad = Get-BoardAdapter $cfg
if (-not $Id) { $Id = (Get-Content .specify/items/current.json -Raw | ConvertFrom-Json).number }
$item = & $ad.GetItem $Id
if (-not $item) { Write-Error "Item $Id not found."; exit 1 }
$targets = if ($Why) { @($Why) } else { @($cfg.blockedReasons | Where-Object { $item.tags -contains $_ }) }
foreach ($t in $targets) { & $ad.SetTag $item $t (-not $Clear) }
if (-not $Why) { $Why = if ($targets) { $targets -join ', ' } else { 'nothing' } }
$item = & $ad.GetItem $Id
$reasons = @($cfg.blockedReasons | Where-Object { $item.tags -contains $_ })
# The product code held (guard.ps1). Tagged with none named, all of it is; the last reason cleared, none is.
$held = @($Holds | ForEach-Object { "$_" -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
if (-not $Clear) { Set-StoredItemValue '.' $Id 'holds' $(if ($held.Count) { , $held } else { $null }) } elseif (-not $reasons.Count) { Set-StoredItemValue '.' $Id 'holds' $null }
# `blocked` stays while any reason remains.
& $ad.SetTag $item $cfg.tags.blocked ([bool]$reasons.Count)
if ($Clear) { "#${Id}: $Why cleared$(if ($reasons.Count) { "; still blocked: $($reasons -join ', ')" } else { '; no longer blocked' })" }
else { "#${Id}: blocked ($Why); it keeps its state, $($item.state)$(if ($held.Count) { "; held until it is cleared: $($held -join ", "); the rest of the work carries on" })" }
exit 0
