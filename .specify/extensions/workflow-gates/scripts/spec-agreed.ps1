# After the operator approves at the review gate: records his approval with his own words, in the workflow's own records
# (board state, approvals.Spec), never as a line on the item's record (in "artifacts" mode that record is published
# to the issue). A fixed or empty answer does not count. Fails the step otherwise.
#   pwsh .specify/extensions/workflow-gates/scripts/spec-agreed.ps1 -Words "<his words>"
# The approval is bound to the spec he saw: the path and sha256 of the version presented to him (recorded in board
# state by spec-to-item.ps1 or bug-to-item.ps1). The Specified>Building check refuses if that file has changed since,
# so a revised spec needs his approval again.
# An item already in flight whose approval is in the legacy record lines ("Spec agreed:", "Spec version:") and has no
# spec record in board state still passes without -Words while that approval stands.
#   spec-agreed.ps1 -Answer -Words "<his answer>"   after an approved spec: his answer to a question approves the change it
# leads to, once a separate reviewer has written 'Verdict: only what was answered' for this version in
# .specify/reviews/spec-change.md. The change is then shown to him, not asked about again.
param([string]$Words, [switch]$Answer)
$ErrorActionPreference = 'Stop'
$id = (Get-Content .specify/items/current.json -Raw | ConvertFrom-Json).number
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$wkr = Get-ItemRecordPath '.' $id
$text = if (Test-Path $wkr) { (Get-Content $wkr -Raw) -replace "`r`n", "`n" } else { '' }
$stored = Get-StoredSpec '.' $id
if (-not $Words -and -not $stored -and (Get-SpecAgreed $text)) {
    $why = Get-SpecApprovalProblem $text '.' $id
    if (-not $why) { "spec agreed: $(Get-SpecAgreed $text) (already bound, on the record)"; exit 0 }
}
# Run again without -Words (the workflow's own step) after his approval was recorded: it passes while that approval stands.
if (-not $Words -and $stored -and $stored.approval) {
    $why = Get-SpecApprovalProblem $text '.' $id
    if (-not $why) { "spec agreed: $($stored.approval['words']) (already recorded)"; exit 0 }
    Write-Error "#$id's recorded spec approval does not stand ($why)."; exit 1
}
$words = "$Words".Trim()
if ($words.Length -lt 3) {
    Write-Error "No approval with the operator's own words for #${id}: run spec-agreed.ps1 -Words ""<what he said>"", then resume the run."
    exit 1
}
# The words must be his: typed by the operator in a session of this checkout, not written by an agent (#182).
# A button or fixed label ("Accept as written") counts only as the whole of his latest turn, so it answers the gate just shown.
$said = if (Test-IsFixedApprovalPhrase $words) { Test-OperatorSaid '.' $words -Latest } else { Test-OperatorSaid '.' $words }
if ($null -eq $said) { Write-Error "no session transcript of this checkout was found, so the operator's words cannot be checked; nothing was recorded. Record the approval in the session he gave it in."; exit 1 }
if (-not $said) { Write-Error "'$words' is not in anything the operator typed in this checkout's sessions in the last 3 days; quote his words exactly. Nothing was recorded."; exit 1 }
if ($Answer) {
    if (-not $stored -or -not $stored.approval) { Write-Error "#$id has no approved spec for an answer to change: present the spec and get the operator's approval of it."; exit 1 }
    $af = Resolve-SpecPath '.' "$($stored.approval['path'])"
    if (-not $af) { Write-Error "The approved spec $($stored.approval['path']) is missing."; exit 1 }
    $aWhy = Get-SpecChangeProblem '.' $af 'only what was answered'
    if (-not $aWhy) { $aWhy = Get-GateTextProblem (Get-Content $af -Raw) }
    if (-not $aWhy) { $aWhy = & (Get-Module Workflow) { param($t) Get-ApprovalLineProblem $t } (Get-Content $af -Raw) }
    if ($aWhy) { Write-Error "#${id}: the answer was not recorded as the approval: $aWhy."; exit 1 }
}
# The operator's approval cannot be recorded while any step in the plan fails the slice check: every step
# says where a user sees or uses the result (Shows:), and names each of the repo's layers (sliceLayers) or "not needed: <reason>".
$slice = Get-SliceProblem $text (Get-SliceLayers (Get-WorkflowConfig -Root '.'))
if ($slice) { Write-Error "#$id's plan is not a set of vertical slices ($slice); the approval is not recorded. Re-cut the steps; never ask the operator to approve a plan that fails."; exit 1 }
# Every permanent name is approved with the pre-build spec: the section must be there, listing them or saying "None".
if (-not (Get-Section $text 'Permanent names')) { Write-Error "#$id has no 'Permanent names' section (each name that cannot easily be changed later, or 'None'); the approval is not recorded. Add it and present the spec again."; exit 1 }
# A Bug's cause and fix are approved with the spec, never added after it (#248).
$type = try { "$((& (Get-BoardAdapter (Get-WorkflowConfig -Root '.') '.').GetItem $id).type)" } catch { Write-Error "#${id}'s type could not be read from the board ($_); nothing was recorded. Try again."; exit 1 }
if ($type -eq 'Bug') {
    $missing = @('Cause', 'Fix' | Where-Object { $text -notmatch "(?m)^$($_):[ \t]*\S" })
    if ($missing.Count) { Write-Error "#$id is a Bug and its record has no $(($missing | ForEach-Object { "'$($_):' line" }) -join ' or '); the approval is not recorded. Add them and present the spec again."; exit 1 }
}
# An answer is bound to the version its reviewer read: that version counts as shown from here on.
if ($Answer) {
    Set-StoredSpecPresented '.' $id ([IO.Path]::GetRelativePath((Get-Location), $af).Replace('\', '/')) (Get-TextHash $af)
    $stored = Get-StoredSpec '.' $id
}
# The approval binds only the version that was presented to the operator at the review gate. An approval is bound once: a
# later change needs a new presentation and a new approval, never a rebind.
$shownPath = $null; $shownHash = $null; $shownAt = $null
if ($stored -and $stored.presented) { $shownPath = "$($stored.presented['path'])"; $shownHash = "$($stored.presented['sha256'])"; $shownAt = "$($stored.presented['at'])" }
elseif (-not $stored) {
    # Presented before the spec record moved to board state: the legacy line.
    $m = [regex]::Matches($text, '(?m)^Spec presented:[ \t]*(?<p>\S+)[ \t]+sha256[ \t]+(?<h>[0-9a-f]{64})[ \t]*$') | Select-Object -Last 1
    if ($m) { $shownPath = $m.Groups['p'].Value; $shownHash = $m.Groups['h'].Value }
}
if (-not $shownHash) { Write-Error "#$id records no presented spec version, so the approval cannot be bound to what the operator saw. Record the spec he was shown with present-spec.ps1 -Path <spec file> -Id $id, then run this again."; exit 1 }
$found = Resolve-SpecPath '.' $shownPath
if (-not $found) { Write-Error "The working spec $shownPath is missing."; exit 1 }
$path = [IO.Path]::GetRelativePath((Get-Location), $found).Replace('\', '/')
# One spec for a parent and every item under it, approved once.
$ocfg = Get-WorkflowConfig -Root '.'
$one = Get-OneSpecProblem $ocfg (Get-BoardAdapter $ocfg '.') $id (Get-Content $found -Raw)
if ($one) { Write-Error "The approval is not recorded: $one."; exit 1 }
$prior = if ($stored) { $stored.approval } else { $null }
# Every assumption in the spec presented is listed and checked once: "## Assumptions" lists each with "Validated: <how>" or
# "Not validated: <why>" (or says None). A "Not validated:" line passes: the operator saw it and approved. Only a new
# approval is checked; an item whose approval is already recorded is not.
if (-not $prior) {
    $assume = Get-AssumptionProblem (Get-Content $found -Raw) -AllowNotValidated
    if ($assume) { Write-Error "#$id's spec $path fails the Assumptions check ($assume); the approval is not recorded. List each assumption with 'Validated: <how>' or 'Not validated: <why>' (or 'None'), then present the spec again."; exit 1 }
}
if ($prior) {
    $same = "$($prior['sha256'])" -eq $shownHash
    if ($same -and (Test-TextHash $path $shownHash)) { "spec agreed: $($prior['words']) (already bound to $path at $shownHash)"; exit 0 }
    if (-not $same) {
        # Bound to another version: only an approval given for a later presentation replaces it.
        if (-not $shownAt -or "$($prior['at'])" -gt $shownAt) { Write-Error "This approval is already bound to another version; it is never rebound. Present the spec again and get a new approval."; exit 1 }
        # A fixed button phrase repeats by design; it was already checked as his latest turn, so it is a new approval (#206).
        if (-not $Answer -and "$($prior['words'])" -eq $words -and -not (Test-IsFixedApprovalPhrase $words)) { Write-Error "the operator's recorded approval is older than the version presented to him; it needs his approval of the version presented, in his words."; exit 1 }
    }
}
if (-not (Test-TextHash $path $shownHash)) { Write-Error "The spec $path changed after it was presented to the operator; present it again and get his approval. A change that only writes in his answer is recorded with -Answer instead."; exit 1 }
# "Docs unchanged:" reasons already on the record when he approved count as part of what he approved (docs-check.ps1).
$waivers = @([regex]::Matches($text, '(?m)^\s*(?:-\s*)?Docs unchanged:\s*(?<s>[^:\r\n]+?)\s*:\s*\S') | ForEach-Object { $_.Groups['s'].Value.Trim() } | Sort-Object -Unique)
# An answer approves only the change it led to: small changes made while building still wait for the end (spec-changes.ps1).
$keep = if ($Answer) { @(Get-SmallSpecChanges '.' $id) } else { @() }
Set-StoredSpecApproval '.' $id $words $path $shownHash $keep $waivers (Get-RecordTermsHash $text)
# In "artifacts" mode the approved version goes onto the issue now, so its version history holds what the operator approved.
$pub = @(Publish-ItemDocs '.' $id)
if (@(Get-ItemDocsDrift '.' $id).Count) { Write-Error "The item's documents could not all be published to #$id; the approval is recorded locally only."; exit 1 }
"spec agreed: $words (bound to $path at $shownHash)$(if ($pub.Count) { "; published: $($pub -join ', ')" })"
exit 0
