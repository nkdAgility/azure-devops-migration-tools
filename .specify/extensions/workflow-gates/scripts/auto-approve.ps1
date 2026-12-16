# Approves an item at a gate without the operator, when nothing in it needs him. The repo opts in per item type with
# "autoApprove" in .specify/memory/workflow.json, for example { "Bug": { "minConfidence": 90 } }. Every condition must
# pass; any that fails is named and the gate goes to the operator as usual:
#   1. a Bug's Reproduction section shows it failing on main;
#   2. 'Permanent names' is None;
#   3. nothing open: no open 'Decisions for the operator', no open QUESTION, no blocked tag;
#   4. contained: the record's paths touch no workflow, rule or hook file (any dot folder at the root, an agent rules
#      file, a hooks folder), and (where <docsRoot>/systems.md lists the systems) all lie in one system. A path under
#      tests/ counts as the system of the other paths, so a fix with its tests stays in one system;
#   5. Fable agrees: the assessment file (written by a Fable subagent from the spec, the reproduction and the rules,
#      never the worker's reasoning) says "Verdict: approve" and "Confidence: N%" at or above the bar, and is newer
#      than the item's record and the spec it judged;
#   6. the -Spec file's '## Assumptions' section lists each assumption as 'Validated: <how>' (or 'None'); a missing
#      section or any 'Not validated:' line goes to the operator.
# On a pass: -Gate WP records the approval in board state; -Gate Spec records the Spec approval in board state,
# bound to the -Spec file's path and hash (required for -Gate Spec). Nothing is written on the item's record.
#   pwsh .specify/extensions/workflow-gates/scripts/auto-approve.ps1 -Id <n> -Gate WP|Spec -Assessment <file> [-Spec <file>]
param([Parameter(Mandatory)][string]$Id, [Parameter(Mandatory)][ValidateSet('WP', 'Spec')][string]$Gate,
      [Parameter(Mandatory)][string]$Assessment, [string]$Spec, [string]$Root = '.')
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$cfg = Get-WorkflowConfig -Root $Root
$ad = Get-BoardAdapter $cfg $Root
$item = & $ad.GetItem $Id
if (-not $item) { Write-Error "#$Id is not on the board."; exit 1 }
$rule = if ($cfg.ContainsKey('autoApprove') -and $cfg.autoApprove -and $cfg.autoApprove.ContainsKey("$($item.type)")) { $cfg.autoApprove["$($item.type)"] } else { $null }
if (-not $rule) { "#$Id needs the operator at the $Gate gate:"; "- automatic approval is not switched on for $($item.type) (autoApprove in workflow.json)"; exit 1 }
$min = if ($rule.ContainsKey('minConfidence')) { [int]$rule.minConfidence } else { 90 }
$problems = [Collections.Generic.List[string]]::new()

$ev = Get-ItemEvidence $item $Root
$iroot = & (Get-Module Workflow) { param($i, $r) Get-ItemRoot $i $r } $item $Root
$record = Get-ItemRecordPath $iroot $Id
$recordText = if (Test-Path $record) { (Get-Content $record -Raw) -replace "`r`n", "`n" } else { '' }

# 1. Reproduction
if ($item.type -eq 'Bug') { $r = Get-Section $ev 'Reproduction'; if (-not $r -or $r -match '(?i)^\s*(tbd|todo|open)\b') { $problems.Add('no Reproduction showing it fails on main') } }
# 2. Permanent names
$pn = Get-Section $ev 'Permanent names'
if (-not $pn -or $pn -notmatch '(?i)^\s*none\b') { $problems.Add("'Permanent names' is not None") }
# 3. Nothing open
$d = Get-Section $ev 'Decisions for the operator'
if ($d -and $d -match '(?i)\bopen\b') { $problems.Add("'Decisions for the operator' has open questions") }
if (@(Get-OpenQuestions $ev).Count) { $problems.Add('an open QUESTION') }
$tags = @($item.tags | Where-Object { $_ -match '^(blocked|spec-reconcile-required|more-information-needed)' })
if ($tags) { $problems.Add("tagged $($tags -join ', ')") }
# 4. Contained
$fm = Get-FrontMatter $recordText
$paths = if ($fm -and $fm.Contains('paths')) { @($fm['paths']) } else { @() }
if (-not $paths) { $problems.Add('the record names no paths') }
$guarded = @($paths | Where-Object { $_ -match '^\.[^/]+(/|$)|(^|/)[A-Z]+\.md$|(^|/)hooks(/|$)' -and $_ -notmatch '(^|/)README\.md$' })
if ($guarded) { $problems.Add("touches workflow, rule or hook files: $($guarded -join ', ')") }
$docsRoot = if ($cfg.ContainsKey('docsRoot') -and $cfg.docsRoot) { "$($cfg.docsRoot)".TrimEnd('/') } elseif ($cfg.ContainsKey('specRoot') -and $cfg.specRoot) { "$($cfg.specRoot)".TrimEnd('/') } else { 'docs/specs' }
$sysFile = Join-Path $Root "$docsRoot/systems.md"
if ($paths -and (Test-Path $sysFile)) {
    $systems = @([regex]::Matches((Get-Content $sysFile -Raw), '(?m)^\s*-\s*([^:]+):\s*(.+)$') | ForEach-Object { @{ name = $_.Groups[1].Value.Trim(); paths = @($_.Groups[2].Value -split '[,\s]+' | Where-Object { $_ } | ForEach-Object { $_.Trim('`').TrimEnd('/') }) } })
    # The item's own folder (specs/) and its system's spec folder (<docsRoot>/<system>/) are not extra systems: the
    # spec folder maps to the system it is named after, and any other path under the docs root counts for none.
    $slug = { param($n) ("$n".ToLower() -replace '[^a-z0-9]+', '-').Trim('-') }
    $paths = @(foreach ($p in $paths) {
        $q = "$p".Trim().TrimStart('/').Replace('\', '/')
        if ($q -match '^(specs|\.specify)/') { continue }
        if ($q.StartsWith("$docsRoot/")) {
            $first = ($q.Substring($docsRoot.Length + 1) -split '/')[0]
            $own = $systems | Where-Object { (& $slug $_.name) -eq (& $slug $first) } | Select-Object -First 1
            if ($own) { if ($own.paths) { $own.paths[0] } }
            continue
        }
        $q
    })
    # A path under tests/ counts as the system of the other paths; a record whose only paths are tests is mapped as is.
    $nonTest = @($paths | Where-Object { "$_" -notmatch '^tests/' })
    if ($nonTest.Count) { $paths = $nonTest }
    $hit = @(foreach ($p in $paths) { $s =$systems | Where-Object { $sp = $_.paths; @($sp | Where-Object { "$p".StartsWith($_) }).Count } | Select-Object -First 1; if ($s) { $s.name } else { "(none: $p)" } }) | Sort-Object -Unique
    if (@($hit).Count -ne 1 -or "$($hit[0])" -like '(none*') { $problems.Add("paths are not within one system ($($hit -join ', '))") }
}
# 5. Fable agrees
$conf = $null
if (-not (Test-Path $Assessment)) { $problems.Add("no Fable assessment at $Assessment") }
else {
    $a = Get-Content $Assessment -Raw
    if ($a -notmatch '(?im)^Verdict:\s*approve\b') { $problems.Add("Fable's verdict is not 'approve'") }
    $c = [regex]::Match($a, '(?im)^Confidence:\s*(\d{1,3})\s*%')
    if (-not $c.Success) { $problems.Add("Fable's assessment has no 'Confidence: N%' line") }
    else { $conf = [int]$c.Groups[1].Value; if ($conf -lt $min) { $problems.Add("Fable's confidence $conf% is below $min%") } }
    # Bound to the exact spec Fable judged: its first line names the spec's sha256, which must match the spec now (#182).
    if ($Spec -and (Test-Path $Spec)) {
        $first = @(Get-Content $Assessment | Where-Object { $_.Trim() }) | Select-Object -First 1
        $named = [regex]::Match("$first", '^\s*Spec sha256:\s*([0-9a-fA-F]{64})\s*$')
        if (-not $named.Success) { $problems.Add("Fable's assessment does not start with 'Spec sha256: <hash>' (spec-hash.ps1 gives it)") }
        elseif ($named.Groups[1].Value.ToLowerInvariant() -ne (Get-TextHash (Resolve-Path $Spec).Path)) { $problems.Add("$(Split-Path $Spec -Leaf) is not the version Fable assessed (its sha256 differs)") }
    }
    # The record has no hash in the assessment: it is still checked by time.
    if ($record -and (Test-Path $record) -and (Get-Item $record).LastWriteTimeUtc -gt (Get-Item $Assessment).LastWriteTimeUtc) { $problems.Add("$(Split-Path $record -Leaf) changed after Fable assessed it") }
}

if ($Gate -eq 'Spec' -and -not ($Spec -and (Test-Path $Spec))) { $problems.Add('no -Spec file to bind the approval to') }
# 6. Assumptions: the spec lists each assumption, every one validated (a "Not validated:" line goes to the operator).
if ($Spec -and (Test-Path $Spec)) {
    $assume = Get-AssumptionProblem (Get-Content $Spec -Raw)
    if ($assume) { $problems.Add($(if ($assume -eq 'no Assumptions section') { 'the spec has no Assumptions section' } else { $assume })) }
}
if ($problems.Count) { "#$Id needs the operator at the $Gate gate:"; $problems | ForEach-Object { "- $_" }; exit 1 }
$words = "auto: Fable $conf% ($(Split-Path $Assessment -Leaf))"
if ($Gate -eq 'WP') { Set-StoredApproval $Id 'WP' $words; "#$Id WP approved automatically: $words" }
else {
    # Bound to the -Spec file Fable judged, by path (from the item's root) and hash, in board state; never a line on the record.
    $specFull = (Resolve-Path $Spec).Path
    $specRel = [IO.Path]::GetRelativePath((Resolve-Path $iroot).Path, $specFull).Replace('\', '/')
    $hash = Get-TextHash $specFull
    Set-StoredSpecApproval $iroot $Id $words $specRel $hash
    "#$Id spec agreed automatically: $words (bound to $specRel at $hash)"
}
exit 0
