# The deviations from the approved design and docs. A worker builds to them, and deviates only for a technical reason.
#   deviation.ps1 -Add -From design|docs -Was "<what is approved>" -Now "<what was built>" -Reason "<the technical reason>"
#                                                       the worker records one and carries on; nothing waits for it
#   deviation.ps1 [-Id <item>]                          lists them, for all of the work: the parent's when the item has one
#   deviation.ps1 -Approve 1,2 -As designer|architect -Id <item>
#   deviation.ps1 -Reject 3 -Why "<why>" -As designer|architect -Id <item>
#                                                       the designer's or the architect's answer, once all of the work is
#                                                       finished (the guard checks which chat gives it). The worker changes
#                                                       the code of a rejected one, and it is then approved the same way.
[CmdletBinding()]
param([switch]$Add, [ValidateSet('design', 'docs')][string]$From, [string]$Was, [string]$Now, [string]$Reason,
    [int[]]$Approve = @(), [int[]]$Reject = @(), [string]$Why, [ValidateSet('designer', 'architect')][string]$As, $Id)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
function Stop-Refused([string]$Text) { [Console]::Error.WriteLine("refused: $Text"); exit 1 }
$cfg = Get-WorkflowConfig -Root '.'; $ad = Get-BoardAdapter $cfg '.'
$item = "$(if ($Id) { $Id } else { Get-CurrentItemId '.' })".TrimStart('#')
if (-not $item) { Stop-Refused 'name the item: -Id <item>' }
$work = Get-WholeWorkId $ad $item
$all = @(Get-Deviations '.' $work)
$at = (Get-Date).ToUniversalTime().ToString('o')
if ($Add) {
    foreach ($p in 'From', 'Was', 'Now', 'Reason') { if (-not "$((Get-Variable $p).Value)".Trim()) { Stop-Refused "say -From, -Was, -Now and -Reason (-$p is missing)" } }
    $owner = if ($From -eq 'design') { 'designer' } else { 'architect' }
    if ($cfg[$owner] -eq $false) { Stop-Refused "this repo has no $owner to approve it: ask the operator" }
    $n = 1 + [int]($all | ForEach-Object { [int]$_['n'] } | Measure-Object -Maximum).Maximum
    Set-StoredItemValue '.' $work 'deviations' @($all + @{ n = $n; owner = $owner; item = $item; was = $Was.Trim(); now = $Now.Trim(); reason = $Reason.Trim(); at = $at })
    "deviation $n of #$work recorded: carry on. The $owner approves it when all of the work is finished"; exit 0
}
if ($Approve.Count -or $Reject.Count) {
    if (-not $As) { Stop-Refused 'say whose answer this is: -As designer or -As architect' }
    if ($Reject.Count -and -not "$Why".Trim()) { Stop-Refused 'say why: -Why "<why>"' }
    $both = @($Approve | Where-Object { $_ -in $Reject }); if ($both.Count) { Stop-Refused "$($both -join ', ') is both approved and rejected" }
    foreach ($n in $Approve + $Reject) {
        $d = $all | Where-Object { [int]$_['n'] -eq $n } | Select-Object -First 1
        if (-not $d) { Stop-Refused "#$work has no deviation $n" }
        if ($d['owner'] -ne $As) { Stop-Refused "deviation $n is the $($d['owner'])'s to answer" }
    }
    if ($left = Get-UnfinishedWork $cfg $ad $work) { Stop-Refused "all of the work is not finished yet ($left). The deviations are answered once, at the end" }
    foreach ($d in $all) {
        if ([int]$d['n'] -in $Approve) { $d['decided'] = 'approved'; $d['decidedAt'] = $at; $d.Remove('why') }
        elseif ([int]$d['n'] -in $Reject) { $d['decided'] = 'rejected'; $d['decidedAt'] = $at; $d['why'] = $Why.Trim() }
    }
    Set-StoredItemValue '.' $work 'deviations' $all
    "#${work}: $(if ($Approve.Count) { "approved $($Approve -join ', ')" })$(if ($Approve.Count -and $Reject.Count) { '; ' })$(if ($Reject.Count) { "rejected $($Reject -join ', '): tell the worker to change the code, then approve it here once it matches" })"; exit 0
}
if (-not $all.Count) { "#$work has no deviations from the approved design and docs"; exit 0 }
"Deviations from the approved design and docs in #${work}:"
foreach ($d in $all) {
    ''; "$($d['n']). For the $($d['owner']): $(if ($d['decided']) { $d['decided'] } else { 'waiting' })$(if ($d['why']) { " ($($d['why']))" })"
    "   Approved: $($d['was'])"; "   Built: $($d['now'])"; "   Technical reason: $($d['reason'])"
}
''; "The designer or the architect answers with: deviation.ps1 -Id $work -Approve <numbers> -As designer|architect, or -Reject <number> -Why ""<why>"""
exit 0
