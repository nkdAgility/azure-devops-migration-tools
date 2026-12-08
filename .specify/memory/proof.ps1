# The real-system proof for Output Done, on the test organisations (tools/e2e; see "Validating Changes End to
# End" in platform/specs/architecture.md). Needs `az login` (or AMT_TEST_PAT) for the test orgs.
#
# Every scenario this change needs (see below; -All for every one) that has a seed, a config and an assert is run in scratch projects of its own, never in the
# projects the automated tests use: seed the scratch projects, run the migration with the config re-pointed at
# them, then run the scenario's assertions. Fails if any seed, migration or assertion fails.
# Scenarios without an assert are listed as not covered. Projects come from the scratch project pool (#3342): each
# scenario's projects are given back (cleared and renamed back) before the next scenario and in a finally, and the
# pool slots used are listed at the end. After each give-back the run's own scratch processes (and its -fresh project,
# destroyed where Azure DevOps allows) are deleted with Remove-E2EObjects.ps1 -Prefix amte2e-<item>-p<run>- -SkipFields,
# which touches no field (#3278, #3389). Before it creates anything, the proof removes what runs at least 36 hours old
# left (Remove-E2EObjects.ps1 -OlderThanHours 36 -SkipFields, #3389): a hard-killed run never reaches its finally.
# The run id ends in six random hex digits, and a run id already in use is refused at the start, so two runs do not
# share names. Deletion does not rely on that: releasePool deletes only the projects this invocation recorded making.
# The run id starts with its start time (MMddHHmm); a -RunId whose first 8 digits are not that is refused, since the
# sweep reads them as the run's date.
param([string]$RunId = "$(Get-Date -Format 'MMddHHmm')$([Guid]::NewGuid().ToString('N').Substring(0, 6))", [string]$Item, [switch]$All, [string]$Base = 'origin/main',
    # Run only these scenarios, whatever the change touches (used by tools/e2e/Test-E2EPool.ps1 -Case Scenario).
    [string[]]$Only)
$ErrorActionPreference = 'Stop'
# Every object a run creates is named amte2e-<item>-p<run>-..., so each worker can find and remove its own.
if (-not $Item -and (Test-Path .specify/items/current.json)) { $Item = "$((Get-Content .specify/items/current.json -Raw | ConvertFrom-Json).number)" }
if (-not $Item) { Write-Error 'no item: pass -Item <issue number>, or run from an item worktree'; exit 1 }

# Which scenarios this change needs: the smoke set, every scenario whose folder the change touches, and every
# scenario whose config names a processor, tool or field map that a changed file is named after (for example
# TfsWorkItemMigrationProcessor.cs). A changed product file that no scenario names, or a change to the harness
# itself (tools/e2e outside scenarios/), runs them all, since nothing says which it affects. -All runs them all.
$smoke = @('wicore')
$changed = @(git diff --name-only "$Base...HEAD"; git diff --name-only; git diff --name-only --cached) | Where-Object { $_ } | Sort-Object -Unique
if ($LASTEXITCODE -ne 0) { Write-Error "git diff against $Base failed; the change is not known"; exit 1 }
$wf = Get-Content .specify/memory/workflow.json -Raw | ConvertFrom-Json
$productPaths = @(if ($wf.PSObject.Properties['productPaths']) { $wf.productPaths } else { 'src/' }) | ForEach-Object { $_.Replace('\', '/').TrimStart('/') }
$product = @($changed | Where-Object { $p = $_; $productPaths | Where-Object { $p.StartsWith($_.TrimEnd('/') + '/', [StringComparison]::OrdinalIgnoreCase) -or $p -ieq $_.TrimEnd('/') } })
$namesOf = @{}
foreach ($d in Get-ChildItem tools/e2e/scenarios -Directory) {
    $txt = (Get-ChildItem $d.FullName -Filter *.json | ForEach-Object { Get-Content $_.FullName -Raw }) -join "`n"
    $namesOf[$d.Name] = @([regex]::Matches($txt, '"(\w+(Processor|Tool|Map|FieldMap|Enricher))"') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
}
# Where each named processor or tool lives: the folders of the source files named after it.
$where = @{}
foreach ($src in (git ls-files 'src/*.cs')) { $n = [IO.Path]::GetFileNameWithoutExtension($src); if (-not $where[$n]) { $where[$n] = @() }; $where[$n] += (Split-Path $src -Parent).Replace('\', '/') }
$why = @{}
foreach ($n in $smoke) { $why[$n] = 'smoke' }
$runAll = [bool]$All
if ($All) { $reasonAll = '-All' }
foreach ($p in $product) {
    # Tests change no behaviour a migration shows: unit test projects and the harness's own Pester tests.
    if ($p -match '^src/[^/]*\.Tests/' -or $p -match '\.Tests\.ps1$') { continue }
    if ($p -match '^tools/e2e/scenarios/([^/]+)/') { $why[$Matches[1]] = "its folder changed ($p)"; continue }
    if ($p -like 'tools/e2e/*') { if ($p -match '\.(ps1|psm1|psd1|json)$') { $runAll = $true; $reasonAll = "the harness changed ($p)" }; continue }
    $stem = [IO.Path]::GetFileNameWithoutExtension($p)
    $hits = @($namesOf.Keys | Where-Object { $namesOf[$_] -contains $stem }); $how = "uses $stem"
    # Not named itself: the scenarios that use a processor or tool in the same folder, else in the same project.
    if (-not $hits) { $dir = (Split-Path $p -Parent).Replace('\', '/'); $hits = @($namesOf.Keys | Where-Object { @($namesOf[$_] | Where-Object { $where[$_] -contains $dir }).Count }); $how = "uses a processor or tool next to $stem" }
    if (-not $hits) { $proj = ($p -split '/')[0..1] -join '/'; $hits = @($namesOf.Keys | Where-Object { @($namesOf[$_] | Where-Object { @($where[$_] | Where-Object { $_ -eq $proj -or $_ -like "$proj/*" }).Count }).Count }); $how = "uses a processor or tool in $proj" }
    if (-not $hits) { $runAll = $true; $reasonAll = "$p is near no processor or tool a scenario uses"; continue }
    foreach ($h in $hits) { if (-not $why[$h]) { $why[$h] = $how } }
}
# Only scenarios with a seed, a config and an assert can run; the list says what will actually run.
$runnable = @(Get-ChildItem tools/e2e/scenarios -Directory | Where-Object { (Test-Path (Join-Path $_.FullName 'seed.ps1')) -and (Test-Path (Join-Path $_.FullName 'assert.ps1')) -and (Test-Path (Join-Path $_.FullName 'config.json')) } | ForEach-Object Name)
if (-not $runAll) { foreach ($k in @($why.Keys)) { if ($runnable -notcontains $k) { $why.Remove($k) } } }
if ($Only) {
    # A name asked for that cannot run (mistyped, or without a seed, config and assert) fails here, before anything runs,
    # so a run never reports success while silently skipping a scenario it was asked for.
    $unknown = @($Only | Where-Object { $runnable -notcontains $_ })
    if ($unknown) { Write-Error "-Only names scenarios that cannot run (no folder with seed.ps1, assert.ps1 and config.json): $($unknown -join ', '). Runnable: $($runnable -join ', ')"; exit 1 }
    $runAll = $false; $why = @{}; foreach ($n in $Only) { $why[$n] = 'asked for (-Only)' }
}
if ($runAll) { "== running all $($runnable.Count) runnable scenarios: $reasonAll" } else { "== running $($why.Count) scenario(s):"; $why.Keys | Sort-Object | ForEach-Object { "   $_ ($($why[$_]))" } }

# Proofs in different worktrees run side by side; two in the same worktree would overwrite each other's scenario
# state files (tools/e2e/scenarios/*/state.local.json), so a second one here is refused at once (Martin, #3351).
# The file is held open for the whole run and the OS lets go of it when this process ends, however it ends.
$worktreeKey = [BitConverter]::ToString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes((Get-Location).Path.ToLowerInvariant()))).Replace('-', '').Substring(0, 16)
$runningPath = Join-Path ([IO.Path]::GetTempPath()) "amte2e-proof-$worktreeKey.running"
try { $running = [IO.File]::Open($runningPath, 'OpenOrCreate', 'ReadWrite', 'None') }
catch [IO.IOException] { Write-Error "another proof is already running in this worktree ($((Get-Location).Path)); wait for it to finish, or run this one from another worktree."; exit 1 }

# One timestamped line per step, so a long run shows where it is.
$progress = { param([string]$Step) "[{0:HH:mm:ss}] {1}" -f (Get-Date), $Step }
# A seed or assert takes and reads pool projects in its own process. If Azure DevOps stayed unavailable there, its
# log ends with the pool's one line; the next scenario would fail the same way, so the proof stops with that line.
$stopIfUnavailable = { param([string]$Log)
    # Every form of the pool's line (a read that kept failing, a write that is not sent again) ends like this. A child's
    # error view can wrap the line ("     | " on each continuation), so the log is joined back before it is matched.
    $text = if (Test-Path $Log) { ((Get-Content $Log -Raw) -replace '\r?\n\s*\|\s?', ' ' -replace '\r?\n', "`n") } else { '' }
    # Some error views wrap the line with no "|" at all (OperationStopped), so the match also spans plain line breaks.
    # A path has no spaces, so a path broken across lines is joined back without one.
    $m = [regex]::Matches($text, '\b(GET|POST|PATCH|PUT|DELETE)\s+(\S+(?:\s+\S+)*?)\s+in\s+(\S+)\s+(returned\s[\s\S]*?Every lease is kept\.)') | Select-Object -Last 1
    # The exception type lives in the module (Import-Module does not export classes), so it is thrown there.
    if ($m) {
        $line = "$($m.Groups[1].Value) $($m.Groups[2].Value -replace '\s', '') in $($m.Groups[3].Value) $(($m.Groups[4].Value -replace '\s+', ' ').Trim())"
        & (Get-Module E2EAzDo) { param($msg) throw [E2EUnavailableException]::new($msg) } $line
    }
}
# Another run switching one of its own projects between processes in the same org leaves the org's process metadata
# inconsistent for a moment, and a migration reading it then fails a work item with VS402805 naming that other run's
# process (#3362; pair 16: 'amte2e-agile.Bug' in another proof's sharedsteps-3256 process). Returns the processes named
# when every failed work item failed only that way, so the proof migrates once more; otherwise nothing, and the failure
# stands. $Own holds this scenario's process ids, from its "(<id>) ready" lines: VS402805 on its own process is a real failure.
$otherRunsProcess = { param([string]$ScenarioLog)
    if (-not (Test-Path $ScenarioLog)) { return }
    $text = Get-Content $ScenarioLog -Raw
    $own = @([regex]::Matches($text, '\(([0-9a-f-]{36})\) ready') | ForEach-Object { $_.Groups[1].Value })
    $dir = [regex]::Matches($text, '(?m)^LOGS: (.+?)\s*$') | Select-Object -Last 1
    if (-not $dir -or -not (Test-Path $dir.Groups[1].Value)) { return }
    $err = @(Get-ChildItem $dir.Groups[1].Value -Filter 'migration*.log' -Recurse | Where-Object Name -notlike 'migration-errors*' | Get-Content | Where-Object { $_ -match '^\[[\d:]+ ERR\]' })
    $failedIds = @($err | ForEach-Object { if ($_ -match 'work item\(s\) could not be migrated: ([\d, ]+)') { $Matches[1] -split '[, ]+' | Where-Object { $_ } } })
    if (-not $failedIds) { return }
    $named = @{}
    foreach ($id in $failedIds) {
        $why = @($err | Where-Object { $_ -match "work item $id\b" -and $_ -match 'could not be (saved|read)' -and $_ -notmatch 'TF237121' })
        $vs = @($why | ForEach-Object { if ($_ -match "VS402805:.*?in process named (?:&apos;|')([0-9a-f-]{36})") { $Matches[1] } })
        if (-not $why -or $vs.Count -ne $why.Count -or @($vs | Where-Object { $_ -in $own }).Count) { return }
        $vs | ForEach-Object { $named[$_] = $true }
    }
    @($named.Keys)
}
# A -RunId that starts with 8 digits must be this run's start, MMddHHmm within 1 hour of now (#3389): a later proof's
# sweep reads those digits as the run's date and removes its objects once they are 36 hours old. Returns why not, or nothing.
$datedRunIdProblem = { param([string]$RunId, [datetime]$Now = (Get-Date))
    if ($RunId -notmatch '^\d{8}') { return }
    $age = Get-E2EDatedRunAge "amte2e-0-p$RunId" -Now $Now
    if ($null -eq $age -or [Math]::Abs($age.TotalHours) -gt 1) { "run id $RunId starts with 8 digits that are not this run's start (MMddHHmm within 1 hour of now, $($Now.ToString('MMddHHmm'))); a later proof would read them as the run's date. Leave -RunId out, or give one that does not start with 8 digits." }
}
# Deletes this run's own scratch processes, and destroys its -fresh project once releasePool has deleted it (#3389), with
# Remove-E2EObjects.ps1's own delete code: a process only once no project is on it, by the id it checked, "in use"
# retried. What it cannot delete is listed at the end and never fails the run; Azure DevOps unavailable stops the proof.
$removeOwn = {
    try {
        $lines = @(& (Join-Path $PWD 'tools/e2e/Remove-E2EObjects.ps1') -Organisations $poolOrgs -Prefix "amte2e-$Item-p$RunId-" -SkipFields 3>&1 | ForEach-Object { "$_" })
        foreach ($line in $lines) {
            if ($line -match '^(deleted process|destroyed recycled project) (\S+)$') { $script:notDeleted.Remove($Matches[2]); "   $line" }
            elseif ($line -match '^kept process (\S+?): (.+)$') { $script:notDeleted[$Matches[1]] = "$($Matches[1]): $($Matches[2])" }
            elseif ($line -match '^  (?:process|project) (\S+?): (.+)$') { $script:notDeleted[$Matches[1]] = "$($Matches[1]): $($Matches[2])" }
        }
        # This attempt ran to its end, so an earlier attempt's general failure no longer stands; failures it named stay.
        $script:notDeleted.Remove("amte2e-$Item-p$RunId-*")
    }
    catch {
        if ($_.Exception.GetType().Name -eq 'E2EUnavailableException') { throw }
        $script:notDeleted["amte2e-$Item-p$RunId-*"] = "amte2e-$Item-p$RunId-*: the clean-up failed: $($_.Exception.Message)"
    }
}
# Before the proof creates anything (#3389): what runs at least 36 hours old left. No proof runs that long, so none of it
# is a live run's. Its errors are logged and the proof goes on; Azure DevOps unavailable stops it, as anywhere else.
$sweepOld = {
    try { & (Join-Path $PWD 'tools/e2e/Remove-E2EObjects.ps1') -Organisations $poolOrgs -OlderThanHours 36 -SkipFields 3>&1 | ForEach-Object { "   $_" } }
    catch {
        if ($_.Exception.GetType().Name -eq 'E2EUnavailableException') { throw }
        "   the sweep of old leftovers failed, and the proof goes on: $($_.Exception.Message)"
    }
}
$unavailable = $false
$failed = @(); $notCovered = @(); $scratch = @(); $processes = @(); $used = @(); $released = @(); $notReleased = [ordered]@{}; $notDeleted = [ordered]@{}
# Projects come from the scratch project pool (#3342). Every seed this run starts takes them as this proof, so the
# proof can give back everything the run holds, after each scenario and again in the finally below.
$poolRun = "proof-$Item-$RunId"
$env:AMTE2E_POOL_OWNER = "${PID}:$poolRun"
$env:AMTE2E_POOL_ITEM = $Item
Import-Module (Join-Path $PWD 'tools/e2e/E2EAzDo.psm1') -Force -WarningAction SilentlyContinue
# How long the run and each scenario took, and how much of it was waiting (#3391): printed before the closing lines.
. (Join-Path $PWD 'tools/e2e/ProofTimings.ps1')
$work = Join-Path ([IO.Path]::GetTempPath()) "amtproof-$Item-$RunId"
New-Item -ItemType Directory -Force $work | Out-Null
# Every wait a process of this run makes is appended here (Wait-E2E), with the scenario and phase it belongs to.
$env:AMTE2E_WAITS_LOG = Join-Path $work 'waits.jsonl'
$planned = @(Get-ChildItem tools/e2e/scenarios -Directory | Where-Object { $runAll -or $why.ContainsKey($_.Name) } | ForEach-Object Name)
$timing = New-ProofTimingRun -Item $Item -RunId $RunId -Head "$(git rev-parse HEAD 2>$null)" -Work $work -Planned $planned
$lastRun = $null
$poolOrgs = @('nkdagility-adomt-source', 'nkdagility-adomt-target')
# Azure DevOps stayed unavailable (#3351): the pool's one line is the whole report, after the finally below has run.
# The timing table comes first, once a scenario was reached (an outage before then prints STOPPED: alone).
trap {
    if ($running) { $running.Dispose() }
    $stopped = $_.Exception.GetType().Name -eq 'E2EUnavailableException'
    if ($timing) { try { Complete-ProofTimings -Run $timing -Result $(if ($stopped) { 'stopped' } else { 'error' }) -WaitsPath $env:AMTE2E_WAITS_LOG } catch { } }
    if ($stopped) { "STOPPED: $($_.Exception.Message)"; exit 1 }
    break
}
# What this invocation creates outside the pool is recorded here (by pid as well as run id), so it deletes only that.
$env:AMTE2E_CREATED_LOG = Join-Path ([IO.Path]::GetTempPath()) "amte2e-created-$Item-$RunId-$PID.log"
if ($runIdProblem = & $datedRunIdProblem $RunId) { $running.Dispose(); Write-Error $runIdProblem; exit 1 }
# A run id already in use (passed again with -RunId, or drawn twice) is refused, so no two runs share a name.
$inUse = @($(foreach ($org in $poolOrgs) { @(Get-E2EProjects -Org $org -Prefix "amte2e-$Item-p$RunId-").name; @(Get-E2EProcesses -Org $org -Prefix "amte2e-$Item-p$RunId-").name }) | Where-Object { $_ })
if ($inUse) { $running.Dispose(); Write-Error "run id $RunId is already in use (found: $($inUse -join ', ')); give another -RunId"; exit 1 }
# A run id used before (its scratch objects since removed) keeps its work folder: its waits are not this run's.
# A waits file that cannot be emptied is not used, so an earlier run's waits are never read as this run's.
try { Set-Content -Path $env:AMTE2E_WAITS_LOG -Value $null -ErrorAction Stop } catch { $env:AMTE2E_WAITS_LOG = $null }
& $progress "removing what runs at least 36 hours old left"
& $sweepOld
# Renews this run's leases before each long step (migration, assertions), so they do not expire mid-scenario.
$renewPool = { foreach ($org in $poolOrgs) { foreach ($h in @(Get-E2EPoolProject -Org $org -Owner $poolRun)) { Set-E2EPoolLease $h.Id $org -Renew } } }
$releasePool = {
    # wicore-fresh's brand-new target project is deleted, the one project a run makes in the target org. Only the
    # projects this invocation recorded as it made them are deleted, checked by id, never any found by name alone.
    $freshProjects = @(if (Test-Path $env:AMTE2E_CREATED_LOG) { Get-Content $env:AMTE2E_CREATED_LOG | Where-Object { $_ -like 'nkdagility-adomt-target|*' } | Sort-Object -Unique })
    foreach ($line in $freshProjects) {
        $fOrg, $fId, $fName = $line.Split('|', 3)
        try {
            # Deleted by the recorded id, never by a fresh lookup of the name, which another run could have reused.
            if (Remove-E2EDisposableProject $fName -Org $fOrg -Id $fId) { "deleted fresh project $fOrg/$fName" }
            $rest = @(Get-Content $env:AMTE2E_CREATED_LOG | Where-Object { $_ -ne $line }); Set-Content $env:AMTE2E_CREATED_LOG $rest
        }
        catch {
            # Azure DevOps unavailable: stop here, so nothing else is given back and every lease is kept (#3351).
            if ($_.Exception.GetType().Name -eq 'E2EUnavailableException') { throw }
            $script:notReleased["fresh $fOrg/$fName"] = "NOT DELETED fresh project $fOrg/$fName`: $($_.Exception.Message)"
        }
    }
    foreach ($org in $poolOrgs) {
        $held = @(Get-E2EPoolProject -Org $org -Owner $poolRun)
        foreach ($h in $held) { $script:used += "$org/$(Format-E2EPoolName $h.Slot)" }
        foreach ($line in @(Clear-E2EPool -Org $org -Owner $poolRun)) {
            $line
            if ($line -match '^released \S+ -> (\S+)') { $script:released += "$org/$($Matches[1])" }
            # A later release of the same project clears its earlier failure; only the last failure is kept (#3359).
            Update-E2EPoolReleaseState $script:notReleased $line
        }
    }
}
try {
foreach ($d in Get-ChildItem tools/e2e/scenarios -Directory) {
    $seed = Join-Path $d.FullName 'seed.ps1'; $assert = Join-Path $d.FullName 'assert.ps1'; $config = Join-Path $d.FullName 'config.json'
    if (-not $runAll -and -not $why.ContainsKey($d.Name)) { continue }
    # wicore-fresh makes a new target project, which the target org may have no room for: it runs only behind the flag.
    if ($d.Name -eq 'wicore-fresh' -and $env:AMTE2E_FRESH_PROJECTS -ne '1') { "wicore-fresh skipped: AMTE2E_FRESH_PROJECTS is not set"; Add-ProofScenarioTiming -Run $timing -Name $d.Name -Result 'skipped' | Out-Null; continue }
    # The previous scenario's projects go back to the pool before the next one takes any, and then its scratch
    # processes are deleted, so a hard kill leaves at most one scenario's objects (#3389).
    # Both are timed as the previous scenario's give-back.
    if ($lastRun) { Set-ProofPhase -Run $timing -Name $lastRun -Phase 'giveBack' }
    & $releasePool
    & $removeOwn
    Set-ProofPhase -Run $timing
    if (-not ((Test-Path $seed) -and (Test-Path $assert) -and (Test-Path $config))) { $notCovered += $d.Name; Add-ProofScenarioTiming -Run $timing -Name $d.Name -Result 'not covered' | Out-Null; continue }
    Add-ProofScenarioTiming -Run $timing -Name $d.Name -Start | Out-Null; $lastRun = $d.Name
    # This scenario's run gets its own token, fetched now, not one left from an earlier scenario (#3362).
    $tok = Reset-E2EToken; if ($tok.Expires) { "token for $($d.Name): fetched $(Get-Date -Format HH:mm:ss), expires $($tok.Expires.ToString('HH:mm:ss')) UTC" }
    # Every named resource the seed takes (projects, and processes such as Process or NoBugProcess) gets a scratch
    # name of this run, so nothing shared is seeded or migrated into. The config is re-pointed at the same names,
    # longest value first so that "x" is not replaced inside "x-src". Each script gets only the parameters it declares.
    # A process gets a scratch name only where the proof can stand one up: one the seed creates itself, or the shared
    # baseline (amte2e-agile), which Initialize-E2EEnvironment.ps1 creates here in both test orgs before seeding.
    # Any other process the seed expects to exist keeps its shared name, and the run says so.
    $seedText = Get-Content $seed -Raw
    $defaults = [ordered]@{}
    foreach ($m in [regex]::Matches($seedText, '\[string\]\$(\w+)\s*=\s*"([^"]+)"')) { $defaults[$m.Groups[1].Value] = $m.Groups[2].Value }
    if (-not ($defaults.Contains('Src') -and $defaults.Contains('Tgt'))) { $notCovered += $d.Name; Add-ProofScenarioTiming -Run $timing -Name $d.Name -Result 'not covered' | Out-Null; continue }
    $baseline = 'amte2e-agile'
    $names = [ordered]@{}; $initialise = @()
    foreach ($k in @($defaults.Keys)) {
        $scratchName = "amte2e-$Item-p$RunId-$($d.Name)-$($k.ToLower())"
        if ($k -notmatch 'Process$') { $names[$k] = $scratchName; continue }
        if ($seedText -match "New-E2E\w*Process[^\n]*\`$$k\b") { $names[$k] = $scratchName }
        elseif ($defaults[$k] -eq $baseline) { $names[$k] = $scratchName; $initialise += $scratchName }
        else { "   $k keeps the shared process $($defaults[$k]): the seed expects it to exist and the proof cannot create it"; $defaults.Remove($k) }
    }
    $scratch += $names.Values
    $processes += @($names.Keys | Where-Object { $_ -match 'Process$' } | ForEach-Object { $names[$_] })
    # Projects come from the pool and are named by their slot in the summary; only scratch processes are named here.
    $procKeys = @($names.Keys | Where-Object { $_ -match 'Process$' })
    "== $($d.Name): $(@($names.Keys | Where-Object { $_ -notmatch 'Process$' }) -join ', ') from the pool$(if ($procKeys) { "; processes $(($procKeys | ForEach-Object { "$_=$($names[$_])" }) -join ', ')" })"
    $initFailed = $false
    if ($initialise) { Set-ProofPhase -Run $timing -Name $d.Name -Phase 'setup' }
    foreach ($p in $initialise) {
        pwsh -NoProfile -File tools/e2e/Initialize-E2EEnvironment.ps1 -Process $p *>&1 | Tee-Object -FilePath (Join-Path $work "$($d.Name).log") -Append
        if ($LASTEXITCODE -ne 0) { $initFailed = $true }
    }
    Set-ProofPhase -Run $timing
    if ($initFailed) { & $stopIfUnavailable (Join-Path $work "$($d.Name).log"); Add-ProofScenarioTiming -Run $timing -Name $d.Name -Result 'failed' | Out-Null; $failed += "$($d.Name) (creating its scratch process)"; continue }
    $argsFor = { param($script, $map, [hashtable]$extra = @{})
        $declared = @([regex]::Matches((Get-Content $script -Raw), '(?m)\[\w+\]\$(\w+)') | ForEach-Object { $_.Groups[1].Value })
        $a = @(); foreach ($k in $map.Keys) { if ($declared -contains $k) { $a += "-$k", $map[$k] } }
        foreach ($k in $extra.Keys) { if ($declared -contains $k) { $a += "-$k", $extra[$k] } }
        , $a }
    $seedArgs = & $argsFor $seed $names
    & $progress "$($d.Name): seed"
    Set-ProofPhase -Run $timing -Name $d.Name -Phase 'seed'
    pwsh -NoProfile -File $seed @seedArgs *>&1 | Tee-Object -FilePath (Join-Path $work "$($d.Name).log") -Append
    $seeded = $LASTEXITCODE
    Set-ProofPhase -Run $timing
    if ($seeded -ne 0) { & $stopIfUnavailable (Join-Path $work "$($d.Name).log"); Add-ProofScenarioTiming -Run $timing -Name $d.Name -Result 'failed' | Out-Null; $failed += "$($d.Name) (seed)"; & $progress "$($d.Name): seed FAILED"; continue }
    # Pool projects keep their own names (#3366): the seed took each project role under its scratch name as a label,
    # so the label is looked up in this run's leases and the config and assertions get the pool name. A label not in any
    # lease (wicore-fresh's brand-new project) keeps its name.
    $final = [ordered]@{}; foreach ($k in $names.Keys) { $final[$k] = $names[$k] }
    $roleKeys = @($names.Keys | Where-Object { $_ -notmatch 'Process$' })
    $resolved = if ($roleKeys) { Resolve-E2EPoolName -Labels @($roleKeys | ForEach-Object { $names[$_] }) -Run $poolRun } else { @{} }
    foreach ($k in $roleKeys) { if ($resolved.Contains($names[$k])) { $final[$k] = $resolved[$names[$k]].Name; "   $k=$($resolved[$names[$k]].Org)/$($final[$k])" } }
    $cfgText = Get-Content $config -Raw
    foreach ($k in ($defaults.Keys | Sort-Object { $defaults[$_].Length } -Descending)) { $cfgText = $cfgText.Replace($defaults[$k], $final[$k]) }
    $cfgFile = Join-Path $work "$($d.Name).json"
    $cfgText | Set-Content $cfgFile -Encoding utf8
    # A lease renewal is timed in the phase it comes before.
    Set-ProofPhase -Run $timing -Name $d.Name -Phase 'migration'
    & $renewPool
    & $progress "$($d.Name): migration"
    pwsh -NoProfile -File tools/e2e/Invoke-MigrationE2E.ps1 -Config $cfgFile *>&1 | Tee-Object -FilePath (Join-Path $work "$($d.Name).log") -Append
    if ($LASTEXITCODE -ne 0 -and ($others = & $otherRunsProcess (Join-Path $work "$($d.Name).log"))) {
        & $progress "$($d.Name): migration hit another run's process change (VS402805 on $($others -join ', ')); migrating once more"
        Wait-E2E -Seconds 60 -Kind Process
        & $renewPool
        pwsh -NoProfile -File tools/e2e/Invoke-MigrationE2E.ps1 -Config $cfgFile *>&1 | Tee-Object -FilePath (Join-Path $work "$($d.Name).log") -Append
    }
    $migrated = $LASTEXITCODE
    Set-ProofPhase -Run $timing
    if ($migrated -ne 0) { Add-ProofScenarioTiming -Run $timing -Name $d.Name -Result 'failed' | Out-Null; $failed +="$($d.Name) (migration)"; & $progress "$($d.Name): migration FAILED"; continue }
    Set-ProofPhase -Run $timing -Name $d.Name -Phase 'assertions'
    & $renewPool
    & $progress "$($d.Name): assertions"
    $assertArgs = & $argsFor $assert $final @{ OutFile = (Join-Path $work "$($d.Name).assert.md") }
    pwsh -NoProfile -File $assert @assertArgs *>&1 | Tee-Object -FilePath (Join-Path $work "$($d.Name).log") -Append
    $asserted = $LASTEXITCODE
    Set-ProofPhase -Run $timing
    if ($asserted -ne 0) { & $stopIfUnavailable (Join-Path $work "$($d.Name).log"); Add-ProofScenarioTiming -Run $timing -Name $d.Name -Result 'failed' | Out-Null; $failed += "$($d.Name) (assertions)"; & $progress "$($d.Name): assertions FAILED" } else { Add-ProofScenarioTiming -Run $timing -Name $d.Name -Result 'passed' | Out-Null; & $progress "$($d.Name): passed" }
}
} catch {
    # Azure DevOps stayed unavailable: nothing is given back, so every lease this run holds is kept (#3351). Giving
    # back one org's projects while the other is down would release some leases and not others. Once this process
    # has exited its leases read as Orphaned, and Remove-E2EObjects.ps1 -Prefix amte2e-<item>- gives them back.
    if ($_.Exception.GetType().Name -eq 'E2EUnavailableException') { $unavailable = $true }
    throw
} finally {
    # The guard is let go of here, not only when the process ends, so a proof run inside an existing PowerShell
    # session does not hold the worktree after it has finished (#3362).
    $running.Dispose()
    # Every project this run keeps leased is named (#3369); the STOPPED line with the outage still follows from the trap.
    if ($unavailable) { Get-E2EPoolKeptReport -Orgs $poolOrgs -Owner $poolRun -Item $Item | ForEach-Object { & $progress $_ }; if ($processes) { & $progress "scratch processes not deleted (Azure DevOps unavailable): $($processes -join ', ')" } }
    else {
        # Give back every pool project this run holds, whatever else happened above. Each is cleared and renamed back.
        & $progress "giving pool projects back"
        # An outage during this last give-back keeps the leases too: name them, then let the trap print STOPPED last.
        if ($lastRun) { Set-ProofPhase -Run $timing -Name $lastRun -Phase 'giveBack' }
        try { & $releasePool }
        catch {
            if ($_.Exception.GetType().Name -eq 'E2EUnavailableException') { Get-E2EPoolKeptReport -Orgs $poolOrgs -Owner $poolRun -Item $Item | ForEach-Object { & $progress $_ } }
            throw
        }
        # Then this run's scratch processes, once nothing of the run is on them (#3389). An outage names what is left,
        # and the trap still prints STOPPED last.
        & $progress "deleting this run's scratch processes"
        try { & $removeOwn }
        catch {
            if ($_.Exception.GetType().Name -eq 'E2EUnavailableException') { & $progress "scratch processes not deleted (Azure DevOps unavailable): $($processes -join ', ')" }
            throw
        }
        Set-ProofPhase -Run $timing
        & $progress "done"
    }
}
# The timing table and summary line: after the last give-back, before the closing lines (#3391).
try { Complete-ProofTimings -Run $timing -Result (Get-ProofResult -NotReleased:([bool]$notReleased.Count) -NothingRun:(-not $scratch) -Failed:([bool]$failed)) -WaitsPath $env:AMTE2E_WAITS_LOG } catch { "proof timings could not be written: $($_.Exception.Message)" }
"not covered (no seed, config and assert with scratch-project parameters): $($notCovered -join ', ')"
"pool projects used: $((@($used | Sort-Object -Unique)) -join ', ')"
"released: $((@($released | Sort-Object -Unique) | ForEach-Object { "$_ (cleared)" }) -join ', ')"
"scratch processes: $($processes -join ', ')"
# Not deleted is reported, never a failure (#3389): a later proof's sweep removes it once the run is 36 hours old.
if ($notDeleted.Count) { "NOT DELETED (the run does not fail on these):"; $notDeleted.Values | ForEach-Object { "  $_" } }
if ($notReleased.Count) { "NOT RELEASED:"; $notReleased.Values | ForEach-Object { "  $_" }; Write-Error "pool projects could not be given back"; exit 1 }
if (-not $scratch) { Write-Error "no scenario was run: the proof covers nothing"; exit 1 }
if ($failed) { Write-Error "end-to-end proof failed: $($failed -join ', '); each scenario's output is in $work\<scenario>.log"; exit 1 }
"all covered scenarios passed; results in $work"
# Recorded against the commit it ran on: the move to In review, pr-ready.ps1 and merge.ps1 need it for the head (nkda-speckit#266).
& pwsh -NoProfile -File .specify/extensions/engineering-checks/scripts/record-proof.ps1 -Id $Item -Summary "passed: $(@($why.Keys | Where-Object { $_ -notin $notCovered }) -join ', '); results in $work"
if ($LASTEXITCODE -ne 0) { Write-Error "the proof passed but could not be recorded"; exit 1 }
exit 0
