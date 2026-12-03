# Pester 5+. Run: Invoke-Pester ./tools/e2e
# No test reaches Azure DevOps: every call the cleanup script makes is mocked.
BeforeAll {
    $script:Cleanup = Join-Path $PSScriptRoot "Remove-E2EObjects.ps1"
    Import-Module (Join-Path $PSScriptRoot "E2EAzDo.psm1") -Force
    Import-Module (Join-Path $PSScriptRoot "E2EProcess.psm1") -Force
}

Describe "Get-E2EFieldFilter" {
    It "maps <Prefix> to <Filter>" -ForEach @(
        @{ Prefix = "amt3272-"; Filter = '^Custom\.amte2e3272(?!\d)' }
        @{ Prefix = "amte2e-3272-"; Filter = '^Custom\.amte2e3272(?!\d)' }
    ) {
        Get-E2EFieldFilter -Prefix $Prefix | Should -Be $Filter
    }

    It "matches only the issue's own fields" {
        $filter = Get-E2EFieldFilter -Prefix "amte2e-3272-"
        "Custom.amte2e3272Hidden" | Should -Match $filter
        "Custom.amte2e32720Hidden" | Should -Not -Match $filter
        "Custom.amte2e3242Hidden" | Should -Not -Match $filter
        "Custom.amte2e3227IssueOnly" | Should -Not -Match $filter
    }

    It "owns no fields for a prefix with no issue number (<Prefix>)" -ForEach @(
        @{ Prefix = "amte2e-fields-" }, @{ Prefix = "amte2e-abc-" }, @{ Prefix = "amte2e-3272x-" }
    ) {
        Get-E2EFieldFilter -Prefix $Prefix | Should -BeNullOrEmpty
    }

    It "refuses '<Prefix>', which matches every e2e object" -ForEach @(
        @{ Prefix = "" }, @{ Prefix = "a" }, @{ Prefix = "amte2e" }, @{ Prefix = "amte2e-" }
    ) {
        { Get-E2EFieldFilter -Prefix $Prefix } | Should -Throw "*matches every e2e object*"
    }

    It "matches every e2e field with -All" {
        Get-E2EFieldFilter -All | Should -Be '^Custom\.amte2e'
    }

    It "refuses -All together with -Prefix" {
        { Get-E2EFieldFilter -All -Prefix "amt3272-" } | Should -Throw "*not both*"
    }
}

Describe "Remove-E2EObjects.ps1" {
    BeforeEach {
        Mock Set-E2EOrg {}
        Mock Invoke-E2ERest { [pscustomobject]@{ value = @() } }
        Mock Get-E2EProjects { @([pscustomobject]@{ name = "amte2e-3272-src" }) }
        Mock Get-E2EProcesses { @([pscustomobject]@{ name = "amte2e-3272-proc"; typeId = "t-proc" }) }
        Mock Get-E2EProjectProcessId { "t-agile" }
        Mock Get-E2EFields { @(
            [pscustomobject]@{ referenceName = "Custom.amte2e3272Kept" }
            [pscustomobject]@{ referenceName = "Custom.amte2e32720Other" }
            [pscustomobject]@{ referenceName = "Custom.amte2e3242Hidden" }
        ) }
        # Pool (#3342): one free pool project, and one pool project leased under the issue's name.
        Mock Get-E2EPoolProject { @(
            [pscustomobject]@{ Org = "nkdagility-adomt-source"; Id = "p1"; Name = "amte2e-pool-01"; Slot = 1; Lease = $null; State = "Free" }
            [pscustomobject]@{ Org = "nkdagility-adomt-source"; Id = "p2"; Name = "amte2e-3272-src"; Slot = 2; Lease = [pscustomobject]@{ Token = "m|1|run"; Expires = [datetime]::UtcNow.AddHours(-1) }; State = "Expired" }
            [pscustomobject]@{ Org = "nkdagility-adomt-source"; Id = "p3"; Name = "amte2e-3272-live"; Slot = 3; Lease = [pscustomobject]@{ Token = "m|2|live"; Expires = [datetime]::UtcNow.AddHours(1) }; State = "Held" }
            [pscustomobject]@{ Org = "nkdagility-adomt-source"; Id = "p4"; Name = "amt3278-src"; Slot = 4; Lease = [pscustomobject]@{ Token = "m|3|old"; Expires = [datetime]::UtcNow.AddHours(-1) }; State = "Expired" }
        ) }
        Mock Get-E2EPoolLease { $null }
        # Lease store (#3393): no stray records, no old lease teams.
        Mock Get-E2EPoolLeaseRecords { @() }
        Mock Remove-E2EPoolLeaseTeam {}
        Mock Reset-E2EPoolProject { "amte2e-pool-02" }
        Mock Remove-E2EProject {}
        Mock Remove-E2EProcess {}
        Mock Remove-E2EField {}
    }

    It "deletes only the issue's own fields" {
        & $script:Cleanup -Organisations "nkdagility-adomt-source" -Prefix "amte2e-3272-" | Out-Null
        Should -Invoke Remove-E2EField -Times 1 -Exactly -ParameterFilter { $ReferenceName -eq "Custom.amte2e3272Kept" }
        Should -Invoke Remove-E2EField -Times 1 -Exactly
    }

    It "never deletes a project: it gives back the issue's leased pool projects (#3342)" {
        $out = & $script:Cleanup -Organisations "nkdagility-adomt-source" -Prefix "amte2e-3272-"
        Should -Invoke Remove-E2EProject -Times 0 -Exactly
        Should -Invoke Reset-E2EPoolProject -Times 1 -Exactly -ParameterFilter { $Name -eq "amte2e-3272-src" -and $Force -and $StaleOnly }
        Should -Invoke Reset-E2EPoolProject -Times 0 -Exactly -ParameterFilter { $Name -eq "amt3278-src" }
        $out | Should -Contain "released nkdagility-adomt-source/amte2e-3272-src -> amte2e-pool-02 (cleared)"
        # A lease a live run still holds is left alone.
        Should -Invoke Reset-E2EPoolProject -Times 0 -Exactly -ParameterFilter { $Name -eq "amte2e-3272-live" }
        @($out | Where-Object { $_ -like "kept pool project nkdagility-adomt-source/amte2e-3272-live: held by a live run*" }).Count | Should -Be 1
    }

    It "gives back a pool project by the label in its lease, since it keeps its pool name (#3366)" {
        Mock Get-E2EPoolProject { @(
            [pscustomobject]@{ Org = "nkdagility-adomt-source"; Id = "p7"; Name = "amte2e-pool-07"; Slot = 7; Lease = [pscustomobject]@{ Token = "m|1|run"; Label = "amte2e-3272-p1-wicore-src"; Expires = [datetime]::UtcNow.AddHours(-1) }; State = "Expired" }
            [pscustomobject]@{ Org = "nkdagility-adomt-source"; Id = "p8"; Name = "amte2e-pool-08"; Slot = 8; Lease = [pscustomobject]@{ Token = "m|1|run"; Label = "amte2e-3359-p1-wicore-src"; Expires = [datetime]::UtcNow.AddHours(-1) }; State = "Expired" }
        ) }
        & $script:Cleanup -Organisations "nkdagility-adomt-source" -Prefix "amte2e-3272-" | Out-Null
        Should -Invoke Reset-E2EPoolProject -Times 1 -Exactly -ParameterFilter { $Name -eq "amte2e-pool-07" }
        Should -Invoke Reset-E2EPoolProject -Times 0 -Exactly -ParameterFilter { $Name -eq "amte2e-pool-08" }
    }

    It "gives back a failed take's lease on a project still named amte2e-pool-NN by its item, and no other item's (#3379)" {
        Mock Get-E2EPoolProject { @(
            [pscustomobject]@{ Org = "nkdagility-adomt-source"; Id = "p10"; Name = "amte2e-pool-10"; Slot = 10; Lease = [pscustomobject]@{ Token = "m|1|run"; Item = "3272"; Expires = [datetime]::UtcNow.AddHours(-1) }; State = "Orphaned" }
            [pscustomobject]@{ Org = "nkdagility-adomt-source"; Id = "p11"; Name = "amte2e-pool-11"; Slot = 11; Lease = [pscustomobject]@{ Token = "m|2|run"; Item = "3278"; Expires = [datetime]::UtcNow.AddHours(-1) }; State = "Orphaned" }
            [pscustomobject]@{ Org = "nkdagility-adomt-source"; Id = "p12"; Name = "amte2e-pool-12"; Slot = 12; Lease = [pscustomobject]@{ Token = "m|3|run"; Item = ""; Expires = [datetime]::UtcNow.AddHours(-1) }; State = "Orphaned" }
        ) }
        Mock Reset-E2EPoolProject { "amte2e-pool-10" }
        foreach ($prefix in "amte2e-3272-", "amt3272-") {
            $out = & $script:Cleanup -Organisations "nkdagility-adomt-source" -Prefix $prefix
            $out | Should -Contain "released nkdagility-adomt-source/amte2e-pool-10 -> amte2e-pool-10 (cleared)"
        }
        Should -Invoke Reset-E2EPoolProject -Times 2 -Exactly -ParameterFilter { $Name -eq "amte2e-pool-10" -and $StaleOnly }
        Should -Invoke Reset-E2EPoolProject -Times 0 -Exactly -ParameterFilter { $Name -in "amte2e-pool-11", "amte2e-pool-12" }
    }

    It "with -All never deletes or releases a free pool project" {
        & $script:Cleanup -Organisations "nkdagility-adomt-source" -All | Out-Null
        Should -Invoke Remove-E2EProject -Times 0 -Exactly
        Should -Invoke Reset-E2EPoolProject -Times 0 -Exactly -ParameterFilter { $Name -eq "amte2e-pool-01" }
    }

    It "with -All gives back an expired pool project of any harness name, amt<issue>- included" {
        & $script:Cleanup -Organisations "nkdagility-adomt-source" -All | Out-Null
        Should -Invoke Reset-E2EPoolProject -Times 1 -Exactly -ParameterFilter { $Name -eq "amt3278-src" -and $StaleOnly }
    }

    It "keeps a pool project whose run is still exiting on this machine, and the process it uses (#3359)" {
        Mock Get-E2EPoolProject { @(
            [pscustomobject]@{ Org = "nkdagility-adomt-source"; Id = "p5"; Name = "amte2e-3272-src"; Slot = 5; Lease = [pscustomobject]@{ Machine = [Environment]::MachineName; Pid = "4242"; Token = "x|4242|run"; Expires = [datetime]::UtcNow.AddHours(1) }; State = "Held" }
        ) }
        Mock Get-E2EProjectProcessId { "proc-in-use" }
        Mock Get-E2EProcesses { @(
            [pscustomobject]@{ name = "amte2e-3272-proc"; typeId = "proc-in-use" }
            [pscustomobject]@{ name = "amte2e-3272-free"; typeId = "proc-free" }
        ) }
        $out = & $script:Cleanup -Organisations "nkdagility-adomt-source" -Prefix "amte2e-3272-"
        Should -Invoke Reset-E2EPoolProject -Times 0 -Exactly
        $out | Should -Contain "kept pool project nkdagility-adomt-source/amte2e-3272-src: its run (pid 4242) is still running here; run the clean-up again once it has exited"
        Should -Invoke Remove-E2EProcess -Times 0 -Exactly -ParameterFilter { $Name -eq "amte2e-3272-proc" }
        Should -Invoke Remove-E2EProcess -Times 1 -Exactly -ParameterFilter { $Name -eq "amte2e-3272-free" }
    }
    It "keeps a project a run claimed between the listing and the reset" {
        Mock Reset-E2EPoolProject { throw "Project nkdagility-adomt-source/amte2e-3272-src is held by a live run (m|9|new) until later; kept." }
        $out = & $script:Cleanup -Organisations "nkdagility-adomt-source" -Prefix "amte2e-3272-"
        @($out | Where-Object { $_ -like "kept pool project nkdagility-adomt-source/amte2e-3272-src:*held by a live run*" }).Count | Should -Be 1
    }

    It "with -ClearPool gives back every leased pool project and touches no process or field" {
        & $script:Cleanup -Organisations "nkdagility-adomt-source" -ClearPool | Out-Null
        Should -Invoke Reset-E2EPoolProject -Times 1 -Exactly -ParameterFilter { $Name -eq "amte2e-3272-src" -and $Force }
        Should -Invoke Remove-E2EProcess -Times 0 -Exactly
        Should -Invoke Remove-E2EField -Times 0 -Exactly
        Should -Invoke Remove-E2EProject -Times 0 -Exactly
    }

    It "stops at an outage instead of going on to release another pool project (#3351)" {
        Mock Reset-E2EPoolProject { & (Get-Module E2EAzDo) { throw [E2EUnavailableException]::new("GET x in nkdagility-adomt-source returned HTML instead of JSON after 4 tries; Azure DevOps is unavailable. Every lease is kept.") } }
        { & $script:Cleanup -Organisations "nkdagility-adomt-source" -All } | Should -Throw "*returned HTML instead of JSON*"
        Should -Invoke Reset-E2EPoolProject -Times 1 -Exactly
    }

    It "with -ClearPool stops at an outage instead of going on to release another pool project (#3351)" {
        Mock Reset-E2EPoolProject { & (Get-Module E2EAzDo) { throw [E2EUnavailableException]::new("GET x in nkdagility-adomt-source returned HTML instead of JSON after 4 tries; Azure DevOps is unavailable. Every lease is kept.") } }
        { & $script:Cleanup -Organisations "nkdagility-adomt-source" -ClearPool } | Should -Throw "*returned HTML instead of JSON*"
        Should -Invoke Reset-E2EPoolProject -Times 1 -Exactly
    }

    It "refuses -ClearPool with -Prefix or -All" {
        { & $script:Cleanup -Organisations "nkdagility-adomt-source" -ClearPool -All } | Should -Throw "*on its own*"
    }

    It "with -WhatIf lists what it would do and changes nothing" {
        $out = & $script:Cleanup -Organisations "nkdagility-adomt-source" -Prefix "amte2e-3272-" -WhatIf 6>&1
        Should -Invoke Remove-E2EProject -Times 0 -Exactly
        Should -Invoke Reset-E2EPoolProject -Times 0 -Exactly
        $out | Should -Contain "would release nkdagility-adomt-source/amte2e-3272-src -> amte2e-pool-02 (held by m|1|run)"
        Should -Invoke Remove-E2EProcess -Times 0 -Exactly
        Should -Invoke Remove-E2EField -Times 0 -Exactly
        $out | Should -Contain "would delete process nkdagility-adomt-source/amte2e-3272-proc"
        $out | Should -Contain "would delete field nkdagility-adomt-source/Custom.amte2e3272Kept"
        $out | Should -Not -Contain "would delete field nkdagility-adomt-source/Custom.amte2e3242Hidden"
    }

    It "deletes no fields for a prefix with no issue number, and exits 1" {
        & $script:Cleanup -Organisations "nkdagility-adomt-source" -Prefix "amte2e-fields-" 3>$null | Out-Null
        $LASTEXITCODE | Should -Be 1
        Should -Invoke Remove-E2EField -Times 0 -Exactly
        Should -Invoke Remove-E2EProject -Times 0 -Exactly
    }

    It "refuses '<Prefix>' before deleting anything" -ForEach @(@{ Prefix = "amte2e-" }, @{ Prefix = "amte2e" }) {
        { & $script:Cleanup -Organisations "nkdagility-adomt-source" -Prefix $Prefix } | Should -Throw "*matches every e2e object*"
        Should -Invoke Remove-E2EProject -Times 0 -Exactly
        Should -Invoke Remove-E2EField -Times 0 -Exactly
    }

    It "refuses a run with neither -Prefix nor -All" {
        { & $script:Cleanup -Organisations "nkdagility-adomt-source" } | Should -Throw "*-All for every e2e object*"
        Should -Invoke Remove-E2EProject -Times 0 -Exactly
    }

    It "with -All deletes every e2e field" {
        & $script:Cleanup -Organisations "nkdagility-adomt-source" -All | Out-Null
        Should -Invoke Remove-E2EField -Times 3 -Exactly
    }
}

Describe "Remove-E2EObjects.ps1 never pulls a process from under another run (#3362)" {
    BeforeEach {
        Mock Set-E2EOrg {}
        Mock Invoke-E2ERest { [pscustomobject]@{ value = @() } }
        Mock Get-E2EProjects { @() }
        Mock Get-E2EProcesses { @([pscustomobject]@{ name = "amte2e-3362-a-process"; typeId = "t-a" }, [pscustomobject]@{ name = "amte2e-3362-b-process"; typeId = "t-b" }) }
        Mock Get-E2EFields { @() }
        Mock Get-E2EPoolProject { @(
            [pscustomobject]@{ Id = "p5"; Name = "amte2e-3999-tgt"; Slot = 5; Lease = [pscustomobject]@{ Token = "m|9|other" }; State = "Held" }
        ) }
        Mock Get-E2EProjectProcessId { "t-agile" }
        Mock Get-E2EPoolLease { $null }
        Mock Remove-E2EProcess {}
        Mock Start-Sleep {}
    }

    It "keeps a process a project is on and deletes the rest" {
        Mock Invoke-E2ERest { [pscustomobject]@{ projects = @([pscustomobject]@{ name = "amte2e-pool-07" }) } } -ParameterFilter { $Path -like "_apis/work/processes/t-a?*" }
        $out = & (Join-Path $PSScriptRoot "Remove-E2EObjects.ps1") -Organisations "nkdagility-adomt-source" -Prefix "amte2e-3362-"
        $out | Should -Contain "kept process nkdagility-adomt-source/amte2e-3362-a-process: in use by amte2e-pool-07"
        Should -Invoke Remove-E2EProcess -Times 0 -Exactly -ParameterFilter { $Name -eq "amte2e-3362-a-process" }
        Should -Invoke Remove-E2EProcess -Times 1 -Exactly -ParameterFilter { $Name -eq "amte2e-3362-b-process" }
        @($out | Where-Object { $_ -like "LEFTOVERS*" }).Count | Should -Be 0
    }

    It "keeps a process a leased pool project is on" {
        Mock Get-E2EProjectProcessId { "t-b" } -ParameterFilter { $ProjectId -eq "p5" }
        $out = & (Join-Path $PSScriptRoot "Remove-E2EObjects.ps1") -Organisations "nkdagility-adomt-source" -Prefix "amte2e-3362-"
        $out | Should -Contain "kept process nkdagility-adomt-source/amte2e-3362-b-process: in use by amte2e-3999-tgt"
        Should -Invoke Remove-E2EProcess -Times 0 -Exactly -ParameterFilter { $Name -eq "amte2e-3362-b-process" }
    }

    It "stops on an outage during the delete and never sends it again" {
        Mock Remove-E2EProcess { & (Get-Module E2EAzDo) { throw [E2EUnavailableException]::new("DELETE _apis/work/processes/t-a in org returned HTTP 503; it is not sent again") } }
        { & (Join-Path $PSScriptRoot "Remove-E2EObjects.ps1") -Organisations "nkdagility-adomt-source" -Prefix "amte2e-3362-" } | Should -Throw "*HTTP 503*"
        Should -Invoke Remove-E2EProcess -Times 1 -Exactly
    }

    It "passes an outage on from the <Catch> catch" -ForEach @(
        @{ Catch = "recycle bin" }, @{ Catch = "field" }
    ) {
        if ($Catch -eq "recycle bin") { Mock Invoke-E2ERest { & (Get-Module E2EAzDo) { throw [E2EUnavailableException]::new("GET projects returned HTTP 503 after 6 tries") } } -ParameterFilter { $Path -like "_apis/projects?stateFilter=deleted*" } }
        else { Mock Get-E2EFields { @([pscustomobject]@{ referenceName = "Custom.amte2e3362X" }) }; Mock Remove-E2EField { & (Get-Module E2EAzDo) { throw [E2EUnavailableException]::new("DELETE field returned HTTP 503") } } }
        { & (Join-Path $PSScriptRoot "Remove-E2EObjects.ps1") -Organisations "nkdagility-adomt-source" -Prefix "amte2e-3362-" } | Should -Throw "*HTTP 503*"
    }
}