# Moves the current item to the next state in this repo's order, through the policy check.
# -From <state>: the state a workflow step expects the item to be leaving. If the item has already moved on past it (an
# agent step moved it), the step's move is done: say so and exit 0, rather than moving it again or failing (#230).
param([Parameter(Mandatory)][string]$Reason, [string]$To, [int]$Id, [string]$From)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$cfg = Get-WorkflowConfig
$id = if ($Id) { $Id } else { (Get-Content .specify/items/current.json -Raw | ConvertFrom-Json).number }
if ($From) {
    $item = & (Get-BoardAdapter $cfg).GetItem $id
    if ("$($item.state)" -ne $From) {
        $full = @($cfg.order); $fi = Get-StateIndex $full $From; $ci = Get-StateIndex $full "$($item.state)"
        if ($fi -ge 0 -and $ci -gt $fi) { "#$id is already past $From (now $($item.state)): nothing to move"; exit 0 }
        $pk = Get-ItemPackages '.' $id
        if ($pk.left -and "$($item.state)" -eq (Get-BuildState $cfg)) { "#$id stays in $($item.state): WP$($pk.current) of $($pk.total) is not its last work package. Build WP$($pk.current + 1) next"; exit 0 }
        Write-Error "#$id is in $($item.state), not $From; this step moves it only from $From."; exit 1
    }
}
if (-not $To) {
    $adapter = Get-BoardAdapter $cfg
    $item = & $adapter.GetItem $id
    $order = Get-ItemOrder $cfg $item
    # State names match whatever their case, so a board's "building" is the order's "Building".
    $i = Get-StateIndex $order $item.state
    if ($i -lt 0) {
        # A state the item's route skips (a Bug left in Validating): the next is the first state on its route that
        # comes after it in the full order.
        $full = @($cfg.order); $fi = Get-StateIndex $full $item.state
        $To = @($order | Where-Object { (Get-StateIndex $full $_) -gt $fi }) | Select-Object -First 1
        if ($fi -lt 0 -or -not $To) { Write-Error "#$id is in $($item.state), which has no next state on its route."; exit 1 }
    } else {
        if ($i -ge $order.Count - 1) { Write-Error "#$id is in $($item.state), which has no next state on its route."; exit 1 }
        $To = $order[$i + 1]
    }
}
& (Join-Path $PSScriptRoot 'move-state.ps1') -Id $id -To $To -Reason $Reason
exit $LASTEXITCODE