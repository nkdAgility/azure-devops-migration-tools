# Records why an item waits, so no agent waits silently: one line in board state that staffing, the stop hooks and
# the manager read. A wait clears itself once its condition is gone (the item moves on, the operator's approval is
# recorded, the state frees a slot, CI finishes, the other item closes); the worker clears it when it resumes.
#   pwsh .specify/extensions/workflow-gates/scripts/wait.ps1 -Id <n> -On <operator|ci|merge-queue|manager|slot|self|review|item #m> -What "<one line>"
#   pwsh .specify/extensions/workflow-gates/scripts/wait.ps1 -Id <n> -Clear
# -On self: the worker's own background run (a workflow run, a long test run, a subagent review); it clears when the item
# moves on or the worker clears it on resuming (#200).
# Prints the line to end the turn with: "waiting on <who>: <what>".
param([int]$Id, [string]$On, [string]$What, [switch]$Clear, [string]$Root = '.')
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
if (-not $Id) {
    $cur = Join-Path $Root '.specify/items/current.json'
    if (Test-Path $cur) { $Id = [int](Get-Content $cur -Raw | ConvertFrom-Json).number }
}
if (-not $Id) { Write-Error 'name the item: wait.ps1 -Id <n>'; exit 1 }
$full = (Resolve-Path $Root).Path
if ($Clear) {
    & (Get-Module Workflow) { param($r, $i) $script:StoreRoot = $r; Clear-StoredWait $i } $full $Id
    "#$Id no longer waits"
    exit 0
}
if (-not $On -or -not "$What".Trim()) { Write-Error 'say who the item waits on and what for: wait.ps1 -Id <n> -On <who> -What "<one line>"'; exit 1 }
if ($On -notin 'operator', 'ci', 'merge-queue', 'manager', 'slot', 'self', 'review' -and $On -notmatch '^item\s*#?\d+$') { Write-Error "-On is one of operator, ci, merge-queue, manager, slot, self, review, or 'item #<n>'; '$On' is none of them"; exit 1 }
# A wait on the operator at a gate is never a question or a list of choices (#397); a DECISION (no run paused at a
# gate) keeps its options.
if ($On -eq 'operator' -and (Test-AtGate $Root)) {
    $gateWhy = Get-GateTextProblem $What
    if ($gateWhy) { Write-Error "nothing was recorded: at a gate, $gateWhy. Say what is being approved, in one line with no question and no choices."; exit 1 }
}
$cfg = Get-WorkflowConfig -Root $Root
# When the board cannot be read (a rate limit), the wait is recorded against the state last recorded for the item, and
# says so, rather than failing or naming a state it did not read (#252).
$state = $null; $note = ''; $read = $false
try { $item = & (Get-BoardAdapter $cfg $Root).GetItem $Id; $read = $true } catch { $err = $_ }
if ($read) {
    if (-not $item) { Write-Error "#$Id is not an item on the board"; exit 1 }
    $state = "$($item.state)"
} else {
    $state = & (Get-Module Workflow) {
        param($r, $i) $script:StoreRoot = $r; $s = Read-BoardState; $k = "$i"
        if (-not $s.ContainsKey($k)) { return $null }
        $last = @(@($s[$k]['moves']) | Where-Object { $_ }) | Select-Object -Last 1
        if ($last) { "$($last['to'])" } elseif ($s[$k]['wait']) { "$($s[$k]['wait']['state'])" } else { $null }
    } $full $Id
    if (-not $state) { Write-Error "the board could not be read ($err) and no state is recorded for #$Id; nothing was recorded. Try again."; exit 1 }
    $note = " (board unreadable: recorded against its last recorded state, $state)"
}
& (Get-Module Workflow) { param($r, $i, $o, $w, $s) $script:StoreRoot = $r; Set-StoredWait $i $o $w $s } $full $Id $On $What.Trim() $state
if ($note) { [Console]::Error.WriteLine("#$Id$note") }
Format-Wait @{ on = $On; what = $What.Trim() }
# Nothing in the harness wakes a worker when CI finishes, a pull request merges, a slot frees or another item closes
# (#332): for those, the worker starts wake.ps1 in the background before ending its turn.
if ($On -in 'ci', 'merge-queue', 'slot' -or $On -match '^item') {
    [Console]::Error.WriteLine("Before ending your turn, start in the background (run_in_background): pwsh .specify/extensions/workflow-gates/scripts/wake.ps1 -Id $Id ; you are woken when it exits.")
}
exit 0
