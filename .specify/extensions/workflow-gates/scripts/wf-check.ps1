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
            & $run 'done-checks.ps1' @('-Base', $Base); & $run 'docs-check.ps1' @('-Base', $Base)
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
            # With a baseline from step-setup, only what changed since the step started counts: commits made since, and
            # files whose content differs from what was already there. Without one, everything since $Base counts.
            $bl = $null; if (Test-Path .specify/step-baseline.json) { try { $bl = Get-Content .specify/step-baseline.json -Raw | ConvertFrom-Json -AsHashtable } catch { $bl = $null } }
            $all = if ($bl -and $bl['head']) {
                $was = $bl['files']; if (-not $was) { $was = @{} }
                @(git diff --name-only "$($bl['head'])..HEAD" 2>$null) +
                @(@(git diff --name-only HEAD 2>$null) + @(git ls-files --others --exclude-standard 2>$null) | Where-Object { $_ } | Where-Object {
                    $now = if (Test-Path -LiteralPath $_ -PathType Leaf) { "$(git hash-object -- $_ 2>$null)".Trim() } else { 'deleted' }
                    -not $was.ContainsKey($_) -or $was[$_] -ne $now })
            } else { @(git diff --name-only "$Base...HEAD" 2>$null) + @(git diff --name-only HEAD 2>$null) + @(git ls-files --others --exclude-standard 2>$null) }
            $changed = @($all | Where-Object { $_ -and $_ -notmatch '^(specs/|\.specify/|\.[^/]+/worktrees/|\.[^/]+/skills/speckit-)' } | Sort-Object -Unique)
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
        $e2e = Get-Section $text 'End-to-end scenarios'
        if (-not $e2e) { $failures.Add("no 'End-to-end scenarios' section") }
        else {
            # Every repo path the scenarios name (in backticks, with a /) must fall under the item's paths:, or the
            # run's agent steps are refused the edits the scenarios need.
            $fm = Get-FrontMatter ("$text" -replace "`r`n", "`n")
            $globs = @(if ($fm -and $fm.Contains('paths')) { $fm['paths'] | ForEach-Object { "$_".Trim().TrimStart('/').Replace('\', '/') } | Where-Object { $_ } })
            $named = @([regex]::Matches("$e2e", '`([A-Za-z0-9_.\-]+/[^`\s]*)`') | ForEach-Object { $_.Groups[1].Value.TrimStart('/') } | Where-Object { $_ -notmatch '^(specs|\.specify)/' } | Select-Object -Unique)
            if ($globs.Count) {
                $out = @($named | Where-Object { $n = $_; -not @($globs | Where-Object { $g = $_ -replace '/\*\*$', ''; $n -like $_ -or $n -eq $g -or $n.StartsWith("$g/") }).Count })
                if ($out.Count) { $failures.Add("End-to-end scenarios name paths outside the item's paths: $($out -join ', '); add them to paths: in the item record") }
            }
        }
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
# The failures are passed to the next agent step as command-line args, and Windows refuses a command line past 32K
# characters (the engine reports that as "CLI not found"). Long failures go to a file; the output points at it.
$ftext = $failures -join "`n"
if ($ftext.Length -gt 4000) {
    $ff = Join-Path $Root ".specify/reviews/check-$Check-failures.md"
    New-Item -ItemType Directory -Force (Split-Path $ff) | Out-Null
    Set-Content $ff $ftext -Encoding utf8
    $ftext = $ftext.Substring(0, 3000) + "`n... (truncated; the full failures are in .specify/reviews/check-$Check-failures.md: read it)"
}
[ordered]@{ ok = ($failures.Count -eq 0); failures = $ftext; permanentNames = @($names) } | ConvertTo-Json -Compress -Depth 3
if ($Strict -and $failures.Count) { exit 1 }
exit 0
