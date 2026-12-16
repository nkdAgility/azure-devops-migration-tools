# A Bug's reproduction (#37): runs the "Repro test: <command>" line of the item record in the item's own worktree
# (-Root), before the branch has any commit ahead of origin/main, and passes only when the command fails there.
# It records what ran (Set-StoredRepro: command, main commit, exit code, failing output, commits ahead) and writes
# the commit into the record's 'Reproduction' section, so the reproRun check can pass.
#   pwsh .specify/extensions/workflow-gates/scripts/repro-check.ps1 -Id <n>
param([Parameter(Mandatory)]$Id, [string]$Root = '.', [string]$Base = 'origin/main')
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$Id = "$Id".TrimStart('#')
$full = (Resolve-Path $Root).Path
$rec = Get-ItemRecordPath $full $Id
$t = if ($rec -and (Test-Path $rec)) { Get-Content $rec -Raw } else { '' }
$m = [regex]::Match($t, '(?m)^Repro test:[ \t]*(\S.*?)\s*$')
if (-not $m.Success) { "no 'Repro test: <command>' line in the item record: add one naming the test that shows the bug, then run repro-check.ps1 -Id $Id again"; exit 1 }
$cmd = $m.Groups[1].Value.Trim('`')
git -C $full rev-parse --verify --quiet $Base 2>$null | Out-Null
if ($LASTEXITCODE -ne 0) { "cannot read ${Base}: run 'git fetch origin', then repro-check.ps1 -Id $Id again"; exit 1 }
$ahead = [int]"$(git -C $full rev-list --count "$Base..HEAD")".Trim()
if ($ahead -ne 0) { "the branch has $ahead commit(s) ahead of ${Base}: the reproduction runs before any are made (run it in a fresh worktree of the item on $Base)"; exit 1 }
$sha = "$(git -C $full rev-parse HEAD)".Trim()
Push-Location $full
try { $out = @(& pwsh -NoProfile -Command $cmd 2>&1 | ForEach-Object { "$_" }); $code = $LASTEXITCODE } finally { Pop-Location }
$tail = (@($out | Select-Object -Last 40) -join "`n").Trim()
if ($code -eq 0) { "the repro test passes on $($sha.Substring(0, 7)): it does not show the bug; nothing recorded"; exit 1 }
& (Get-Module Workflow) { param($r, $i, $c, $s, $e, $o, $a) $script:StoreRoot = $r; Set-StoredRepro $i $c $s $e $o $a } $full $Id $cmd $sha $code $tail $ahead
# The record's 'Reproduction' section names what ran and the commit it ran on; other lines in it are kept.
$facts = @("Command: $cmd", "Commit: $sha", "Exit: $code")
$nl = if ($t -match "`r`n") { "`r`n" } else { "`n" }
$sec = [regex]::Match($t, '(?ms)^## Reproduction[ \t]*\r?\n(?<b>.*?)(?=^## |\z)')
if ($sec.Success) {
    $kept = @(($sec.Groups['b'].Value -split '\r?\n') | Where-Object { $_ -notmatch '^(Command|Commit|Exit):' })
    $body = (@($facts) + @($kept)) -join $nl
    $t = $t.Substring(0, $sec.Groups['b'].Index) + $body.TrimEnd() + $nl + $nl + $t.Substring($sec.Groups['b'].Index + $sec.Groups['b'].Length)
} else { $t = $t.TrimEnd() + $nl + $nl + "## Reproduction$nl$nl" + ($facts -join $nl) + $nl }
[IO.File]::WriteAllText($rec, $t)
"the repro test fails on $($sha.Substring(0, 7)) (exit $code), as it should; recorded, and written to the record's Reproduction section"
exit 0
