# The real-system proof for Output Done, on the test organisations. Needs `az login` (or AMT_TEST_PAT) for the test
# orgs, and a build of MigrationTools.ConsoleFull (AMTE2E_BUILD_OUTPUT, else src/MigrationTools.ConsoleFull/bin/Debug/net472).
#
# The harness and ADMT's scenarios live in https://github.com/nkdAgility/azure-devops-migration-e2e-scenarios and are
# loaded by tools/Use-E2EScenarios.ps1 at its pinned version (or from a clone named by AMTE2E_SCENARIOS_PATH). This
# script decides which scenarios this change needs, runs them through the harness (which leases scratch projects from
# the pool, seeds, migrates, asserts and gives them back), then records the proof against this commit.
param([string]$RunId, [string]$Item, [switch]$All, [string]$Base = 'origin/main',
    # Run only these scenarios, whatever the change touches.
    [string[]]$Only)
$ErrorActionPreference = 'Stop'
$Only = @($Only | ForEach-Object { $_ -split ',' } | Where-Object { $_ })
if (-not $Item -and (Test-Path .specify/items/current.json)) { $Item = "$((Get-Content .specify/items/current.json -Raw | ConvertFrom-Json).number)" }
if (-not $Item) { Write-Error 'no item: pass -Item <issue number>, or run from an item worktree'; exit 1 }

. (Join-Path $PWD 'tools/Use-E2EScenarios.ps1')
$scenarios = @(Get-E2EScenario -Adapter admt)
$runnable = @($scenarios | Where-Object Runnable | ForEach-Object Name)

# Which scenarios this change needs: the smoke set, and every scenario whose config names a processor, tool or field
# map that a changed file is named after (for example TfsWorkItemMigrationProcessor.cs). A changed product file that no
# scenario names runs them all, since nothing says which it affects. -All runs them all.
$smoke = @('wicore')
$changed = @(git diff --name-only "$Base...HEAD"; git diff --name-only; git diff --name-only --cached) | Where-Object { $_ } | Sort-Object -Unique
if ($LASTEXITCODE -ne 0) { Write-Error "git diff against $Base failed; the change is not known"; exit 1 }
$wf = Get-Content .specify/memory/workflow.json -Raw | ConvertFrom-Json
$productPaths = @(if ($wf.PSObject.Properties['productPaths']) { $wf.productPaths } else { 'src/' }) | ForEach-Object { $_.Replace('\', '/').TrimStart('/') }
$product = @($changed | Where-Object { $p = $_; $productPaths | Where-Object { $p.StartsWith($_.TrimEnd('/') + '/', [StringComparison]::OrdinalIgnoreCase) -or $p -ieq $_.TrimEnd('/') } })
$namesOf = @{}
foreach ($s in $scenarios) {
    $txt = (Get-ChildItem $s.Path -Filter *.json | ForEach-Object { Get-Content $_.FullName -Raw }) -join "`n"
    $namesOf[$s.Name] = @([regex]::Matches($txt, '"(\w+(Processor|Tool|Map|FieldMap|Enricher))"') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
}
# Where each named processor or tool lives: the folders of the source files named after it.
$where = @{}
foreach ($src in (git ls-files 'src/*.cs')) { $n = [IO.Path]::GetFileNameWithoutExtension($src); if (-not $where[$n]) { $where[$n] = @() }; $where[$n] += (Split-Path $src -Parent).Replace('\', '/') }
$why = @{}
foreach ($n in $smoke) { $why[$n] = 'smoke' }
$runAll = [bool]$All
if ($All) { $reasonAll = '-All' }
foreach ($p in $product) {
    # Tests change no behaviour a migration shows.
    if ($p -match '^src/[^/]*\.Tests/' -or $p -match '\.Tests\.ps1$') { continue }
    $stem = [IO.Path]::GetFileNameWithoutExtension($p)
    $hits = @($namesOf.Keys | Where-Object { $namesOf[$_] -contains $stem }); $how = "uses $stem"
    # Not named itself: the scenarios that use a processor or tool in the same folder, else in the same project.
    if (-not $hits) { $dir = (Split-Path $p -Parent).Replace('\', '/'); $hits = @($namesOf.Keys | Where-Object { @($namesOf[$_] | Where-Object { $where[$_] -contains $dir }).Count }); $how = "uses a processor or tool next to $stem" }
    if (-not $hits) { $proj = ($p -split '/')[0..1] -join '/'; $hits = @($namesOf.Keys | Where-Object { @($namesOf[$_] | Where-Object { @($where[$_] | Where-Object { $_ -eq $proj -or $_ -like "$proj/*" }).Count }).Count }); $how = "uses a processor or tool in $proj" }
    if (-not $hits) { $runAll = $true; $reasonAll = "$p is near no processor or tool a scenario uses"; continue }
    foreach ($h in $hits) { if (-not $why[$h]) { $why[$h] = $how } }
}
if (-not $runAll) { foreach ($k in @($why.Keys)) { if ($runnable -notcontains $k) { $why.Remove($k) } } }
if ($Only) {
    # A name asked for that cannot run fails here, before anything runs.
    $unknown = @($Only | Where-Object { $runnable -notcontains $_ })
    if ($unknown) { Write-Error "-Only names scenarios that cannot run (no folder with seed.ps1, assert.ps1 and config.json): $($unknown -join ', '). Runnable: $($runnable -join ', ')"; exit 1 }
    $runAll = $false; $why = @{}; foreach ($n in $Only) { $why[$n] = 'asked for (-Only)' }
}
if ($runAll) { "== running all $($runnable.Count) runnable scenarios: $reasonAll" } else { "== running $($why.Count) scenario(s):"; $why.Keys | Sort-Object | ForEach-Object { "   $_ ($($why[$_]))" } }

$build = if ($env:AMTE2E_BUILD_OUTPUT) { $env:AMTE2E_BUILD_OUTPUT } else { Join-Path $PWD 'src/MigrationTools.ConsoleFull/bin/Debug/net472' }
if (-not (Test-Path (Join-Path $build 'devopsmigration.exe'))) { Write-Error "Build MigrationTools.ConsoleFull first: $build"; exit 1 }
$run = @{ BuildOutput = $build; Item = $Item }
if ($RunId) { $run.RunId = $RunId }
if ($runAll) { $run.All = $true } else { $run.Scenario = @($why.Keys | Sort-Object) }
$out = [Collections.Generic.List[string]]::new()
try { Invoke-E2EScenario @run *>&1 | ForEach-Object { $line = "$_"; $out.Add($line); $line } }
catch { Write-Error "end-to-end proof failed: $($_.Exception.Message)"; exit 1 }

$results = ($out | Select-String -Pattern 'results in (.+)$' | Select-Object -Last 1).Matches.Groups[1].Value
$ran = if ($runAll) { $runnable } else { @($why.Keys | Sort-Object) }
# Recorded against the commit it ran on: the move to In review, pr-ready.ps1 and merge.ps1 need it for the head.
& pwsh -NoProfile -File .specify/extensions/workflow-gates/scripts/record-proof.ps1 -Id $Item -Summary "passed: $($ran -join ', '); results in $results"
if ($LASTEXITCODE -ne 0) { Write-Error "the proof passed but could not be recorded"; exit 1 }
exit 0
