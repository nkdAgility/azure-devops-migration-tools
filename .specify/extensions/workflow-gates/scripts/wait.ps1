# Records why an item waits, so no agent waits silently: one line in board state that staffing, the stop hooks and
# the manager read. A wait clears itself once its condition is gone (the item moves on, the operator's approval is
# recorded, the state frees a slot, CI finishes); the worker clears it when it resumes.
#   pwsh .specify/extensions/workflow-gates/scripts/wait.ps1 -Id <n> -On <operator|ci|merge-queue|manager|architect|designer|slot|self|review> -What "<one line>"
#   pwsh .specify/extensions/workflow-gates/scripts/wait.ps1 -Id <n> -On date -Until <yyyy-mm-dd> -What "<one line>"
#   pwsh .specify/extensions/workflow-gates/scripts/wait.ps1 -Id <n> -Clear
# -On date: the item waits until a day (a second count, a trial's end). On that day the wait clears, and the manager's
# next run staffs the item again.
# -On self: the worker's own background run (a workflow run, a long test run, a subagent review); it clears when the item
# moves on or the worker clears it on resuming (#200).
# The wait is true about who is working: self and review are refused while nothing the worker started is running, and self,
# review and manager when the architect or the designer has the work. operator is refused until something has been put to
# them since they last spoke, unless the item already has a wait on them recorded.
# An item never waits for another item, whichever kind of wait it is called; only its own parent or sub-issue (item #m).
# Prints the line to end the turn with: "waiting on <who>: <what>".
param([int]$Id, [string]$On, [string]$What, [string]$Until, [switch]$Clear, [string]$Root = '.')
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
if ($On -notin 'operator', 'ci', 'merge-queue', 'manager', 'architect', 'designer', 'slot', 'self', 'review', 'date' -and $On -notmatch '^item\s*#?\d+$') { Write-Error "-On is one of operator, ci, merge-queue, manager, architect, designer, slot, self, review or date; '$On' is none of them"; exit 1 }
if ($On -eq 'date') {
    $d = [datetime]::MinValue
    if (-not [datetime]::TryParseExact("$Until", 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture, 'None', [ref]$d)) { Write-Error 'a dated wait names its day: -Until yyyy-mm-dd'; exit 1 }
    if ($d.Date -le (Get-Date).Date) { Write-Error "-Until $Until is not after today; nothing was recorded"; exit 1 }
} elseif ($Until) { Write-Error '-Until goes only with -On date'; exit 1 }
# A wait on the operator at a gate is never a question or a list of choices (#397); a DECISION (no run paused at a
# gate) keeps its options.
if ($On -eq 'operator' -and (Test-AtGate $Root)) {
    $gateWhy = Get-GateTextProblem $What
    if ($gateWhy) { Write-Error "nothing was recorded: at a gate, $gateWhy. Say what is being approved, in one line with no question and no choices."; exit 1 }
}
$standing = if ($On -eq 'operator') { & (Get-Module Workflow) { param($r, $i) $script:StoreRoot = $r; $w = Get-StoredWait $i; $w -and "$($w['on'])" -eq 'operator' } $full $Id } else { $false }
if (-not $standing -and ($untrue = Get-FalseWait $On $What $Root)) { Write-Error "nothing was recorded: $untrue"; exit 1 }
$cfg = Get-WorkflowConfig -Root $Root
$tied = Get-OtherItemWait $cfg (Get-BoardAdapter $cfg $Root) $Id $On $What
if ($tied) { Write-Error "nothing was recorded: $tied."; exit 1 }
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
& (Get-Module Workflow) { param($r, $i, $o, $w, $s, $u) $script:StoreRoot = $r; Set-StoredWait $i $o $w $s $u } $full $Id $On $What.Trim() $state $Until
if ($note) { [Console]::Error.WriteLine("#$Id$note") }
Format-Wait @{ on = $On; what = $What.Trim(); until = $Until }
# Nothing in the harness wakes a worker when CI finishes, a pull request merges, a slot frees or another item closes
# (#332): for those, the worker starts wake.ps1 in the background before ending its turn.
if ($On -in 'ci', 'merge-queue', 'slot' -or $On -match '^item') {
    [Console]::Error.WriteLine("Before ending your turn, start in the background (run_in_background): pwsh .specify/extensions/workflow-gates/scripts/wake.ps1 -Id $Id ; you are woken when it exits.")
}
exit 0
