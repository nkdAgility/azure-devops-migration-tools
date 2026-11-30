# After Martin approves at the review gate: the item must carry his own words, "Spec agreed: <his words>",
# written by the WKR from what he said. A fixed or empty line does not count. Fails the step otherwise.
# It then binds the approval to the spec he saw: "Spec version: <path> sha256 <hash>" of the working spec named in
# the item's Spec section. The Ready to build>Building check refuses if that file has changed since, so a revised spec
# needs his approval again.
$ErrorActionPreference = 'Stop'
$id = (Get-Content .specify/items/current.json -Raw | ConvertFrom-Json).number
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$wkr = Get-ItemRecordPath '.' $id
$text = if (Test-Path $wkr) { (Get-Content $wkr -Raw) -replace "`r`n", "`n" } else { '' }
# The same rule as the Ready to build>Building check (specAgreed): the last line, Martin's own words.
$words = Get-SpecAgreed $text
if (-not $words) {
    Write-Error "No 'Spec agreed:' line with Martin's own words on #$id. Record what he said, then resume the run."
    exit 1
}
# Martin's approval cannot be recorded while any step in the plan fails the slice check: every step
# says where a user sees or uses the result (Shows:), and names each of the repo's layers (sliceLayers) or "not needed: <reason>".
$slice = Get-SliceProblem $text (Get-SliceLayers (Get-WorkflowConfig -Root '.'))
if ($slice) { Write-Error "#$id's plan is not a set of vertical slices ($slice); the approval is not recorded. Re-cut the steps; never ask Martin to approve a plan that fails."; exit 1 }
# Every permanent name is approved with the pre-build spec: the section must be there, listing them or saying "None".
if (-not (Get-Section $text 'Permanent names')) { Write-Error "#$id has no 'Permanent names' section (each name that cannot easily be changed later, or 'None'); the approval is not recorded. Add it and present the spec again."; exit 1 }
# The approval binds only the version that was presented to Martin at the review gate ("Spec presented:", written
# when the spec is brought onto the item), and only when it was given after that presentation. An approval is bound
# once: a later change needs a new presentation and a new "Spec agreed:" line, never a rebind.
$agreed = [regex]::Matches($text, '(?m)^Spec agreed:') | Select-Object -Last 1
$shown = [regex]::Matches($text, '(?m)^Spec presented:[ \t]*(?<p>\S+)[ \t]+sha256[ \t]+(?<h>[0-9a-f]{64})[ \t]*$') | Select-Object -Last 1
if (-not $shown) { Write-Error "#$id records no 'Spec presented:' version, so the approval cannot be bound to what Martin saw."; exit 1 }
if ($agreed.Index -lt $shown.Index) {
    # The same text presented again after his approval (the file only moved): the approval already bound still stands.
    $prior = [regex]::Matches($text, '(?m)^Spec version:[ \t]*(?<p>\S+)[ \t]+sha256[ \t]+(?<h>[0-9a-f]{64})[ \t]*$') | Where-Object { $_.Index -gt $agreed.Index } | Select-Object -Last 1
    $now = Resolve-SpecPath '.' $shown.Groups['p'].Value
    if ($prior -and $prior.Groups['h'].Value -eq $shown.Groups['h'].Value -and $now -and (Test-TextHash $now $shown.Groups['h'].Value)) { "spec agreed: $words (already bound; the text presented since is the same)"; exit 0 }
    Write-Error "Martin's last 'Spec agreed:' line is older than the version presented to him; it needs his approval of the version presented."; exit 1
}
$path = $shown.Groups['p'].Value; $hash = $shown.Groups['h'].Value
$found = Resolve-SpecPath '.' $path
if (-not $found) { Write-Error "The working spec $path is missing."; exit 1 }
$path = [IO.Path]::GetRelativePath((Get-Location), $found).Replace('\', '/')
if (-not (Test-TextHash $path $hash)) { Write-Error "The spec $path changed after it was presented to Martin; present it again and get his approval."; exit 1 }
$bound = [regex]::Matches($text, '(?m)^Spec version:[ \t]*(?<p>\S+)[ \t]+sha256[ \t]+(?<h>[0-9a-f]{64})[ \t]*$') | Where-Object { $_.Index -gt $agreed.Index } | Select-Object -Last 1
if ($bound) {
    if ($bound.Groups['h'].Value -ne $hash) { Write-Error "This approval is already bound to another version; it is never rebound. Get a new approval."; exit 1 }
    "spec agreed: $words (already bound to $path at $hash)"; exit 0
}
Add-Content $wkr "Spec version: $path sha256 $hash"
# In "artifacts" mode the approved version goes onto the issue now, so its version history holds what Martin approved.
$pub = @(Publish-ItemDocs '.' $id)
if (@(Get-ItemDocsDrift '.' $id).Count) { Write-Error "The item's documents could not all be published to #$id; the approval is recorded locally only."; exit 1 }
"spec agreed: $words (bound to $path at $hash)$(if ($pub.Count) { "; published: $($pub -join ', ')" })"
exit 0
