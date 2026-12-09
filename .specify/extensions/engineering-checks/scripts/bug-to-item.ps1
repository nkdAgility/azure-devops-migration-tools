# Brings the stock bug assessment onto the item: Reproduction, Cause and Proposed fix sections,
# and each open clarification as an open question. Fails if the assessment says the bug is invalid.
# The stock bug extension writes its assessment under .specify/bugs/<slug>/; it is moved into the item's own folder,
# specs/<issue>-<name>/assessment.md, so it shows in the PR and goes with the folder (nothing is left in .specify/).
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$id = (Get-Content .specify/items/current.json -Raw | ConvertFrom-Json).number
$folder = Get-ItemFolder '.' $id
if (-not $folder) { $folder = Split-Path (Get-ItemRecordPath '.' $id) }
$dest = Join-Path $folder 'assessment.md'
$found = Get-ChildItem .specify/bugs -Recurse -Filter assessment.md -ErrorAction SilentlyContinue | Sort-Object LastWriteTime | Select-Object -Last 1
if ($found) {
    New-Item -ItemType Directory -Force $folder | Out-Null
    Move-Item $found.FullName $dest -Force
    $left = $found.Directory
    if (-not (Get-ChildItem $left.FullName -Force)) { Remove-Item $left.FullName }
    if ((Test-Path .specify/bugs) -and -not (Get-ChildItem .specify/bugs -Force)) { Remove-Item .specify/bugs }
}
if (-not (Test-Path $dest)) { Write-Error "No bug assessment found (looked in .specify/bugs/ and $dest)."; exit 1 }
$a = Get-Item $dest
$t = (Get-Content $a.FullName -Raw) -replace "`r`n", "`n"
function Sec($name) { $m = [regex]::Match($t, "(?ms)^##\s*$([regex]::Escape($name))\s*\n(.*?)(?=^##\s|\z)"); if ($m.Success) { $m.Groups[1].Value.Trim() } else { '' } }
if ($t -match '(?im)^\s*-\s*\*\*Verdict\*\*:\s*invalid') { Write-Error "The assessment says this is not a bug. Record 'Removed because:' and move it to Removed."; exit 1 }
$rec = Join-Path $PSScriptRoot 'record.ps1'
$rel = [IO.Path]::GetRelativePath((Get-Location), $a.FullName).Replace('\', '/')
& $rec -Section 'Spec' -Body "Working spec: ``$rel`` (the bug assessment the operator approves)."
# The version the operator is shown at the review gate; spec-agreed.ps1 binds his approval to exactly this. An assessment
# already presented and unchanged (for example only moved into the item's folder) is not presented again, so an
# approval the operator has already given still stands.
$recText = Get-Content (Get-ItemRecordPath '.' $id) -Raw
# The presented version is kept in board state, never as a line on the record (read here only for an item in flight).
$st = Get-StoredSpec '.' $id
$lastHash = if ($st -and $st.presented) { "$($st.presented['sha256'])" } elseif (-not $st) { $m = [regex]::Matches("$recText", '(?m)^Spec presented:[ \t]*\S+[ \t]+sha256[ \t]+(?<h>[0-9a-f]{64})') | Select-Object -Last 1; if ($m) { $m.Groups['h'].Value } }
$stands = -not (Get-SpecApprovalProblem ("$recText" -replace "`r`n", "`n") '.' $id)
if (-not $stands -and -not ($lastHash -and (Test-TextHash $a.FullName $lastHash))) { Set-StoredSpecPresented '.' $id $rel (Get-TextHash $a.FullName) }
& $rec -Section 'Reproduction' -Body (Sec 'Reproduction')
# Each section opens with its one-line summary ("Cause: ...", "Fix: ..."), which the spec approval and the repro check
# read: the first line of the assessment's own section, without list or emphasis marks.
function Lead([string]$Label, [string]$Body) {
    $first = @($Body -split "`n" | ForEach-Object { ($_ -replace '^\s*(?:[-*+]|\d+\.)\s+', '' -replace '\*\*|__|`', '').Trim() } | Where-Object { $_ -and $_ -notmatch '^#' }) | Select-Object -First 1
    if (-not $first) { return $Body }
    "$($Label): $first`n`n$Body"
}
& $rec -Section 'Cause' -Body (Lead 'Cause' (Sec 'Root Cause Hypothesis'))
& $rec -Section 'Proposed fix' -Body (Lead 'Fix' (Sec 'Proposed Remediation'))
$open = [regex]::Matches((Sec 'Open Questions') + "`n" + (Sec 'Reproduction'), '\[NEEDS CLARIFICATION:\s*([^\]]+)\]')
if ($open.Count) {
    $n = 0; $lines = foreach ($o in $open) { $n++; "- Q-$n $($o.Groups[1].Value.Trim()) (for the operator) open" }
    & $rec -Section 'Questions' -Body ($lines -join "`n")
}
"assessment moved to $rel and brought onto the item; commit the item's folder"
exit 0
