# Runs the repo's end-to-end proof (its "e2eProof" command in .specify/memory/workflow.json) for the current item, as a
# workflow step before the pull request is opened (#266). The proof command records itself with record-proof.ps1 on
# the commit it ran on. A repo with no e2eProof command has nothing to run, and the step passes.
# Inside a workflow run (wf-run.ps1) the scenarios are not run: they need the worker's sign-ins (az login), which a run
# step has not got. The step passes when a proof is already recorded for the head commit, and otherwise stops the run
# and hands the scenarios to the worker, who runs them signed in and resumes the run (the operator, 2026-12-14).
#   pwsh .specify/extensions/engineering-checks/scripts/run-proof.ps1
param([string]$Root = '.')
$ErrorActionPreference = 'Stop'
$wf = Join-Path $Root '.specify/memory/workflow.json'
$cmd = if (Test-Path $wf) { $j = Get-Content $wf -Raw | ConvertFrom-Json; if ($j.PSObject.Properties['e2eProof']) { "$($j.e2eProof)" } else { '' } } else { '' }
if (-not $cmd) { 'no e2eProof command in this repo: nothing to run'; exit 0 }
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
    if ($p -and "$($p['sha'])" -eq $sha) { "end-to-end proof already recorded for #$id on $($sha.Substring(0, 8))"; exit 0 }
    Write-Error "the end-to-end scenarios are the worker's: a run step has not got its sign-ins. In the worker's session, sign in (az login), commit, run: $cmd ; then resume this run with wf-run.ps1 -Resume <run id>"
    exit 1
}
Push-Location $Root
try { & pwsh -NoProfile -Command $cmd; $code = $LASTEXITCODE } finally { Pop-Location }
if ($code -ne 0) { Write-Error "the end-to-end proof failed (exit $code): fix the change and run the step again"; exit 1 }
exit 0
