# Runs the rerun-3326 proof twice: with main's build, which must show the fault, then with this branch's build, which
# must pass. Main is built in a temporary worktree this script makes and removes. Prints both exit codes.
# Exit 0 only when main's run fails in rerun-3326 itself (not in giving pool projects back) and the branch's run passes.
param([string]$Base = 'origin/main')
$ErrorActionPreference = 'Stop'
$repo = (git rev-parse --show-toplevel).Trim()
$wt = Join-Path ([IO.Path]::GetTempPath()) "amt3326-main-$([Guid]::NewGuid().ToString('N').Substring(0, 8))"
git worktree add --detach $wt $Base | Out-Null
try {
    dotnet build (Join-Path $wt 'src/MigrationTools.ConsoleFull') -v q
    if ($LASTEXITCODE -ne 0) { Write-Error "building $Base failed"; exit 1 }
    $env:AMTE2E_BUILD_OUTPUT = Join-Path $wt 'src\MigrationTools.ConsoleFull\bin\Debug\net472'
    pwsh -NoProfile -File (Join-Path $repo '.specify/memory/proof.ps1') -Only rerun-3326 *>&1 | Tee-Object -Variable mainLines
    $mainExit = $LASTEXITCODE
} finally {
    Remove-Item Env:AMTE2E_BUILD_OUTPUT -ErrorAction SilentlyContinue
}
pwsh -NoProfile -File (Join-Path $repo '.specify/memory/proof.ps1') -Only rerun-3326 *>&1 | Tee-Object -Variable branchLines
$branchExit = $LASTEXITCODE
git worktree remove --force $wt
$mainText = ($mainLines | Out-String)
$mainShowsFault = $mainExit -ne 0 -and $mainText -match 'end-to-end proof failed: rerun-3326' -and $mainText -notmatch 'NOT RELEASED'
"main ($Base): exit $mainExit$(if ($mainShowsFault) { ', shows the fault' } else { ', does NOT show the fault' })"
"branch: exit $branchExit"
if ($mainShowsFault -and $branchExit -eq 0) { 'PASS main shows the fault and the branch fixes it'; exit 0 }
'FAIL main must fail in rerun-3326 and the branch must pass'; exit 1
