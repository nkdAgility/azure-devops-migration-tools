# Records a passed end-to-end harness run against the commit it ran on (#266). Called by the repo's proof command
# (its "e2eProof" in .specify/memory/workflow.json) when every scenario it ran passed; the move to In review,
# pr-ready.ps1 and merge.ps1 need a proof for the pull request's head commit.
#   pwsh .specify/extensions/engineering-checks/scripts/record-proof.ps1 [-Id <n>] -Summary "<what ran>"
param([int]$Id, [Parameter(Mandatory)][string]$Summary, [string]$Root = '.')
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
if (-not $Id) {
    $cur = Join-Path $Root '.specify/items/current.json'
    if (Test-Path $cur) { $Id = [int](Get-Content $cur -Raw | ConvertFrom-Json).number }
}
if (-not $Id) { Write-Error 'name the item: record-proof.ps1 -Id <n>'; exit 1 }
# A proof stands for a commit only if what ran was that commit: no uncommitted change to tracked files.
$dirty = @(git -C $Root status --porcelain --untracked-files=no 2>$null | Where-Object { $_ })
if ($dirty.Count) { Write-Error "uncommitted changes ($(@($dirty | Select-Object -First 3) -join '; ')): the proof does not stand for a commit, so it is not recorded. Commit, then run the proof again."; exit 1 }
$sha = "$(git -C $Root rev-parse HEAD)".Trim()
$full = (Resolve-Path $Root).Path
# A targeted run (proof-targeted.ps1) ran only some tests: proof-targeted.ps1 keeps it as a targeted run, never as the proof.
if ($env:NKDA_PROOF_TARGETED) { "targeted run on $($sha.Substring(0, 8)): not recorded as the proof"; exit 0 }
& (Get-Module Workflow) { param($r, $i, $h, $m) $script:StoreRoot = $r; Set-StoredProof $i $h $m } $full $Id $sha $Summary
"end-to-end proof recorded for #$Id on $($sha.Substring(0, 8))"
exit 0
