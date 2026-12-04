# How long a proof run and each of its scenarios took (#3391). Dot-sourced by .specify/memory/proof.ps1, which times
# each phase with Set-ProofPhase and calls Complete-ProofTimings once, before its closing lines. Waits recorded by
# Wait-E2E / Measure-E2EWait (E2EAzDo.psm1) in waits.jsonl are totalled per scenario by Read-ProofWaits.
# The fields are described in platform/specs/e2e-harness/timings.md. Timing only measures: nothing here changes a
# run's result or exit code, and Complete-ProofTimings never throws.

$script:ProofPhases = @('setup', 'poolTake', 'seed', 'migration', 'assertions', 'giveBack', 'other')

function New-ProofTimingRun([string]$Item, [string]$RunId, [string]$Head, [string]$Work, [string[]]$Planned = @()) {
    $run = [pscustomobject]@{
        Item = $Item; RunId = $RunId; Head = $Head; Work = $Work
        StartedAt = [datetime]::Now; EndedAt = $null; Result = $null
        Scenarios = [ordered]@{}; Open = $null; Reached = $false; Completed = $false
    }
    foreach ($n in $Planned) { Add-ProofScenarioTiming -Run $run -Name $n | Out-Null }
    $run
}

# The scenario's row, made the first time it is named. -Result sets its result; -Start marks it reached.
function Add-ProofScenarioTiming {
    param([Parameter(Mandatory)]$Run, [Parameter(Mandatory)][string]$Name, [string]$Result, [switch]$Start)
    $s = $Run.Scenarios[$Name]
    if (-not $s) {
        $phases = [ordered]@{}; foreach ($p in $script:ProofPhases) { $phases[$p] = 0.0 }
        $s = [pscustomobject]@{
            Name = $Name; Result = 'not run'; ReachedPhase = $null; StartedAt = $null; EndedAt = $null; Seconds = 0.0
            Phases = $phases; Waits = [ordered]@{ outage = 0.0; process = 0.0; other = 0.0 }; WaitsIncomplete = $false
        }
        $Run.Scenarios[$Name] = $s
    }
    if ($Start -and -not $s.StartedAt) { $s.StartedAt = [datetime]::Now; $s.EndedAt = $s.StartedAt; $Run.Reached = $true }
    if ($Result) { $s.Result = $Result; $Run.Reached = $true }
    $s
}

# Closes the open phase (adding its time) and opens $Phase for scenario $Name; no $Phase just closes. The child
# processes started next read AMTE2E_TIMING_SCENARIO / AMTE2E_TIMING_PHASE, so their waits are counted here too.
function Set-ProofPhase {
    param([Parameter(Mandatory)]$Run, [string]$Name, [string]$Phase)
    $now = [datetime]::Now
    $closed = $null
    if ($Run.Open) {
        $closed = $Run.Open.Name
        $o = $Run.Open; $s = $Run.Scenarios[$o.Name]
        $s.Phases[$o.Phase] += ($now - $o.Since).TotalSeconds
        $s.EndedAt = $now
        $Run.Open = $null
    }
    if ($Name -and $Phase) {
        $s = Add-ProofScenarioTiming -Run $Run -Name $Name -Start
        if ($Phase -ne 'giveBack') { $s.ReachedPhase = $Phase }
        $Run.Open = [pscustomobject]@{ Name = $Name; Phase = $Phase; Since = $now }
        $env:AMTE2E_TIMING_SCENARIO = $Name; $env:AMTE2E_TIMING_PHASE = $Phase
    }
    # Between phases, waits still belong to the scenario just worked on (its "other" time), not to no one.
    elseif ($closed -and -not $Run.Completed) { $env:AMTE2E_TIMING_SCENARIO = $closed; $env:AMTE2E_TIMING_PHASE = 'other' }
    else { $env:AMTE2E_TIMING_SCENARIO = $null; $env:AMTE2E_TIMING_PHASE = $null }
}

# Totals waits.jsonl per scenario and kind: @{ <scenario> = @{ pool; outage; process; other; seedPool } } plus the
# scenarios with an unreadable line (Incomplete). A pool take in the seed phase is moved out of seed into poolTake.
function Read-ProofWaits([string]$Path) {
    $totals = @{}; $incomplete = [System.Collections.Generic.List[string]]::new()
    $lines = @(if ($Path -and (Test-Path $Path)) { Get-Content $Path })
    foreach ($line in $lines) {
        if (-not "$line".Trim()) { continue }
        $w = try { $line | ConvertFrom-Json -ErrorAction Stop } catch { $null }
        if (-not $w -or $null -eq $w.kind -or $null -eq $w.seconds) {
            # A child that crashed mid-write leaves a partial line: its scenario, if it can be read, is marked.
            $who = if ("$line" -match '"scenario"\s*:\s*"([^"]*)"') { $Matches[1] } else { '(unknown)' }
            if ($incomplete -notcontains $who) { $incomplete.Add($who) }
            continue
        }
        $n = "$($w.scenario)"
        if (-not $totals[$n]) { $totals[$n] = @{ pool = 0.0; outage = 0.0; process = 0.0; other = 0.0; seedPool = 0.0 } }
        $k = "$($w.kind)"
        if ($k -eq 'pool') { if ("$($w.phase)" -eq 'seed') { $totals[$n].seedPool += [double]$w.seconds } else { $totals[$n].other += [double]$w.seconds } }
        elseif ($k -in 'outage', 'process', 'other') { $totals[$n][$k] += [double]$w.seconds }
    }
    [pscustomobject]@{ Totals = $totals; Incomplete = @($incomplete) }
}

# The run's one result word, tested in the order of proof.ps1's closing block, so it always agrees with the exit code:
# passed only with exit 0.
function Get-ProofResult([switch]$Unavailable, [switch]$Errored, [switch]$NotReleased, [switch]$NothingRun, [switch]$Failed) {
    if ($Unavailable) { 'stopped' }
    elseif ($Errored) { 'error' }
    elseif ($NotReleased) { 'not released' }
    elseif ($NothingRun) { 'nothing run' }
    elseif ($Failed) { 'failed' }
    else { 'passed' }
}

function Format-ProofSeconds([double]$Seconds) { $t = [int][Math]::Round($Seconds); '{0}:{1:D2}' -f [int][Math]::Floor($t / 60), ($t % 60) }
function Format-ProofHours([double]$Seconds) { $t = [TimeSpan]::FromSeconds([Math]::Round($Seconds)); '{0}:{1:D2}:{2:D2}' -f [int][Math]::Floor($t.TotalHours), $t.Minutes, $t.Seconds }

# Fills each scenario's seconds, other, pool take and waits from its phases and the waits file; marks the scenario
# that was running when the run ended early.
function Update-ProofTotals($Run, $Waits) {
    foreach ($s in $Run.Scenarios.Values) {
        if ($s.StartedAt -and $s.Result -eq 'not run') { $s.Result = if ($Run.Result -eq 'stopped') { 'stopped' } else { 'failed' } }
        $s.Seconds = if ($s.StartedAt -and $s.EndedAt) { [Math]::Max(0.0, ($s.EndedAt - $s.StartedAt).TotalSeconds) } else { 0.0 }
        $w = if ($Waits) { $Waits.Totals[$s.Name] } else { $null }
        if ($w) {
            $take = [Math]::Min($w.seedPool, $s.Phases['seed'])
            $s.Phases['poolTake'] = $take; $s.Phases['seed'] -= $take
            $s.Waits['outage'] = $w.outage; $s.Waits['process'] = $w.process; $s.Waits['other'] = $w.other
        }
        $s.WaitsIncomplete = [bool]($Waits -and $Waits.Incomplete -contains $s.Name)
        $named = 0.0; foreach ($p in $script:ProofPhases) { if ($p -ne 'other') { $named += $s.Phases[$p] } }
        $s.Phases['other'] = [Math]::Max(0.0, $s.Seconds - $named)
    }
}

function Format-ProofTimingTable($Run) {
    $head = 'scenario', 'result', 'start', 'end', 'total', 'setup', 'pool', 'seed', 'migration', 'assert', 'give-back', 'other', 'wait: outage', 'process', 'other'
    $rows = @(, $head)
    foreach ($s in $Run.Scenarios.Values) {
        $t = { param($v) if ($s.StartedAt) { Format-ProofSeconds $v } else { '-' } }
        $rows += , @($s.Name, $s.Result,
            $(if ($s.StartedAt) { $s.StartedAt.ToString('HH:mm:ss') } else { '-' }), $(if ($s.EndedAt) { $s.EndedAt.ToString('HH:mm:ss') } else { '-' }),
            (& $t $s.Seconds), (& $t $s.Phases.setup), (& $t $s.Phases.poolTake), (& $t $s.Phases.seed), (& $t $s.Phases.migration),
            (& $t $s.Phases.assertions), (& $t $s.Phases.giveBack), (& $t $s.Phases.other),
            (& $t $s.Waits.outage), (& $t $s.Waits.process), (& $t $s.Waits.other))
    }
    $width = @(for ($i = 0; $i -lt $head.Count; $i++) { ($rows | ForEach-Object { "$($_[$i])".Length } | Measure-Object -Maximum).Maximum })
    foreach ($r in $rows) { (@(for ($i = 0; $i -lt $head.Count; $i++) { "$($r[$i])".PadRight($width[$i]) }) -join ' | ').TrimEnd() }
    $short = @($Run.Scenarios.Values | Where-Object WaitsIncomplete | ForEach-Object Name)
    if ($short) { "waiting is incomplete for: $($short -join ', ')" }
}

function Format-ProofTimingSummary($Run) {
    $all = @($Run.Scenarios.Values)
    $sum = { param($f) $x = 0.0; foreach ($s in $all) { $x += (& $f $s) }; $x }
    $out = & $sum { param($s) $s.Waits.outage }; $proc = & $sum { param($s) $s.Waits.process }
    $oth = & $sum { param($s) $s.Waits.other }; $pool = & $sum { param($s) $s.Phases.poolTake }
    $p = @($all | Where-Object Result -eq 'passed').Count
    $f = @($all | Where-Object Result -in 'failed', 'stopped').Count
    $o = @($all | Where-Object Result -eq 'not run').Count
    $total = if ($Run.EndedAt) { ($Run.EndedAt - $Run.StartedAt).TotalSeconds } else { 0 }
    "proof timing: $($Run.Result) in $(Format-ProofHours $total) ($($all.Count) scenarios: $p passed, $f failed, $o not run); waiting $(Format-ProofSeconds ($out + $proc + $oth + $pool)) of it (outage $(Format-ProofSeconds $out), process $(Format-ProofSeconds $proc), other $(Format-ProofSeconds $oth), pool take $(Format-ProofSeconds $pool))"
}

# Writes proof-timings.json; returns nothing, or the one line saying why it was not written.
function Write-ProofTimingsFile($Run, [string]$Path) {
    $r3 = { param($v) [Math]::Round([double]$v, 3) }
    $doc = [ordered]@{
        schemaVersion = 1; item = $Run.Item; runId = $Run.RunId; head = $Run.Head
        startedAt = $Run.StartedAt.ToString('o'); endedAt = $(if ($Run.EndedAt) { $Run.EndedAt.ToString('o') })
        totalSeconds = & $r3 $(if ($Run.EndedAt) { ($Run.EndedAt - $Run.StartedAt).TotalSeconds } else { 0 })
        result = $Run.Result
        waitsIncomplete = [bool]@($Run.Scenarios.Values | Where-Object WaitsIncomplete).Count
        scenarios = @(foreach ($s in $Run.Scenarios.Values) {
                $ph = [ordered]@{}; foreach ($p in $script:ProofPhases) { $ph[$p] = & $r3 $s.Phases[$p] }
                [ordered]@{
                    name = $s.Name; result = $s.Result; reachedPhase = $s.ReachedPhase
                    startedAt = $(if ($s.StartedAt) { $s.StartedAt.ToString('o') }); endedAt = $(if ($s.EndedAt) { $s.EndedAt.ToString('o') })
                    seconds = & $r3 $s.Seconds; phases = $ph
                    waits = [ordered]@{ outage = & $r3 $s.Waits.outage; process = & $r3 $s.Waits.process; other = & $r3 $s.Waits.other }
                }
            })
    }
    try { [IO.File]::WriteAllText($Path, ($doc | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false)) }
    catch { "proof-timings.json not written: $($_.Exception.Message)" }
}

# Ends the run's timing once: closes the open phase, totals the waits, prints the table and summary line and writes
# proof-timings.json. Called before the closing lines and from the trap; a second call prints nothing. Any failure
# prints one line and is swallowed, so the proof's result and closing lines are never hidden.
function Complete-ProofTimings {
    param([Parameter(Mandatory)]$Run, [Parameter(Mandatory)][string]$Result, [string]$WaitsPath)
    if ($Run.Completed -or -not $Run.Reached) { return }
    $Run.Completed = $true
    try {
        Set-ProofPhase -Run $Run
        $Run.EndedAt = [datetime]::Now; $Run.Result = $Result
        Update-ProofTotals $Run (Read-ProofWaits $WaitsPath)
        Format-ProofTimingTable $Run
        Format-ProofTimingSummary $Run
        if ($Run.Work) { Write-ProofTimingsFile $Run (Join-Path $Run.Work 'proof-timings.json') }
    }
    catch { "proof timings could not be written: $($_.Exception.Message)" }
}
