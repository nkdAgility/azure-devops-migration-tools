# Runs the repo's end-to-end proof (its "e2eProof" command in .specify/memory/workflow.json) for the current item, as a
# workflow step before the pull request is opened (#266). The proof command records itself with record-proof.ps1 on
# the commit it ran on. A repo with no e2eProof command has nothing to run, and the step passes.
# Inside a workflow run (wf-run.ps1) the scenarios are not run: they need the worker's sign-ins (az login), which a run
# step has not got. The step passes when a proof is already recorded for the head commit, and otherwise stops the run
# and hands the scenarios to the worker, who runs them signed in and resumes the run (the operator, 2026-12-14).
#   pwsh .specify/extensions/workflow-gates/scripts/run-proof.ps1
param([string]$Root = '.')
$ErrorActionPreference = 'Stop'
$wf = Join-Path $Root '.specify/memory/workflow.json'
$cmd = if (Test-Path $wf) { $j = Get-Content $wf -Raw | ConvertFrom-Json; if ($j.PSObject.Properties['e2eProof']) { "$($j.e2eProof)" } else { '' } } else { '' }
if (-not $cmd) { 'no e2eProof command in this repo: nothing to run'; exit 0 }
# Only a code change needs a proof: an item whose whole change is docs, text or records has none to run.
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$head0 = "$(git -C $Root rev-parse HEAD 2>$null)".Trim()
$base0 = "$(git -C $Root merge-base origin/main $head0 2>$null)".Trim()
if ($base0 -and (Test-NoCodeChange $Root $base0 $head0 $j)) { 'no code changed on this branch (only docs, text, records, comments or layout): no end-to-end proof needed'; exit 0 }
# A proof already recorded stands while no code has changed since it; code-changed.ps1 decides, asking a fresh agent
# when the deterministic check cannot tell.
$cur0 = Join-Path $Root '.specify/items/current.json'
$id0 = if (Test-Path $cur0) { "$((Get-Content $cur0 -Raw | ConvertFrom-Json).number)" } else { '' }
if ($id0) {
    $p0 = & (Get-Module Workflow) { param($r, $i) $script:StoreRoot = $r; Get-StoredProof $i } (Resolve-Path $Root).Path $id0
    if ($p0 -and "$($p0['sha'])" -and -not ($p0.Contains('full') -and -not $p0['full'])) {
        $said = & pwsh -NoProfile -File (Join-Path $PSScriptRoot 'code-changed.ps1') -From "$($p0['sha'])" -To $head0 -Root $Root 2>&1
        if ($LASTEXITCODE -eq 0) { "end-to-end proof for #$id0 stands: $said"; exit 0 }
        "$said"
    }
}
# The full tests run once, at the end: not while a review is still to report or has an open blocker.
if ($id0 -and -not $env:NKDA_PROOF_RUNNING -and ($why = Get-FullTestsHold $Root $id0 $head0 (Get-WorkflowConfig -Root $Root))) { [Console]::Error.WriteLine("refused: $why"); exit 1 }
if ($env:SPECKIT_INTEGRATION_CLAUDE_EXTRA_ARGS) {
    $cur = Join-Path $Root '.specify/items/current.json'
    $id = if (Test-Path $cur) { "$((Get-Content $cur -Raw | ConvertFrom-Json).number)" } else { '' }
    $sha = "$(git -C $Root rev-parse HEAD 2>$null)".Trim()
    $p = $null
    if ($id) {
        Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
        $full = (Resolve-Path $Root).Path
        $p = & (Get-Module Workflow) { param($r, $i) $script:StoreRoot = $r; Get-StoredProof $i } $full $id
    }
    if ($p -and ("$($p['sha'])" -eq $sha -or (Test-NoCodeChange $Root "$($p['sha'])" $sha $j))) { "end-to-end proof recorded for #$id on $("$($p['sha'])".Substring(0, 8)); no code has changed since"; exit 0 }
    Write-Error "the end-to-end scenarios are the worker's: a run step has not got its sign-ins. In the worker's session, sign in (az login), commit, run: $cmd ; then resume this run with wf-run.ps1 -Resume <run id>"
    exit 1
}
Push-Location $Root
# One full browser run at a time on this computer: two at once slow each other down and time out. A run whose holder died
# gives its place up. A proof command that calls this script again is already inside its own place.
$lock = $null
try {
    if (-not $env:NKDA_PROOF_RUNNING) {
        $lock = [Threading.Mutex]::new($false, $(if ($env:NKDA_PROOF_LOCK) { $env:NKDA_PROOF_LOCK } else { 'Global\nkda-e2e-proof' }))
        $mine = try { $lock.WaitOne(0) } catch [Threading.AbandonedMutexException] { $true }
        if (-not $mine) { 'waiting: another full browser run is under way on this computer' }
        while (-not $mine) { $mine = try { $lock.WaitOne(60000) } catch [Threading.AbandonedMutexException] { $true } }
        $env:NKDA_PROOF_RUNNING = '1'
    }
    & pwsh -NoProfile -Command $cmd; $code = $LASTEXITCODE
} finally {
    if ($lock) { Remove-Item env:NKDA_PROOF_RUNNING -ErrorAction SilentlyContinue; try { $lock.ReleaseMutex() } catch { }; $lock.Dispose() }
    Pop-Location
}
if ($id0 -and -not $env:NKDA_PROOF_RUNNING) { Set-StoredItemValue $Root $id0 'fullTestsFailed' $(if ($code -ne 0) { $head0 } else { $null }) }
if ($code -ne 0) { Write-Error "the end-to-end proof failed (exit $code): fix the change and run the step again"; exit 1 }
# A proof command that does not record itself (GameKnights' Build.ps1, say) is recorded here, so it stands until code changes.
if ($id0) {
    $p1 = & (Get-Module Workflow) { param($r, $i) $script:StoreRoot = $r; Get-StoredProof $i } (Resolve-Path $Root).Path $id0
    if (-not $p1 -or "$($p1['sha'])" -ne $head0) { & pwsh -NoProfile -File (Join-Path $PSScriptRoot 'record-proof.ps1') -Id $id0 -Summary "run-proof.ps1: $cmd passed" -Root $Root }
}
exit 0
