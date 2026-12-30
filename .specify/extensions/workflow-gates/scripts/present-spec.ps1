# Records the version of a spec the operator is being shown, so spec-agreed.ps1 can bind his approval to it.
# For an item whose spec is not spec.md (a bug's item.md, say), where spec-to-item.ps1 does not apply.
# A spec already presented and unchanged is not presented again, so an approval he has given still stands.
param([Parameter(Mandatory)][string]$Path, [int]$Id)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
if (-not $Id) { $Id = (Get-Content .specify/items/current.json -Raw | ConvertFrom-Json).number }
if (-not (Test-Path $Path)) { Write-Error "$Path does not exist."; exit 1 }
$full = (Resolve-Path $Path).Path
$rel = [IO.Path]::GetRelativePath((Get-Location), $full).Replace('\', '/')
$st = Get-StoredSpec '.' $Id
# A spec changed after an approval is presented again (#272): the new presentation means the recorded approval no longer
# stands, and spec-agreed.ps1 needs the operator's approval of this version. Unchanged, the approval stands.
if ($st -and $st.approval -and (Test-TextHash $full "$($st.approval['sha256'])")) { "#$Id`: $rel is the version already approved; the approval stands."; exit 0 }
$reapprove = [bool]($st -and $st.approval)
if ($st -and $st.presented -and (Test-TextHash $full "$($st.presented['sha256'])")) { "#$Id`: $rel is already presented, unchanged."; exit 0 }
# One spec for a parent and every item under it.
$pcfg = Get-WorkflowConfig -Root '.'
$one = Get-OneSpecProblem $pcfg (Get-BoardAdapter $pcfg '.') $Id (Get-Content $full -Raw)
if ($one) { Write-Error "#$Id's spec was not presented: $one."; exit 1 }
# Text shown at a gate is never a question or a list of choices (#397).
$gateWhy = Get-GateTextProblem (Get-Content $full -Raw)
if ($gateWhy) { Write-Error "#$Id's spec was not presented: $gateWhy. A gate states what is approved: settle the question or the choice in the spec, then present it."; exit 1 }
# Approvals are never written into the spec or the item record (Hub #563).
foreach ($doc in @($full, (Get-ItemRecordPath '.' $Id)) | Where-Object { $_ -and (Test-Path $_) } | Select-Object -Unique) {
    $apWhy = & (Get-Module Workflow) { param($t) Get-ApprovalLineProblem $t } (Get-Content $doc -Raw)
    if ($apWhy) { Write-Error "#$Id's spec was not presented: $([IO.Path]::GetFileName($doc)) $apWhy."; exit 1 }
}
# Never shown a spec his approval cannot be recorded for (#3427): every check spec-agreed.ps1 and the moves after it
# make, other than the approval itself, passes first.
$ready = & pwsh -NoProfile -File (Join-Path $PSScriptRoot 'wf-check.ps1') -Id $Id -Check spec -SpecPath $full 2>&1 | Out-String
$res = try { ($ready.Trim() -split "`n" | Select-Object -Last 1) | ConvertFrom-Json } catch { $null }
if (-not $res -or -not $res.ok) { Write-Error "#$Id's spec is not ready to present, so it was not presented: $(if ($res) { $res.failures } else { $ready.Trim() })"; exit 1 }
Set-StoredSpecPresented '.' $Id $rel (Get-TextHash $full)
$quiet = @(if ($st -and $st.approval) { $st.approval['fixes'] | Where-Object { $_ } | ForEach-Object { "- $($_['reason'])" } })
if ($quiet.Count) { "changes recorded without asking since the last approval; list them when you show the spec:`n$($quiet -join "`n")" }
"#$Id`: presented $rel$(if ($reapprove) { '; the earlier approval no longer stands: the operator must approve this version (spec-agreed.ps1)' })"
exit 0
