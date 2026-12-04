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
        $script:Text | Should -Match "trap \{[^\n]*E2EUnavailableException[^\n]*""STOPPED: "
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
        Mock Get-E2EProcesses { @([pscustomobject]@{ name = "amte2e-3389-p$((Get-Date).AddHours(-40).ToString('MMddHHmm'))abc-wicore-process"; typeId = "t-old" }) }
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
        $sweep | Should -BeLessThan $script:Text.IndexOf('New-Item -ItemType Directory -Force $work')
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
