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
