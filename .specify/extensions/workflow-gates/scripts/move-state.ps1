# The only way an item's state changes. Checks the policy to leave its current state, then moves it and records why.
# Usage: move-state.ps1 -Id 123 -To "Specified" -Reason "spec written and challenged"
# Bringing a removed item back (#196, the manager's move): -To Approved -Reason "<why>" -OperatorWords "<his words>"
# Exits 0 when moved (or already there), 1 when the policy refuses the move, and prints what failed.
param([Parameter(Mandatory)]$Id, [Parameter(Mandatory)][string]$To, [Parameter(Mandatory)][string]$Reason, [string]$Root = '.', [switch]$WhatIf, [switch]$RunScripts, [string]$OperatorWords)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$cfg = Get-WorkflowConfig -Root $Root
# A worker's checkout names its item in .specify/items/current.json: a worker moves only that item and its sub-issues,
# and never moves an item out of Proposed (that is the approval, the manager's move on the operator's word). The manager has none.
$cur = Join-Path $Root '.specify/items/current.json'
if (Test-Path $cur) {
    $mine = "$((Get-Content $cur -Raw | ConvertFrom-Json).number)"
    $target = "$Id".TrimStart('#')
    if ($mine) {
        $item = try { & (Get-BoardAdapter $cfg $Root).GetItem $target } catch { $null }
        $ofMine = $item -is [System.Collections.IDictionary] -and $item.Contains('parent') -and "$($item['parent'])" -eq $mine
        # A worker given several items holds them all: any item the board state assigns to the same worker, or to this
        # worktree, is its own, as much as the one current.json names.
        $held = & (Get-Module Workflow) {
            param($a, $b, $wt) $script:StoreRoot = $wt
            $wa = Get-StoredWkr $a; $wb = Get-StoredWkr $b; $ta = Get-StoredWorktree $a
            ($wa -and $wa -eq $wb) -or ($ta -and ([IO.Path]::GetFullPath($ta).TrimEnd('\', '/') -eq [IO.Path]::GetFullPath($wt).TrimEnd('\', '/')))
        } $target $mine (Resolve-Path $Root).Path
        if ($target -ne $mine -and -not $ofMine -and -not $held) { "refused: #$target is not assigned to this worker (this worktree's current item is #$mine, and the board state gives #$target to another worker or to none). The worker #$target is assigned to moves it"; exit 1 }
        # Reopening an item (-OperatorWords, back to the build state) is the manager's, on the operator's word; never a worker's.
        if ($OperatorWords) { "refused: an item goes back with the operator's words only by the manager's move"; exit 1 }
        # A back move (workflow.json backMoves) is the manager's, on the operator's word; never a worker's.
        if ($item -and ($cfg.backMoves | Where-Object { $_.from -eq $item.state -and $_.to -eq $To })) { "refused: $($item.state) -> $To is a back move; only the manager makes it, on the operator's word"; exit 1 }
        if ($item -and $item.state -eq (Get-CategoryState $cfg 'Removed')) { "refused: #$target is in $($item.state); only the manager brings it back, on the operator's word"; exit 1 }
        if ($item -and $item.state -eq (Get-CategoryState $cfg 'Proposed')) { "refused: #$target is in $($item.state); only the manager moves an item out of it, on the operator's word"; exit 1 }
    }
}
# An issue on a board that has types (GitHub) must have one: the type decides its route (a repo's typeSkips can skip states for a type).
$it = try { & (Get-BoardAdapter $cfg $Root).GetItem "$Id".TrimStart('#') } catch { $null }
if ($it -is [System.Collections.IDictionary] -and $it.Contains('stateSet') -and -not $it['type']) { "refused: #$("$Id".TrimStart('#')) has no type; set it (Product Backlog Item, Bug or Feedback) first"; exit 1 }
$r = Move-WorkItem -Config $cfg -Id $Id -To $To -Reason $Reason -Root $Root -WhatIf:$WhatIf -RunScripts:$RunScripts -OperatorWords $OperatorWords
# A -WhatIf skips the policy's scripts (a full live proof) unless -RunScripts: say which were not run.
if ($r.ok -and @($r.skipped).Count) { "not run under -WhatIf (add -RunScripts to run them):"; $r.skipped | ForEach-Object { "  - $_" } }
if ($r.ok -and $r.children) { $c = $r.children; "items of #$($Id): $(@($c.moved).Count) moved by inheritance, $(@($c.held).Count) held"; @($c.moved) + @($c.held | ForEach-Object { "held $_" }) | ForEach-Object { "  - $_" } }
if ($r.ok) { if ($r.moved) { "moved #$Id $($r.from) -> $($r.to) ($($r.shift))" } else { "#$Id $($r.message ?? "can move $($r.from) -> $($r.to)")" }; exit 0 }
"refused: #$Id cannot move $($r.from) -> $($r.to):"; $r.failures | ForEach-Object { "  - $_" }
# A full state is a wait, never a silent stop (#187): say so, and record it so no one takes the item for idle.
if (@($r.failures | Where-Object { $_ -match ' is full \(' }).Count) { "Record the wait and say it: wait.ps1 -Id $("$Id".TrimStart('#')) -On slot -What ""$($r.to) full""" }
exit 1
