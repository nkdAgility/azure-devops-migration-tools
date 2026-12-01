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
        $script:Text | Should -Match "if \(\`$unavailable\) \{ & \`$progress ""Azure DevOps unavailable: pool projects kept leased"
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
