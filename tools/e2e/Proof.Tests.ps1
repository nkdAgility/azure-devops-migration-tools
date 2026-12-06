# Pester 5+. Run: Invoke-Pester ./tools/e2e
# The proof's stop on an Azure DevOps outage (.specify/memory/proof.ps1, #3362). No test reaches Azure DevOps.
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot "E2EAzDo.psm1") -Force -WarningAction SilentlyContinue
    $script:ProofPath = Join-Path $PSScriptRoot "../../.specify/memory/proof.ps1"
    $script:Ast = [Management.Automation.Language.Parser]::ParseFile($script:ProofPath, [ref]$null, [ref]$null)
    # The proof's own $stopIfUnavailable, taken from the script as written, so the test checks what runs.
    $assign = $script:Ast.Find({ param($n) $n -is [Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$stopIfUnavailable' }, $true)
    $script:StopIfUnavailable = $assign.Right.Expression.ScriptBlock.GetScriptBlock()
    $script:Text = Get-Content $script:ProofPath -Raw
}

Describe "proof.ps1 stopIfUnavailable" {
    It "throws the one line from a seed log whose error view wrapped it across continuation lines" {
        $log = Join-Path $TestDrive "seed.log"
        @(
            "seeding amte2e-3362-p1-wicore-src"
            "Exception: C:\repo\tools\e2e\E2EAzDo.psm1:88"
            "Line |"
            "  88 |  … if (`$busy -gt `$script:BusyWaits.Count) { throw [E2EUnavailableException]::new(""`$call returned `$why …"
            "     |  ~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
            "     | GET _apis/projects/p1 in nkdagility-adomt-source returned HTTP 503 after 6 tries; Azure DevOps is"
            "     | unavailable. Every lease is kept."
        ) | Set-Content $log
        $e = $null
        try { & $script:StopIfUnavailable $log } catch { $e = $_ }
        $e | Should -Not -BeNullOrEmpty
        $e.Exception.GetType().Name | Should -Be "E2EUnavailableException"
        $e.Exception.Message | Should -Be "GET _apis/projects/p1 in nkdagility-adomt-source returned HTTP 503 after 6 tries; Azure DevOps is unavailable. Every lease is kept."
    }

    It "throws the one line when the error view wrapped it across plain lines (OperationStopped)" {
        $log = Join-Path $TestDrive "init.log"
        @(
            "nkdagility-adomt-source : amte2e-3362-p1-sharedsteps-process (9eef) ready"
            "OperationStopped: POST"
            "_apis/work/processes/ec97/workitemtypes/amte2e-3362-p1-sharedsteps-process."
            "UserStory/fields in nkdagility-adomt-target returned no response (the connection was dropped); it is not sent again, as"
            "it may have been applied. Every lease is kept."
        ) | Set-Content $log
        { & $script:StopIfUnavailable $log } | Should -Throw "POST _apis/work/processes/ec97/workitemtypes/amte2e-3362-p1-sharedsteps-process.UserStory/fields in nkdagility-adomt-target returned no response*Every lease is kept."
    }

    It "does nothing for a log that failed for another reason" {
        $log = Join-Path $TestDrive "other.log"
        "VS402805: Cannot find work item type" | Set-Content $log
        { & $script:StopIfUnavailable $log } | Should -Not -Throw
    }
}

Describe "proof.ps1 on an outage" {
    It "checks for an outage when setting up a scratch process fails, before recording an ordinary failure" {
        $script:Text | Should -Match 'if \(\$initFailed\) \{ & \$stopIfUnavailable '
    }

    It "prints one STOPPED line and gives no pool project back" {
        # The trap prints the line and exits; the finally gives back nothing once $unavailable is set.
        $script:Text | Should -Match "(?s)trap \{.*?E2EUnavailableException.*?""STOPPED: "
        $script:Text | Should -Match "if \(\`$_\.Exception\.GetType\(\)\.Name -eq 'E2EUnavailableException'\) \{ \`$unavailable = \`$true \}"
        # It names the projects it keeps leased, per org, then the clean-up line (#3369).
        $script:Text | Should -Match "if \(\`$unavailable\) \{ Get-E2EPoolKeptReport -Orgs \`$poolOrgs -Owner \`$poolRun -Item \`$Item"
    }

    It "names the kept projects when the outage comes during the last give-back, and still stops (#3369)" {
        $script:Text | Should -Match "try \{ & \`$releasePool \}\s+catch \{\s+if \(\`$_\.Exception\.GetType\(\)\.Name -eq 'E2EUnavailableException'\) \{ Get-E2EPoolKeptReport [^\n]*\}\s+throw"
    }

    It "releases its guard file when it ends, not only when its process does" {
        $fin = $script:Ast.Find({ param($n) $n -is [Management.Automation.Language.TryStatementAst] -and $n.Finally }, $true)
        $fin.Finally.Extent.Text | Should -Match '\$running\.Dispose\(\)'
    }
}

Describe "outage waits" {
    It "rides out <Busy> busy replies and returns the answer" -ForEach @(@{ Busy = 5 }) {
        InModuleScope E2EAzDo -Parameters @{ Busy = $Busy } {
            param($Busy)
            Mock Start-Sleep {}
            $script:calls = 0; $script:busy = $Busy
            Mock Invoke-RestMethod {
                $script:calls++
                if ($script:calls -le $script:busy) { $r = [Net.Http.HttpResponseMessage]::new([Net.HttpStatusCode]::ServiceUnavailable); throw [Microsoft.PowerShell.Commands.HttpResponseException]::new("busy", $r) }
                [pscustomobject]@{ value = @() }
            }
            $script:Headers = @{ Authorization = "x" }
            (Invoke-E2ERest "_apis/projects" -Org "nkdagility-adomt-source").value.Count | Should -Be 0
            Should -Invoke Start-Sleep -Times 5 -Exactly
        }
    }

    It "stops with the one line after 6 busy replies, having waited about 3¾ minutes" {
        InModuleScope E2EAzDo {
            $script:slept = 0
            Mock Start-Sleep { $script:slept += $Seconds }
            Mock Invoke-RestMethod { $r = [Net.Http.HttpResponseMessage]::new([Net.HttpStatusCode]::ServiceUnavailable); throw [Microsoft.PowerShell.Commands.HttpResponseException]::new("busy", $r) }
            $script:Headers = @{ Authorization = "x" }
            { Invoke-E2ERest "_apis/projects" -Org "nkdagility-adomt-source" } | Should -Throw "*HTTP 503 after 6 tries; Azure DevOps is unavailable. Every lease is kept."
            $script:slept | Should -Be 225
        }
    }
}

Describe "proof.ps1 otherRunsProcess (#3362)" {
    BeforeAll {
        $assign = $script:Ast.Find({ param($n) $n -is [Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$otherRunsProcess' }, $true)
        $script:OtherRunsProcess = $assign.Right.Expression.ScriptBlock.GetScriptBlock()
        # Writes a scenario log and its migration log, as pair 16 B's statedates wrote them.
        $script:Write = { param([string[]]$Errors, [string]$Own = "56422dcd-c2d3-4dc2-b51a-ac6a4adde99e")
            $dir = Join-Path $TestDrive ([guid]::NewGuid().ToString("n")); New-Item -ItemType Directory $dir | Out-Null
            $Errors | Set-Content (Join-Path $dir "migration2026120214.log")
            $log = Join-Path $dir "statedates.log"
            @("nkdagility-adomt-target : amte2e-3362-p1-statedates-process ($Own) ready", "LOGS: $dir", "EXIT CODE: 1") | Set-Content $log
            $log }
    }

    It "names another run's process when every failed item failed only with VS402805 on it" {
        $log = & $script:Write @(
            "[14:50:55 ERR] [v] Source work item 60239 revision 2 (User Story) could not be saved to target work item 56336. Reason: VS402805: Cannot find work item type with reference name &apos;amte2e-agile.Bug&apos; in process named &apos;b820358b-1bbb-442c-a4de-0d96cea091e3&apos;."
            "[14:51:26 ERR] [v] 1 work item(s) could not be migrated: 60239")
        @(& $script:OtherRunsProcess $log) | Should -Be @("b820358b-1bbb-442c-a4de-0d96cea091e3")
    }

    It "accepts the object model's TF237121 read error beside it (longrun-3305, item 59270)" {
        $log = & $script:Write @(
            "[14:27:37 ERR] [v] Could not read work item 59270 in ""https://dev.azure.com/nkdagility-adomt-source/"": TF237121: Cannot complete the operation. An unexpected error occurred."
            "[14:27:38 ERR] [v] Source work item 59270 (User Story) could not be saved to the target. Reason: the source revisions could not be read from Azure DevOps to check the state-stamped values: VS402805: Cannot find work item type with reference name &apos;amte2e-agile.Bug&apos; in process named &apos;ecc649a3-6590-41d3-b6c9-853a82e0496b&apos;."
            "[14:27:58 ERR] [v] 1 work item(s) could not be migrated: 59270")
        @(& $script:OtherRunsProcess $log) | Should -Be @("ecc649a3-6590-41d3-b6c9-853a82e0496b")
    }

    It "names nothing when VS402805 is on the scenario's own process" {
        $own = "b820358b-1bbb-442c-a4de-0d96cea091e3"
        $log = & $script:Write -Own $own -Errors @(
            "[14:50:55 ERR] [v] Source work item 60239 revision 2 (User Story) could not be saved to target work item 56336. Reason: VS402805: Cannot find work item type with reference name 'x.Bug' in process named '$own'."
            "[14:51:26 ERR] [v] 1 work item(s) could not be migrated: 60239")
        & $script:OtherRunsProcess $log | Should -BeNullOrEmpty
    }

    It "names nothing when another failed item failed for another reason" {
        $log = & $script:Write @(
            "[14:50:55 ERR] [v] Source work item 60239 revision 2 (User Story) could not be saved to target work item 56336. Reason: VS402805: Cannot find work item type with reference name 'x.Bug' in process named 'b820358b-1bbb-442c-a4de-0d96cea091e3'."
            "[14:50:56 ERR] [v] Source work item 60240 (Bug) could not be saved to the target. Reason: TF401320: Rule error for field Priority."
            "[14:51:26 ERR] [v] 2 work item(s) could not be migrated: 60239, 60240")
        & $script:OtherRunsProcess $log | Should -BeNullOrEmpty
    }

    It "names nothing when no work item failed (the run failed for another reason)" {
        $log = & $script:Write @("[14:51:26 ERR] [v] The migration run failed: the config is invalid.")
        & $script:OtherRunsProcess $log | Should -BeNullOrEmpty
    }

    It "is called only after a failed migration, and the migration runs again once" {
        $script:Text | Should -Match '\$LASTEXITCODE -ne 0 -and \(\$others = & \$otherRunsProcess'
        ([regex]::Matches($script:Text, 'Invoke-MigrationE2E\.ps1')).Count | Should -Be 2
    }
}

# #3389: each run deletes its own scratch processes and -fresh project, and its start sweeps runs 36 hours old.
Describe "proof.ps1 removes its own run's objects (#3389)" {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot "E2EProcess.psm1") -Force
        $find ={ param($name) ($script:Ast.Find({ param($n) $n -is [Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq $name }, $true)).Right.Expression.ScriptBlock.GetScriptBlock() }
        $script:RemoveOwn = & $find '$removeOwn'
        $script:SweepOld = & $find '$sweepOld'
        $script:Unavailable = { & (Get-Module E2EAzDo) { throw [E2EUnavailableException]::new("DELETE x in nkdagility-adomt-source returned HTTP 503; it is not sent again") } }
    }
    BeforeEach {
        # The variables the proof's blocks read, as the proof sets them.
        $script:Item = "3389"; $script:RunId = "12041100abc123"; $script:poolOrgs = @("nkdagility-adomt-source"); $script:notDeleted = [ordered]@{}
        Mock Set-E2EOrg {}
        Mock Start-Sleep {}
        Mock Invoke-E2ERest { [pscustomobject]@{ value = @(); projects = @() } }
        Mock Get-E2EProjects { @() }
        Mock Get-E2EProjectList { @() }
        Mock Get-E2EProcesses { @([pscustomobject]@{ name = "amte2e-3389-p12041100abc123-wicore-process"; typeId = "t-run" }) } -ParameterFilter { $Prefix -eq "amte2e-3389-p12041100abc123-" }
        Mock Get-E2EProcesses { @() } -ParameterFilter { $Prefix -ne "amte2e-3389-p12041100abc123-" }
        Mock Get-E2EFields { @([pscustomobject]@{ referenceName = "Custom.amte2e3389X" }) }
        Mock Get-E2EPoolProject { @() }
        Mock Get-E2EPoolLease { $null }
        Mock Remove-E2EProcess {}
        Mock Remove-E2EField {}
    }

    It "deletes the run's scratch processes by checked id, and no field" {
        $out = & $script:RemoveOwn
        Should -Invoke Remove-E2EProcess -Times 1 -Exactly -ParameterFilter { $Id -eq "t-run" }
        Should -Invoke Remove-E2EField -Times 0 -Exactly
        $script:notDeleted.Count | Should -Be 0
        @($out | Where-Object { $_ -like "*deleted process nkdagility-adomt-source/amte2e-3389-p12041100abc123-wicore-process" }).Count | Should -Be 1
    }

    It "retries a process in use, then reports it as not deleted without failing the run" {
        Mock Remove-E2EProcess { $e = [Management.Automation.ErrorRecord]::new([Exception]::new("409"), "x", "InvalidOperation", $null); $e.ErrorDetails = [Management.Automation.ErrorDetails]::new('{"message":"The process is in use by a project."}'); throw $e }
        { & $script:RemoveOwn } | Should -Not -Throw
        Should -Invoke Remove-E2EProcess -Times 4 -Exactly
        $script:notDeleted.Values | Should -Match "nkdagility-adomt-source/amte2e-3389-p12041100abc123-wicore-process: The process is in use"
    }

    It "reports a process a project is still on as not deleted" {
        Mock Invoke-E2ERest { [pscustomobject]@{ projects = @([pscustomobject]@{ name = "amte2e-pool-04" }) } } -ParameterFilter { $Path -like "_apis/work/processes/t-run?*" }
        & $script:RemoveOwn | Out-Null
        Should -Invoke Remove-E2EProcess -Times 0 -Exactly
        $script:notDeleted.Values | Should -Match "in use by amte2e-pool-04"
    }

    It "never fails the run on a clean-up error other than an outage" {
        Mock Get-E2EProcesses { throw "something else went wrong" } -ParameterFilter { $Prefix -eq "amte2e-3389-p12041100abc123-" }
        { & $script:RemoveOwn } | Should -Not -Throw
        $script:notDeleted.Values | Should -Match "something else went wrong"
    }

    It "drops an earlier attempt's general failure once a later attempt runs to its end" {
        $script:notDeleted["amte2e-3389-p12041100abc123-*"] = "amte2e-3389-p12041100abc123-*: the clean-up failed: earlier"
        $script:notDeleted["nkdagility-adomt-source/other"] = "nkdagility-adomt-source/other: still there"
        & $script:RemoveOwn | Out-Null
        $script:notDeleted.Contains("amte2e-3389-p12041100abc123-*") | Should -BeFalse
        $script:notDeleted.Contains("nkdagility-adomt-source/other") | Should -BeTrue
    }

    It "passes an outage on, so the proof stops with its STOPPED line" {
        Mock Remove-E2EProcess $script:Unavailable
        { & $script:RemoveOwn } | Should -Throw "*HTTP 503*"
    }

    It "runs after each scenario's give-back and again after the give-back in the finally, also after a throw" {
        $script:Text | Should -Match '(?m)^\s+& \$releasePool\s*\r?\n\s+& \$removeOwn'
        $fin = $script:Ast.Find({ param($n) $n -is [Management.Automation.Language.TryStatementAst] -and $n.Finally -and $n.Finally.Extent.Text -match 'releasePool' }, $true)
        $fin.Finally.Extent.Text | Should -Match '(?s)try \{ & \$releasePool \}.*try \{ & \$removeOwn \}\s+catch \{[^}]*E2EUnavailableException[^\n]*\s+throw'
    }

    It "lists what it could not delete and does not fail the run on it" {
        $script:Text | Should -Match '"NOT DELETED \(the run does not fail on these\):"'
        $script:Text | Should -Not -Match 'NOT DELETED[^\n]*exit 1'
    }
}

Describe "proof.ps1 sweeps runs 36 hours old before it creates anything (#3389)" {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot "E2EProcess.psm1") -Force
        $script:SweepOld =($script:Ast.Find({ param($n) $n -is [Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$sweepOld' }, $true)).Right.Expression.ScriptBlock.GetScriptBlock()
    }
    BeforeEach {
        $script:poolOrgs = @("nkdagility-adomt-target")
        Mock Set-E2EOrg {}
        Mock Get-E2EProjectList { @() }
        Mock Get-E2EPoolProject { @() }
        Mock Get-E2EProcesses { @([pscustomobject]@{ name = "amte2e-3389-p$((Get-Date).AddHours(-70).ToString('MMddHHmm'))abc-wicore-process"; typeId = "t-old" }) }
        Mock Invoke-E2ERest { [pscustomobject]@{ value = @(); projects = @() } }
        Mock Remove-E2EProcess {}
    }

    It "runs Remove-E2EObjects.ps1 -OlderThanHours 36 -SkipFields and logs what it removed" {
        $out = & $script:SweepOld
        Should -Invoke Remove-E2EProcess -Times 1 -Exactly -ParameterFilter { $Id -eq "t-old" }
        @($out | Where-Object { $_ -like "*removed process nkdagility-adomt-target/amte2e-3389-p*" }).Count | Should -Be 1
    }

    It "goes on after an error other than an outage" {
        Mock Get-E2EProcesses { throw "listing refused" }
        $out = & $script:SweepOld
        @($out | Where-Object { $_ -like "*listing refused*" }).Count | Should -Be 1
    }

    It "stops on an outage" {
        Mock Remove-E2EProcess { & (Get-Module E2EAzDo) { throw [E2EUnavailableException]::new("DELETE x returned HTTP 503") } }
        { & $script:SweepOld } | Should -Throw "*HTTP 503*"
    }

    It "is run before the proof creates anything" {
        $sweep = $script:Text.IndexOf('& $sweepOld'); $sweep | Should -BeGreaterThan 0
        # Every Azure DevOps object a run makes is made inside the scenario loop (the work folder is only local).
        $sweep | Should -BeLessThan $script:Text.IndexOf('foreach ($d in Get-ChildItem tools/e2e/scenarios -Directory) {', $script:Text.IndexOf('$releasePool = {'))
    }
}

Describe "proof.ps1 -RunId (#3389 FR-002)" {
    BeforeAll {
        $script:RunIdProblem = ($script:Ast.Find({ param($n) $n -is [Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$datedRunIdProblem' }, $true)).Right.Expression.ScriptBlock.GetScriptBlock()
        $script:At = [datetime]::new(2026, 12, 4, 12, 0, 0)
    }

    It "accepts <RunId>" -ForEach @(@{ RunId = "12041200a1b2c3" }, @{ RunId = "12041100a1b2c3" }, @{ RunId = "12041300a1b2c3" }, @{ RunId = "mine" }, @{ RunId = "1204abc" }) {
        & $script:RunIdProblem $RunId $script:At | Should -BeNullOrEmpty
    }

    It "refuses <RunId>, which would date the run wrongly" -ForEach @(@{ RunId = "12040900a1b2c3" }, @{ RunId = "11011200x" }, @{ RunId = "99999999" }, @{ RunId = "12041301" }) {
        & $script:RunIdProblem $RunId $script:At | Should -Match "starts with 8 digits"
    }

    It "is checked before anything is created" {
        $check = $script:Text.IndexOf('& $datedRunIdProblem $RunId'); $check | Should -BeGreaterThan 0
        $check | Should -BeLessThan $script:Text.IndexOf('& $sweepOld')
    }
}

# Proof timings (#3391): the table, summary line and proof-timings.json, and the waits they are built from.
Describe "proof timings: result word (#3391)" {
    BeforeAll { . (Join-Path $PSScriptRoot "ProofTimings.ps1") }

    It "is <Want> for <Case>, and passed only when the exit code is 0" -ForEach @(
        @{ Case = "an outage"; Flags = @{ Unavailable = $true; Failed = $true }; Want = "stopped"; Exit = 1 }
        @{ Case = "an unexpected error"; Flags = @{ Errored = $true }; Want = "error"; Exit = 1 }
        @{ Case = "projects not given back, even with failures"; Flags = @{ NotReleased = $true; Failed = $true; NothingRun = $true }; Want = "not released"; Exit = 1 }
        @{ Case = "no scenario run"; Flags = @{ NothingRun = $true; Failed = $true }; Want = "nothing run"; Exit = 1 }
        @{ Case = "a failed scenario"; Flags = @{ Failed = $true }; Want = "failed"; Exit = 1 }
        @{ Case = "every scenario passed"; Flags = @{}; Want = "passed"; Exit = 0 }
    ) {
        $r = Get-ProofResult @Flags
        $r | Should -Be $Want
        ($r -eq 'passed') | Should -Be ($Exit -eq 0)
    }
}

Describe "proof timings: table, summary line and file (#3391)" {
    BeforeAll {
        . (Join-Path $PSScriptRoot "ProofTimings.ps1")
        # A run of three scenarios, built with fixed times: passed, failed in migration, not run.
        function New-TestRun([string]$Work) {
            $t0 = [datetime]'2026-12-04T10:00:00'
            $run = New-ProofTimingRun -Item 3391 -RunId r1 -Head abc123 -Work $Work -Planned 'wicore', 'nodes', 'links'
            $a = Add-ProofScenarioTiming -Run $run -Name wicore -Start -Result passed
            $a.StartedAt = $t0; $a.EndedAt = $t0.AddSeconds(300)
            $a.Phases.seed = 100; $a.Phases.migration = 120; $a.Phases.assertions = 40; $a.Phases.giveBack = 30; $a.ReachedPhase = 'assertions'
            $b = Add-ProofScenarioTiming -Run $run -Name nodes -Start -Result failed
            $b.StartedAt = $t0.AddSeconds(300); $b.EndedAt = $t0.AddSeconds(390)
            $b.Phases.seed = 50; $b.Phases.migration = 45; $b.ReachedPhase = 'migration'
            $run.StartedAt = $t0
            $run
        }
    }

    It "prints one row per scenario under the columns of the contract, and one summary line" {
        $run = New-TestRun $TestDrive
        $waits = Join-Path $TestDrive 'w1.jsonl'
        @(
            '{"scenario":"wicore","phase":"seed","kind":"pool","seconds":40}'
            '{"scenario":"wicore","phase":"seed","kind":"outage","seconds":10}'
            '{"scenario":"wicore","phase":"migration","kind":"process","seconds":60}'
            '{"scenario":"nodes","phase":"seed","kind":"other","seconds":6}'
        ) | Set-Content $waits
        $out = @(Complete-ProofTimings -Run $run -Result failed -WaitsPath $waits)
        $run.EndedAt = $run.StartedAt.AddSeconds(3725); $out[-1] = Format-ProofTimingSummary $run
        ($out[0] -split '\s*\|\s*') -join '|' | Should -Be 'scenario|result|start|end|total|setup|pool|seed|migration|assert|give-back|other|wait: outage|process|other'
        $out[1] | Should -Match '^wicore\s+\| passed\s+\| 10:00:00 \| 10:05:00 \| 5:00\s+\| 0:00\s+\| 0:40 \| 1:00 \| 2:00\s+\| 0:40\s+\| 0:30\s+\| 0:10\s+\| 0:10\s+\| 1:00\s+\| 0:00$'
        $out[2] | Should -Match '^nodes\s+\| failed'
        $out[3] | Should -Match '^links\s+\| not run\s+\| -'
        @($out | Where-Object { $_ -like 'proof timing:*' }).Count | Should -Be 1
        $out[-1] | Should -Be 'proof timing: failed in 1:02:05 (3 scenarios: 1 passed, 1 failed, 1 not run); waiting 1:56 of it (outage 0:10, process 1:00, other 0:06, pool take 0:40)'
    }

    It "counts as other the scenario's time outside its named phases, never below 0" {
        $run = New-TestRun $TestDrive
        $b = $run.Scenarios['nodes']; $b.Phases.migration = 500
        Complete-ProofTimings -Run $run -Result failed | Out-Null
        $run.Scenarios['wicore'].Phases.other | Should -Be 10
        $b.Phases.other | Should -Be 0
    }

    It "writes proof-timings.json with schemaVersion 1 and the data model's fields" {
        $run = New-TestRun $TestDrive
        Complete-ProofTimings -Run $run -Result failed | Out-Null
        $j = Get-Content (Join-Path $TestDrive 'proof-timings.json') -Raw | ConvertFrom-Json
        $j.schemaVersion | Should -Be 1
        @($j.PSObject.Properties.Name) | Should -Be @('schemaVersion', 'item', 'runId', 'head', 'startedAt', 'endedAt', 'totalSeconds', 'result', 'waitsIncomplete', 'scenarios')
        $j.item | Should -Be '3391'; $j.runId | Should -Be 'r1'; $j.head | Should -Be 'abc123'; $j.result | Should -Be 'failed'
        @($j.scenarios[0].PSObject.Properties.Name) | Should -Be @('name', 'result', 'reachedPhase', 'startedAt', 'endedAt', 'seconds', 'phases', 'waits')
        @($j.scenarios[0].phases.PSObject.Properties.Name) | Should -Be @('setup', 'poolTake', 'seed', 'migration', 'assertions', 'giveBack', 'other')
        @($j.scenarios[0].waits.PSObject.Properties.Name) | Should -Be @('outage', 'process', 'other')
        @($j.scenarios.name) | Should -Be @('wicore', 'nodes', 'links')
        $j.scenarios[1].reachedPhase | Should -Be 'migration'
        $j.scenarios[2].result | Should -Be 'not run'
    }

    It "still prints the table when the folder cannot be written, and says why the file was not" {
        $run = New-TestRun (Join-Path $TestDrive 'no\such\folder')
        $out = @(Complete-ProofTimings -Run $run -Result passed)
        $out[0] | Should -Match '^scenario'
        @($out | Where-Object { $_ -like 'proof timing:*' }).Count | Should -Be 1
        $out[-1] | Should -BeLike 'proof-timings.json not written: *'
    }

    It "prints once: a second call (the trap after the closing lines) prints nothing" {
        $run = New-TestRun $TestDrive
        Complete-ProofTimings -Run $run -Result failed | Out-Null
        @(Complete-ProofTimings -Run $run -Result error).Count | Should -Be 0
    }

    It "prints nothing when no scenario was reached" {
        $run = New-ProofTimingRun -Item 3391 -RunId r2 -Head x -Work $TestDrive -Planned 'wicore'
        @(Complete-ProofTimings -Run $run -Result stopped).Count | Should -Be 0
    }

    It "shows the scenario running when the run stopped as stopped, and the rest as not run" {
        $run = New-TestRun $TestDrive
        $c = Add-ProofScenarioTiming -Run $run -Name links -Start
        Complete-ProofTimings -Run $run -Result stopped | Out-Null
        $c.Result | Should -Be 'stopped'
    }
}

Describe "proof timings: waits file (#3391)" {
    BeforeAll { . (Join-Path $PSScriptRoot "ProofTimings.ps1") }

    It "totals waits per scenario and kind, and moves a seed's pool take out of seed" {
        $p = Join-Path $TestDrive 'w.jsonl'
        @(
            '{"scenario":"a","phase":"seed","kind":"pool","seconds":12.5}'
            '{"scenario":"a","phase":"seed","kind":"pool","seconds":2.5}'
            '{"scenario":"a","phase":"assertions","kind":"outage","seconds":30}'
            '{"scenario":"a","phase":"migration","kind":"process","seconds":60}'
            '{"scenario":"b","phase":"giveBack","kind":"other","seconds":3}'
        ) | Set-Content $p
        $w = Read-ProofWaits $p
        $w.Totals['a'].seedPool | Should -Be 15
        $w.Totals['a'].outage | Should -Be 30
        $w.Totals['a'].process | Should -Be 60
        $w.Totals['b'].other | Should -Be 3
        $w.Incomplete.Count | Should -Be 0
        $run = New-ProofTimingRun -Item 1 -RunId r -Head h -Work $TestDrive
        $s = Add-ProofScenarioTiming -Run $run -Name a -Start; $s.EndedAt = $s.StartedAt.AddSeconds(100); $s.Phases.seed = 40
        Update-ProofTotals $run $w
        $s.Phases.poolTake | Should -Be 15
        $s.Phases.seed | Should -Be 25
    }

    It "skips an unreadable last line and says waiting is incomplete for its scenario" {
        $p = Join-Path $TestDrive 'w2.jsonl'
        "{""scenario"":""a"",""phase"":""seed"",""kind"":""other"",""seconds"":3}`n{""scenario"":""b"",""phase"":""se" | Set-Content $p -NoNewline
        $w = Read-ProofWaits $p
        $w.Totals['a'].other | Should -Be 3
        $w.Incomplete | Should -Be @('b')
        $run = New-ProofTimingRun -Item 1 -RunId r -Head h -Work $TestDrive
        Add-ProofScenarioTiming -Run $run -Name b -Start | Out-Null
        $out = @(Complete-ProofTimings -Run $run -Result passed -WaitsPath $p)
        $out | Should -Contain 'waiting is incomplete for: b'
        (Get-Content (Join-Path $TestDrive 'proof-timings.json') -Raw | ConvertFrom-Json).waitsIncomplete | Should -BeTrue
    }
}

Describe "proof.ps1 prints the timings at the right place (#3391)" {
    It "completes the timings after the finally and before the 'not covered' line, inside its own try/catch" {
        $try = $script:Ast.Find({ param($n) $n -is [Management.Automation.Language.TryStatementAst] -and $n.Finally }, $true)
        $after = $script:Text.Substring($try.Extent.EndOffset)
        $call = $after.IndexOf('Complete-ProofTimings'); $call | Should -BeGreaterThan 0
        $call | Should -BeLessThan $after.IndexOf('"not covered')
        $after.Substring(0, $call) | Should -Match 'try \{ $'
    }

    It "completes them in the trap, in its own try/catch, before STOPPED and before rethrowing" {
        $trap = $script:Ast.Find({ param($n) $n -is [Management.Automation.Language.TrapStatementAst] }, $true).Extent.Text
        $trap | Should -Match 'try \{ Complete-ProofTimings [^\n]*\} catch \{ \}'
        $trap.IndexOf('Complete-ProofTimings') | Should -BeLessThan $trap.IndexOf('"STOPPED: ')
        $trap.IndexOf('Complete-ProofTimings') | Should -BeLessThan $trap.IndexOf('break')
    }

    It "sends its own retry wait through Wait-E2E as a process wait, and names the waits file for every child" {
        $script:Text | Should -Match 'Wait-E2E -Seconds 60 -Kind Process'
        $script:Text | Should -Match "\`$env:AMTE2E_WAITS_LOG = Join-Path \`$work 'waits\.jsonl'"
    }
}

Describe "proof.ps1's trap on an outage (#3391)" {
    BeforeAll {
        $script:TrapText = $script:Ast.Find({ param($n) $n -is [Management.Automation.Language.TrapStatementAst] }, $true).Extent.Text
        # Runs the proof's own trap in a child process, with $Setup before it, then an outage.
        function Invoke-Trap([string]$Setup) {
            $file = Join-Path $TestDrive "trap-$([Guid]::NewGuid().ToString('N')).ps1"
            @(
                "Import-Module '$((Join-Path $PSScriptRoot 'E2EAzDo.psm1').Replace("'", "''"))' -Force -WarningAction SilentlyContinue"
                ". '$((Join-Path $PSScriptRoot 'ProofTimings.ps1').Replace("'", "''"))'"
                "`$running = `$null; `$env:AMTE2E_WAITS_LOG = `$null"
                $Setup
                $script:TrapText
                "& (Get-Module E2EAzDo) { throw [E2EUnavailableException]::new('GET x in o returned HTTP 503 after 6 tries; Azure DevOps is unavailable. Every lease is kept.') }"
            ) | Set-Content $file
            $out = @(pwsh -NoProfile -File $file 2>&1 | ForEach-Object { "$_" })
            [pscustomobject]@{ Out = $out; Code = $LASTEXITCODE }
        }
    }

    It "still prints STOPPED last and exits 1 when the timing code throws (C1.3)" {
        $r = Invoke-Trap "`$timing = 1; function Complete-ProofTimings { throw 'timing broke' }"
        $r.Out[-1] | Should -BeLike 'STOPPED: GET x in o returned HTTP 503*'
        $r.Code | Should -Be 1
    }

    It "prints the table with result stopped before STOPPED on an outage in the final give-back (FR-010)" {
        $r = Invoke-Trap "`$timing = New-ProofTimingRun -Item 3391 -RunId t -Head h -Work '$($TestDrive.Replace("'", "''"))' -Planned 'wicore'; Add-ProofScenarioTiming -Run `$timing -Name wicore -Start -Result passed | Out-Null; Set-ProofPhase -Run `$timing -Name wicore -Phase giveBack"
        $r.Code | Should -Be 1
        $r.Out[-1] | Should -BeLike 'STOPPED: *'
        $r.Out[-2] | Should -BeLike 'proof timing: stopped in *'
        @($r.Out | Where-Object { $_ -match '^wicore\s+\| passed' }).Count | Should -Be 1
    }
}

Describe "every harness wait goes through Wait-E2E (#3391, C2.1)" {
    It "has no Start-Sleep in <File> outside Wait-E2E" -ForEach @(
        @{ File = 'tools/e2e/E2EAzDo.psm1' }, @{ File = 'tools/e2e/E2EPool.ps1' }, @{ File = 'tools/e2e/E2EPoolLeaseStore.GitRef.ps1' }, @{ File = '.specify/memory/proof.ps1' }
    ) {
        $ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot "../../$File"), [ref]$null, [ref]$null)
        $bare = @($ast.FindAll({ param($n) $n -is [Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Start-Sleep' }, $true) | Where-Object {
                $p = $_.Parent; while ($p -and -not ($p -is [Management.Automation.Language.FunctionDefinitionAst])) { $p = $p.Parent }
                -not $p -or $p.Name -ne 'Wait-E2E'
            } | ForEach-Object { "line $($_.Extent.StartLineNumber): $($_.Extent.Text)" })
        $bare | Should -BeNullOrEmpty
    }
}

Describe "proof.ps1 starts each run with an empty waits file (#3391 review)" {
    It "empties waits.jsonl after the run-id check, so a reused run id does not count an earlier run's waits" {
        $check = $script:Text.IndexOf('is already in use (found:')
        $reset = $script:Text.IndexOf('try { Set-Content -Path $env:AMTE2E_WAITS_LOG -Value $null -ErrorAction Stop } catch { $env:AMTE2E_WAITS_LOG = $null }')
        $reset | Should -BeGreaterThan $check
        $reset | Should -BeLessThan $script:Text.LastIndexOf('foreach ($d in Get-ChildItem tools/e2e/scenarios -Directory) {')
    }
}

Describe "proof timings: waits between phases (#3391 review)" {
    BeforeAll { . (Join-Path $PSScriptRoot "ProofTimings.ps1") }
    AfterAll { $env:AMTE2E_TIMING_SCENARIO = $null; $env:AMTE2E_TIMING_PHASE = $null }

    It "keeps waits after a phase closes attributed to that scenario, as other" {
        $run = New-ProofTimingRun -Item 1 -RunId r -Head h -Work $TestDrive
        Set-ProofPhase -Run $run -Name wicore -Phase seed
        Set-ProofPhase -Run $run
        $env:AMTE2E_TIMING_SCENARIO | Should -Be 'wicore'
        $env:AMTE2E_TIMING_PHASE | Should -Be 'other'
    }
}

Describe "outage timing on older runtimes (#3391 review)" {
    It "does not use Stopwatch.GetElapsedTime, which needs .NET 7" {
        Get-Content (Join-Path $PSScriptRoot 'E2EAzDo.psm1') -Raw | Should -Not -Match '::GetElapsedTime\('
    }
}
