# Runs one group of existing checks for a Spec Kit workflow step and prints the result as one JSON object:
#   { "ok": bool, "failures": "<text for the next agent call>", "permanentNames": [ ... ] }
# Without -Strict it always exits 0, so a do-while loop can read "ok" and hand the failures back to the agent.
# With -Strict it exits 1 on any failure, so the run stops there instead of passing it.
#   -Check repro    : the item records cause and fix, and its repro test fails on main (repro-check.ps1)
#   -Check done     : local build and tests (done-checks.ps1) and docs reconciled (docs-check.ps1)
#   -Check validate : the pull request is open with CI passing (pr-check.ps1)
#   -Check building : the item is in Building and its record has Cause and Fix, so nkda-bug-rework may start (#240)
param([Parameter(Mandatory)]$Id, [Parameter(Mandatory)][ValidateSet('repro', 'done', 'validate', 'building')][string]$Check,
    [switch]$Strict, [string]$Root = '.', [string]$Base = 'origin/main')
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
        try { & $run 'done-checks.ps1' @('-Base', $Base); & $run 'docs-check.ps1' @() } finally { Pop-Location }
    }
    'validate' { & $run 'pr-check.ps1' @('-Id', $Id, '-Root', $Root) }
    'building' {
        $state = "$((& (Get-BoardAdapter (Get-WorkflowConfig $Root) $Root).GetItem $Id).state)"
        if ($state -ne 'Building') { $failures.Add("#$Id is in $state, not Building: start it with nkda-bug, not a rework run") }
        foreach ($s in 'Cause', 'Fix') { if ($text -notmatch "(?m)^$($s):[ \t]*\S") { $failures.Add("the item record has no '$($s):' line") } }
    }
}
[ordered]@{ ok = ($failures.Count -eq 0); failures = ($failures -join "`n"); permanentNames = @($names) } | ConvertTo-Json -Compress -Depth 3
if ($Strict -and $failures.Count) { exit 1 }
exit 0
