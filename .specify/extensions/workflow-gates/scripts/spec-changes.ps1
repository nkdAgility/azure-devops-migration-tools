# The small changes made to the approved spec while building (spec-fix.ps1 -Small), shown to the operator together and
# approved once, before the item goes to In review. Nothing merges until they are.
#   spec-changes.ps1                                    prints the list to show the operator, as it is
#   spec-changes.ps1 -Words "<their words>"             records their approval of every change shown
#   spec-changes.ps1 -Words "<their words>" -Reject 2   the same, but change 2 is rejected: it is put back (spec-fix.ps1 -PutsBack 2)
param([string]$Words, [int[]]$Reject = @())
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$id = Get-CurrentItemId '.'
$wait = @(Get-SmallSpecChanges '.' $id | Where-Object { -not $_['decided'] })
$numbers = @($wait | ForEach-Object { [int]$_['n'] })
if (-not $wait.Count) { "#$id has no small change waiting for the operator"; exit 0 }
if (-not $Words) {
    "Changes to #$id's spec since it was approved:"
    foreach ($c in $wait) { ''; "$($c['n']). Approved: $($c['was'])"; "   Built: $($c['now'])"; "   Why: $($c['reason'])" }
    $other = @((Get-StoredSpec '.' $id).approval['fixes'] | Where-Object { $_ -and -not $_['small'] })
    if ($other.Count) { ''; 'Also changed, with nothing different for people:'; $other | ForEach-Object { "- $($_['reason'])" } }
    Set-SmallSpecChangesShown '.' $id $numbers
    exit 0
}
$board = & (Get-Module Workflow) { param($i) (Get-StoredItem '.' $i)['specChangesShown'] } $id
$unseen = @($numbers | Where-Object { -not $board -or $_ -notin @($board['numbers'] | ForEach-Object { [int]$_ }) })
if ($unseen.Count) { Write-Error "The operator has not been shown change(s) $($unseen -join ', '): show them the list (spec-changes.ps1 with no switches), then record their answer. Nothing was recorded."; exit 1 }
$bad = @($Reject | Where-Object { $_ -notin $numbers })
if ($bad.Count) { Write-Error "$($bad -join ', ') is not a change waiting for the operator ($($numbers -join ', '))."; exit 1 }
$w = $Words.Trim()
# Their own words, typed after they were shown the list. A short fixed answer is their first reply to it, or the last thing they said.
$fixed = Test-IsFixedApprovalPhrase $w
$said = Test-OperatorSaid '.' $w -Latest:$fixed -First:$fixed -Since $board['at']
if ($null -eq $said) { Write-Error 'No session transcript of this checkout was found, so the operator''s words cannot be checked; nothing was recorded.'; exit 1 }
if (-not $said) { Write-Error "'$w' is not in anything the operator typed in this checkout's sessions since they were shown the list; quote their words exactly. Nothing was recorded."; exit 1 }
Set-SmallSpecChangesDecided '.' $id $w $Reject
$ok = @($numbers | Where-Object { $_ -notin $Reject })
"#${id}: approved $(if ($ok) { $ok -join ', ' } else { 'none' })$(if ($Reject) { "; rejected $($Reject -join ', '): put each back in the spec and the code, then run spec-fix.ps1 -PutsBack <number>" })"
exit 0
