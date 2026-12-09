# Runs one group of existing checks for a Spec Kit workflow step and prints the result as one JSON object:
#   { "ok": bool, "failures": "<text for the next agent call>", "permanentNames": [ ... ] }
# Without -Strict it always exits 0, so a do-while loop can read "ok" and hand the failures back to the agent.
# With -Strict it exits 1 on any failure, so the run stops there instead of passing it.
#   -Check repro    : the item records cause and fix, and its repro test fails on main (repro-check.ps1)
#   -Check done     : local build and tests (done-checks.ps1) and docs reconciled (docs-check.ps1)
#   -Check validate : the pull request is open with CI passing (pr-check.ps1)
#   -Check building : the item is in Building and its record has Cause and Fix, so nkda-bug-rework may start (#240)
#   -Check changed  : something outside specs/ and .specify/ differs from the base, so a fix step that changed nothing fails
#   -Check spec     : the item record passes every check spec-agreed.ps1 and the move to Specified make, other than the
#                     approval itself, so the operator is never shown a spec his approval cannot be recorded for
param([Parameter(Mandatory)]$Id, [Parameter(Mandatory)][ValidateSet('repro', 'done', 'validate', 'building', 'spec', 'changed')][string]$Check,
    [switch]$Strict, [string]$Root = '.', [string]$Base = 'origin/main', [string]$SpecPath)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$Id = "$Id".TrimStart('#')
$failures = [System.Collections.Generic.List[string]]::new()
$run = {
    param([string]$Name, [string[]]$ArgList)
    # A check that writes to stderr must not throw here: its failure goes back to the loop as text, never past it.
    $out = try { & pwsh -NoProfile -File (Join-Path $PSScriptRoot $Name) @ArgList 2>&1 | Out-String } catch { $global:LASTEXITCODE = 1; "$_" }
    if ($LASTEXITCODE -ne 0) { $failures.Add("$($Name): $($out.Trim())") }
}
$rec = Get-ItemRecordPath $Root $Id
$text = if ($rec -and (Test-Path $rec)) { (Get-Content $rec -Raw) -replace "`r`n", "`n" } else { '' }
$names = @()
switch ($Check) {
    'repro' {
        foreach ($s in 'Cause', 'Fix') { if ($text -notmatch "(?m)^$($s):[ \t]*\S") { $failures.Add("the item record has no '$($s):' line") } }
        if (-not (Get-Section $text 'Permanent names')) { $failures.Add("the item record has no 'Permanent names' section") }
        & $run 'repro-check.ps1' @('-Id', $Id, '-Root', $Root, '-Base', $Base)
        $pn = Get-Section $text 'Permanent names'
        $inline = [regex]::Match($text, '(?m)^Permanent names:[ \t]*(.*)$')
        if ($inline.Success -and $inline.Groups[1].Value.Trim() -notmatch '^(?i)(none\.?|)$') { $names = @($inline.Groups[1].Value -split '\s*,\s*' | Where-Object { $_ }) }
        elseif ($pn) { $names =@([regex]::Matches($pn, '(?m)^\s*-\s*(.+?)\s*$') | ForEach-Object { $_.Groups[1].Value } | Where-Object { $_ -notmatch '^(?i)none\.?$' }) }
    }
    'done' {
        Push-Location $Root
        try {
            # Nothing is done until something changed: an empty change passes build, tests and docs trivially (#3388).
            $changed = @(@(git diff --name-only "$Base...HEAD" 2>$null) + @(git diff --name-only HEAD 2>$null) + @(git ls-files --others --exclude-standard 2>$null) |
                Where-Object { $_ -and $_ -notmatch '^(specs/|\.specify/|\.[^/]+/worktrees/)' } | Sort-Object -Unique)
            if (-not $changed.Count) { $failures.Add("no change: nothing outside specs/ and .specify/ differs from $Base, so there is nothing to build, test or review. Make the fix the approved spec describes.") }
            & $run 'done-checks.ps1' @('-Base', $Base); & $run 'docs-check.ps1' @()
        } finally { Pop-Location }
    }
    'validate' { & $run 'pr-check.ps1' @('-Id', $Id, '-Root', $Root) }
    'building' {
        $state = "$((& (Get-BoardAdapter (Get-WorkflowConfig $Root) $Root).GetItem $Id).state)"
        if ($state -ne 'Building') { $failures.Add("#$Id is in $state, not Building: start it with nkda-bug, not a rework run") }
        foreach ($s in 'Cause', 'Fix') { if ($text -notmatch "(?m)^$($s):[ \t]*\S") { $failures.Add("the item record has no '$($s):' line") } }
    }
    'changed' {
        Push-Location $Root
        try {
            $changed = @(@(git diff --name-only "$Base...HEAD" 2>$null) + @(git diff --name-only HEAD 2>$null) + @(git ls-files --others --exclude-standard 2>$null) |
                Where-Object { $_ -and $_ -notmatch '^(specs/|\.specify/|\.[^/]+/worktrees/)' } | Sort-Object -Unique)
            if (-not $changed.Count) { $failures.Add("no change: the fix step changed nothing outside specs/ and .specify/ (refused permission, or no edit made)") }
        } finally { Pop-Location }
    }
    'spec' {
        if (-not $text) { $failures.Add("#$Id has no item record") }
        $cfg = Get-WorkflowConfig -Root $Root
        $slice = Get-SliceProblem $text (Get-SliceLayers $cfg)
        if ($slice) { $failures.Add("Vertical slice: $slice") }
        if (-not (Get-Section $text 'Permanent names')) { $failures.Add("no 'Permanent names' section (each name that cannot easily be changed later, or 'None')") }
        # The assumptions are checked in the spec presented (spec-agreed.ps1 reads that file), the record when it is the spec.
        $specText = if ($SpecPath -and (Test-Path $SpecPath)) { Get-Content $SpecPath -Raw } else { $text }
        $assume = Get-AssumptionProblem $specText -AllowNotValidated
        if ($assume) { $failures.Add("Assumptions: $assume; list each assumption with 'Validated: <how>' or 'Not validated: <why>', or write None") }
        if (-not (Get-Section $text 'End-to-end scenarios')) { $failures.Add("no 'End-to-end scenarios' section") }
        # The move after the approval (Specified>Building) needs every question closed, so none may be open when he approves.
        $openQ = @(Get-OpenQuestions $text @{ id = $Id })
        if ($openQ.Count) { $failures.Add("open questions: $(($openQ | ForEach-Object { $_.id }) -join ', '); each is answered by the operator and reconciled into the spec before it is presented") }
        $type = try { "$((& (Get-BoardAdapter $cfg $Root).GetItem $Id).type)" } catch { $failures.Add("the item's type could not be read from the board ($_)"); '' }
        if ($type -eq 'Bug') {
            foreach ($s in 'Cause', 'Fix') { if ($text -notmatch "(?m)^$($s):[ \t]*\S") { $failures.Add("the item record has no '$($s):' line") } }
            foreach ($s in 'Cause', 'Proposed fix') { if (-not (Get-Section $text $s)) { $failures.Add("no '$s' section") } }
        }
    }
}
[ordered]@{ ok = ($failures.Count -eq 0); failures = ($failures -join "`n"); permanentNames = @($names) } | ConvertTo-Json -Compress -Depth 3
if ($Strict -and $failures.Count) { exit 1 }
exit 0
