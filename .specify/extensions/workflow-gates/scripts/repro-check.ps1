# The simple workflow's bug policy: a named test fails on main before the bug is built. Reads "Repro test: <command>"
# from the item record and runs it in a temporary worktree of <base>; passes only when the command fails there.
param([Parameter(Mandatory)]$Id, [string]$Root = '.', [string]$Base = 'origin/main')
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$Id = "$Id".TrimStart('#')
$rec = Get-ItemRecordPath $Root $Id
$t = if (Test-Path $rec) { Get-Content $rec -Raw } else { '' }
$m = [regex]::Match($t, '(?m)^Repro test:[ \t]*(\S.*?)\s*$')
if (-not $m.Success) { "no 'Repro test: <command>' line in $rec"; exit 1 }
$cmd = $m.Groups[1].Value.Trim('`')
$wt = Join-Path ([IO.Path]::GetTempPath()) "nkda-repro-$Id-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
git -C $Root worktree add --detach $wt $Base 2>&1 | Out-Null
if ($LASTEXITCODE -ne 0) { "cannot check out $Base"; exit 1 }
try {
    Push-Location $wt
    & pwsh -NoProfile -Command $cmd
    $code = $LASTEXITCODE
} finally { Pop-Location; git -C $Root worktree remove --force $wt 2>&1 | Out-Null }
if ($code -eq 0) { "the repro test passes on ${Base}: it does not show the bug"; exit 1 }
"the repro test fails on $Base (exit $code), as it should"
exit 0
