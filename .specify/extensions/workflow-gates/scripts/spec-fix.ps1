# A small fix to the spec the operator approved keeps his approval: his own answers written in, or a typing mistake
# corrected. Nothing that changes what will be built. Records the fix (path, old and new sha256, reason) with his
# approval in board state (approvals.Spec.fixes), never as a line on the item's record, after checking that his approval stands for the version before the fix and that the fix is small: at most
# 12 changed lines and 2000 changed characters, measured against that version as committed in git.
# -Reviewed records a change of any size, or of the item's paths, that a separate reviewer found alters nothing people see
# or do, no permanent name and no scope ('Verdict: nothing for people' in .specify/reviews/spec-change.md, for this version).
# Usage: spec-fix.ps1 -Reason "wrote in the operator's answers to Q-5 and Q-7"
param([Parameter(Mandatory)][string]$Reason, [int]$MaxLines = 12, [int]$MaxChars = 2000, [switch]$Reviewed)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$id = (Get-Content .specify/items/current.json -Raw | ConvertFrom-Json).number
$rec = Get-ItemRecordPath '.' $id
$text = (Get-Content $rec -Raw) -replace "`r`n", "`n"
if ($Reason.Trim().Length -lt 8) { Write-Error 'Say what was fixed.'; exit 1 }
# The operator's approval and the fixes it already covers: from board state, or (an item in flight with no spec record
# there) from the legacy record lines, which are then carried into board state with this fix.
$stored = Get-StoredSpec '.' $id
$legacyFixes = @()
if ($stored) {
    $ap = $stored.approval
    if (-not $ap) { Write-Error "#$id has no approval to keep: get the operator's approval of the spec."; exit 1 }
    $approvedPath = "$($ap['path'])"; $approvedHash = "$($ap['sha256'])"
    $accepted = [Collections.Generic.List[string]]::new(); $accepted.Add($approvedHash)
    foreach ($fx in @($ap['fixes'] | Where-Object { $_ })) { if ($accepted.Contains("$($fx['from'])")) { $accepted.Add("$($fx['to'])") } }
} else {
    $agreed = [regex]::Matches($text, '(?m)^Spec agreed:') | Select-Object -Last 1
    if (-not $agreed) { Write-Error "#$id has no approval to keep: get the operator's approval of the spec."; exit 1 }
    $ver = [regex]::Matches($text, '(?m)^Spec version:[ \t]*(?<p>\S+)[ \t]+sha256[ \t]+(?<h>[0-9a-f]{64})[ \t]*$') | Where-Object { $_.Index -gt $agreed.Index } | Select-Object -First 1
    if (-not $ver) { Write-Error "#$id's approval is not bound to a version yet (spec-agreed.ps1)."; exit 1 }
    $approvedPath = $ver.Groups['p'].Value; $approvedHash = $ver.Groups['h'].Value
    $accepted = [Collections.Generic.List[string]]::new(); $accepted.Add($approvedHash)
    foreach ($fx in [regex]::Matches($text, '(?m)^Spec fix:[ \t]*(?<p>\S+)[ \t]+sha256[ \t]+(?<o>[0-9a-f]{64})[ \t]*->[ \t]*(?<n>[0-9a-f]{64}):[ \t]*(?<r>.*)$') | Where-Object { $_.Index -gt $agreed.Index }) {
        if ($accepted.Contains($fx.Groups['o'].Value)) { $accepted.Add($fx.Groups['n'].Value); $legacyFixes += @{ path = $fx.Groups['p'].Value; from = $fx.Groups['o'].Value; to = $fx.Groups['n'].Value; reason = $fx.Groups['r'].Value.Trim() } }
    }
}
$file = Resolve-SpecPath '.' $approvedPath
if (-not $file) { Write-Error "The approved spec $approvedPath is missing."; exit 1 }
$rel = [IO.Path]::GetRelativePath((Get-Location), $file).Replace('\', '/')
$new = Get-TextHash $file
if ($accepted.Contains($new)) { "the spec is a version the operator's approval already covers; nothing to record"; exit 0 }
$from = $accepted[-1]
# The text of that version, from git: any commit of this file, or of the path it was approved at, with that fingerprint.
$old = $null
foreach ($p in @($rel, $approvedPath) | Select-Object -Unique) {
    foreach ($c in @(git rev-list --all -- $p 2>$null)) {
        $blob = git show "${c}:$p" 2>$null
        if ($LASTEXITCODE -ne 0) { continue }
        $t = (($blob -join "`n") + "`n")
        foreach ($cand in @($t, $t.TrimEnd("`n"))) {
            $h = ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($cand)))).ToLowerInvariant()
            if ($accepted.Contains($h)) { $old = $cand; $from = $h; break }
        }
        if ($old) { break }
    }
    if ($old) { break }
}
# In "artifacts" mode the approved text is in the version history of the spec's artifact on the issue.
if (-not $old -and (Get-ItemDocsMode '.') -eq 'artifacts') {
    $folder = Get-ItemFolder '.' $id
    $inFolder = if ($folder) { [IO.Path]::GetRelativePath($folder, $file).Replace('\', '/') } else { Split-Path $file -Leaf }
    foreach ($body in @(Get-ItemArtifactVersions '.' $id $inFolder)) {
        $t = ($body -replace "`r`n", "`n").TrimEnd("`n")
        foreach ($cand in @("$t`n", $t)) {
            $h = ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($cand)))).ToLowerInvariant()
            if ($accepted.Contains($h)) { $old = $cand; $from = $h; break }
        }
        if ($old) { break }
    }
}
if (-not $old) { Write-Error "The approved text of $rel is not in git or in its artifact's history, so the fix cannot be measured. Commit the approved version before fixing it, or get the operator's approval of the new version."; exit 1 }
$newText = (Get-Content $file -Raw) -replace "`r`n", "`n"
# A small fix never changes what is built, whatever its size (Hub #563): the item's paths, its permanent names or its
# vertical slice.
$changed = & (Get-Module Workflow) { param($o, $n) Get-BuildTermsChange $o $n } $old $newText
if ($Reviewed) {
    $why = Get-SpecChangeProblem '.' $file 'nothing for people'
    if ($why) { Write-Error "Not recorded: $why."; exit 1 }
    $changed = @("$changed" -split ', ' | Where-Object { $_ -and $_ -ne 'paths' }) -join ', '
}
if ($changed) { Write-Error "This is not a small fix: it changes the spec's $changed, which changes what is built. Present the spec to the operator again as a DECISION."; exit 1 }
$apWhy = & (Get-Module Workflow) { param($t) Get-ApprovalLineProblem $t } $newText
if ($apWhy) { Write-Error "Not recorded: the spec $apWhy."; exit 1 }
$a = @($old -split "`n"); $b = @($newText -split "`n")
$diff = @(Compare-Object $a $b)
$chars = ($diff | ForEach-Object { "$($_.InputObject)".Length } | Measure-Object -Sum).Sum
$onlyWording = & (Get-Module Workflow) { param($o, $n) Test-OnlyApprovalWordingRemoved $o $n } $old $newText
if (-not $onlyWording -and -not $Reviewed -and ($diff.Count -gt $MaxLines -or $chars -gt $MaxChars)) { Write-Error "This is not a small fix: $($diff.Count) changed lines, $chars characters (at most $MaxLines and $MaxChars). If it changes nothing people see or do, have a separate reviewer confirm that and run this with -Reviewed; otherwise present the spec to the operator again."; exit 1 }
if (-not $stored) {
    # Carry the in-flight approval from the legacy lines into board state, so it and this fix are kept together.
    Set-StoredSpecApproval '.' $id (Get-SpecAgreed $text) $approvedPath $approvedHash $legacyFixes @()
}
Add-StoredSpecFix '.' $id $rel $from $new $Reason.Trim()
if ($onlyWording) { "approval wording removed ($($diff.Count) lines); nothing built changes, so the operator's approval stands" }
else { "$(if ($Reviewed) { "reviewed change" } else { "small fix" }) recorded ($($diff.Count) lines, $chars characters); the operator's approval stands" }
exit 0
