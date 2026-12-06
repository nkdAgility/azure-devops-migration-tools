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

# A dated run id tells when its run started (#3389): proof.ps1's ids start with MMddHHmm, read in local time.
Describe "Get-E2EDatedRunAge (#3389)" {
    BeforeAll { $script:Now = [datetime]::new(2026, 12, 4, 12, 0, 0) }

    It "reads the age of <Name>" -ForEach @(
        @{ Name = "amte2e-3389-p12021200a1b2c3-wicore-process"; Hours = 48 }
        @{ Name = "amte2e-3389-p12030000a1b2c3-wicore-fresh-tgt"; Hours = 36 }
        @{ Name = "amte2e-3389-p12041100a1b2c3"; Hours = 1 }
        # A Test-E2EPool.ps1 id: the date plus a run counter.
        @{ Name = "amte2e-3342-p120212002-wicore-process"; Hours = 48 }
    ) {
        (Get-E2EDatedRunAge $Name -Now $script:Now).TotalHours | Should -Be $Hours
    }

    It "reads a date up to 26 hours ahead (another machine's time zone) as this year" {
        (Get-E2EDatedRunAge "amte2e-3389-p12051400abc" -Now $script:Now).TotalHours | Should -Be -26
    }

    It "reads a date further ahead as last year" {
        (Get-E2EDatedRunAge "amte2e-3389-p12051500abc" -Now $script:Now).TotalDays | Should -BeGreaterThan 300
    }

    It "reads 1 January on 31 December as next year, from a machine ahead (another time zone)" {
        (Get-E2EDatedRunAge "amte2e-3389-p01010000abc" -Now ([datetime]::new(2026, 12, 31, 23, 0, 0))).TotalHours | Should -Be -1
    }

    It "with -Least gives the least age the run can have in any time zone: 26 hours less" {
        (Get-E2EDatedRunAge "amte2e-3389-p12021200abc" -Now $script:Now -Least).TotalHours | Should -Be 22
        # A run made 12 real hours ago at UTC-12 reads 38 hours old at UTC+14; it is not old enough for a 36-hour sweep.
        (Get-E2EDatedRunAge "amte2e-3389-p12022200abc" -Now $script:Now).TotalHours | Should -Be 38
        (Get-E2EDatedRunAge "amte2e-3389-p12022200abc" -Now $script:Now -Least).TotalHours | Should -Be 12
    }

    It "reads 31 December on 1 January as last year, a day old" {
        (Get-E2EDatedRunAge "amte2e-3389-p12311200abc" -Now ([datetime]::new(2027, 1, 1, 12, 0, 0))).TotalHours | Should -Be 24
    }

    It "never matches <Name>" -ForEach @(
        @{ Name = "amte2e-3389b-p12021200abc-x" }, @{ Name = "amte2e-pool-07" }, @{ Name = "amte2e-3389-pmine-wicore" }
        @{ Name = "amte2e-3389-p1202120-x" }, @{ Name = "xamte2e-3389-p12021200abc" }, @{ Name = "amte2e-agile" }
        @{ Name = "amte2e-3389-p13021200abc" }, @{ Name = "amt3389-p12021200abc" }
    ) {
        Get-E2EDatedRunAge $Name -Now $script:Now | Should -BeNullOrEmpty
    }
}

Describe "Remove-E2EProcess -Id (#3389)" {
    It "deletes the id only while it is still the process of that name" {
        Mock Invoke-E2ERest -ModuleName E2EAzDo { [pscustomobject]@{ name = "amte2e-3389-p12021200abc-wicore-process" } }
        Remove-E2EProcess "amte2e-3389-p12021200abc-wicore-process" -Org "nkdagility-adomt-source" -Id "t-1"
        Should -Invoke Invoke-E2ERest -ModuleName E2EAzDo -Times 1 -Exactly -ParameterFilter { $Method -eq "DELETE" -and $Path -eq "_apis/work/processes/t-1" }
    }

    It "refuses an id whose process has another name" {
        Mock Invoke-E2ERest -ModuleName E2EAzDo { [pscustomobject]@{ name = "Customer Agile" } }
        { Remove-E2EProcess "amte2e-3389-p12021200abc-wicore-process" -Org "nkdagility-adomt-source" -Id "t-1" } | Should -Throw "*now named 'Customer Agile'*"
        Should -Invoke Invoke-E2ERest -ModuleName E2EAzDo -Times 0 -Exactly -ParameterFilter { $Method -eq "DELETE" }
    }
}

# Listings read every page (#3389 FR-006): an org with more than 500 projects must not hide the rest.
Describe "project listings page past `$top (#3389)" {
    It "<Fn> reads every page" -ForEach @(@{ Fn = "Get-E2EProjects" }, @{ Fn = "Get-E2EGuardedProjects" }) {
        Mock Invoke-E2ERest -ModuleName E2EAzDo {
            $skip = if ($Path -match '\$skip=(\d+)') { [int]$Matches[1] } else { 0 }
            $n = if ($skip -eq 0) { 500 } elseif ($skip -eq 500) { 3 } else { 0 }
            [pscustomobject]@{ value = @(for ($i = 0; $i -lt $n; $i++) { [pscustomobject]@{ id = "p$($skip + $i)"; name = "amte2e-pool-x$($skip + $i)" } }) }
        } -ParameterFilter { $Path -like "_apis/projects?*" }
        @(& $Fn -Org "nkdagility-adomt-source").Count | Should -Be 503
    }

    It "reads every page of the recycle bin" {
        Mock Invoke-E2ERest -ModuleName E2EAzDo {
            $skip = if ($Path -match '\$skip=(\d+)') { [int]$Matches[1] } else { 0 }
            $n = if ($skip -eq 0) { 500 } elseif ($skip -eq 500) { 1 } else { 0 }
            [pscustomobject]@{ value = @(for ($i = 0; $i -lt $n; $i++) { [pscustomobject]@{ id = "d$($skip + $i)"; name = "amte2e-x-$($skip + $i)" } }) }
        } -ParameterFilter { $Path -like "_apis/projects?stateFilter=deleted*" }
        @(Get-E2EProjectList -Org "nkdagility-adomt-source" -StateFilter deleted).Count | Should -Be 501
    }
}

Describe "Remove-E2EObjects.ps1" {
    BeforeEach {
        Mock Set-E2EOrg {}
        Mock Invoke-E2ERest { [pscustomobject]@{ value = @() } }
        Mock Get-E2EProjects { @([pscustomobject]@{ name = "amte2e-3272-src" }) }
        Mock Get-E2EProjectList { @() }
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
        Mock Get-E2EProjectList { @() }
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
        if ($Catch -eq "recycle bin") { Mock Get-E2EProjectList { & (Get-Module E2EAzDo) { throw [E2EUnavailableException]::new("GET projects returned HTTP 503 after 6 tries") } } -ParameterFilter { $StateFilter -eq "deleted" } }
        else { Mock Get-E2EFields { @([pscustomobject]@{ referenceName = "Custom.amte2e3362X" }) }; Mock Remove-E2EField { & (Get-Module E2EAzDo) { throw [E2EUnavailableException]::new("DELETE field returned HTTP 503") } } }
        { & (Join-Path $PSScriptRoot "Remove-E2EObjects.ps1") -Organisations "nkdagility-adomt-source" -Prefix "amte2e-3362-" } | Should -Throw "*HTTP 503*"
    }
}
# The start-of-proof sweep (#3389): -OlderThanHours removes only what runs at least that old left, by dated run id.
Describe "Remove-E2EObjects.ps1 -OlderThanHours (#3389)" {
    BeforeAll {
        $Tgt = "nkdagility-adomt-target"
        # The sweep reads the least age a run can have (26 hours less than by this clock), so old is 36 + 26 hours.
        $Old = (Get-Date).AddHours(-70).ToString("MMddHHmm")
        $Young = (Get-Date).AddHours(-50).ToString("MMddHHmm")
        $Ahead = (Get-Date).AddHours(20).ToString("MMddHHmm")
        $script:Sweep = { param([hashtable]$More = @{}) & (Join-Path $PSScriptRoot "Remove-E2EObjects.ps1") -Organisations $Tgt -OlderThanHours 36 -SkipFields @More }
        $script:NotFound = { throw [Microsoft.PowerShell.Commands.HttpResponseException]::new("not found", [Net.Http.HttpResponseMessage]::new([Net.HttpStatusCode]::NotFound)) }
    }
    BeforeEach {
        Mock Set-E2EOrg {}
        Mock Start-Sleep {}
        # No project is on any process unless a test says so.
        Mock Invoke-E2ERest { [pscustomobject]@{ value = @(); projects = @() } }
        Mock Get-E2EProjectList { @(
            [pscustomobject]@{ id = "f-old"; name = "amte2e-3389-p$($Old)abc123-wicore-fresh-tgt-fresh" }
            [pscustomobject]@{ id = "f-young"; name = "amte2e-3389-p$($Young)abc123-wicore-fresh-tgt-fresh" }
            [pscustomobject]@{ id = "f-near"; name = "amte2e-3389b-p$($Old)abc123-wicore-fresh-tgt-fresh" }
            [pscustomobject]@{ id = "f-undated"; name = "amte2e-3389-pmine-wicore-fresh-tgt-fresh" }
            [pscustomobject]@{ id = "s-old"; name = "amte2e-3389-p$($Old)abc123-wicore-src" }
            [pscustomobject]@{ id = "pool1"; name = "amte2e-pool-01" }
            [pscustomobject]@{ id = "pool2"; name = "amte2e-pool-02" }
        ) }
        Mock Get-E2EProjectList { @([pscustomobject]@{ id = "r-old"; name = "amte2e-3389-p$($Old)def456-wicore-fresh-tgt-fresh" }, [pscustomobject]@{ id = "r-young"; name = "amte2e-3389-p$($Young)def456-wicore-fresh-tgt-fresh" }) } -ParameterFilter { $StateFilter -eq "deleted" }
        Mock Get-E2EProcesses { @(
            [pscustomobject]@{ name = "amte2e-agile"; typeId = "t-agile" }
            [pscustomobject]@{ name = "amte2e-3389-p$($Old)abc123-wicore-process"; typeId = "t-old" }
            [pscustomobject]@{ name = "amte2e-3342-p$($Old)2-wicore-process"; typeId = "t-pooltest" }
            [pscustomobject]@{ name = "amte2e-3389-p$($Young)abc123-wicore-process"; typeId = "t-young" }
            [pscustomobject]@{ name = "amte2e-3389-p$($Ahead)abc123-wicore-process"; typeId = "t-ahead" }
            [pscustomobject]@{ name = "amte2e-3389b-p$($Old)abc123-wicore-process"; typeId = "t-near" }
            [pscustomobject]@{ name = "amte2e-3389-pmine-wicore-process"; typeId = "t-undated" }
            [pscustomobject]@{ name = "amte2e-fields-old"; typeId = "t-fields" }
        ) }
        Mock Get-E2EFields { @([pscustomobject]@{ referenceName = "Custom.amte2e3389Old" }) }
        Mock Get-E2EPoolProject { @(
            [pscustomobject]@{ Org = $Tgt; Id = "pool3"; Name = "amte2e-pool-03"; Slot = 3; Lease = $null; State = "Free" }
            foreach ($n in 4..7) { [pscustomobject]@{ Org = $Tgt; Id = "pool$n"; Name = "amte2e-pool-0$n"; Slot = $n; Lease = [pscustomobject]@{ Run = "proof-3389-$($Old)a$n"; Token = "m|$n|r"; Expires = [datetime]::UtcNow.AddHours(-30) }; State = "Expired" } }
            [pscustomobject]@{ Org = $Tgt; Id = "pool8"; Name = "amte2e-pool-08"; Slot = 8; Lease = [pscustomobject]@{ Run = "proof-3389-$($Young)a8"; Token = "m|8|r"; Expires = [datetime]::UtcNow.AddHours(-1) }; State = "Expired" }
            [pscustomobject]@{ Org = $Tgt; Id = "pool9"; Name = "amte2e-pool-09"; Slot = 9; Lease = [pscustomobject]@{ Run = "test3342-abc"; Token = "m|9|r"; Expires = [datetime]::UtcNow.AddHours(-1) }; State = "Expired" }
        ) }
        Mock Get-E2EPoolLease { $null }
        Mock Get-E2EPoolLease { [pscustomobject]@{ Run = "x" } } -ParameterFilter { $ProjectId -eq "s-old" }
        Mock Get-E2EProjectProcessId { "t-agile" }
        Mock Reset-E2EPoolProject { "amte2e-pool-0X" }
        Mock Remove-E2EDisposableProject { $true }
        Mock Remove-E2EProject {}
        Mock Remove-E2EProcess {}
        Mock Remove-E2EField {}
    }

    It "gives back at most 3 pool projects whose lease names a run that old, and never a younger or undated one" {
        $out = & $script:Sweep
        Should -Invoke Reset-E2EPoolProject -Times 3 -Exactly -ParameterFilter { $Force -and $StaleOnly }
        Should -Invoke Reset-E2EPoolProject -Times 0 -Exactly -ParameterFilter { $Name -in "amte2e-pool-03", "amte2e-pool-08", "amte2e-pool-09" }
        @($out | Where-Object { $_ -like "kept pool project $($Tgt)/amte2e-pool-08: too young*" }).Count | Should -Be 1
        @($out | Where-Object { $_ -like "left for the next run: pool project $($Tgt)/amte2e-pool-07*" }).Count | Should -Be 1
    }

    It "deletes only an old -fresh project, by its id, and destroys old recycled ones" {
        $out = & $script:Sweep
        Should -Invoke Remove-E2EDisposableProject -Times 1 -Exactly
        Should -Invoke Remove-E2EDisposableProject -Times 1 -Exactly -ParameterFilter { $Id -eq "f-old" -and $Name -eq "amte2e-3389-p$($Old)abc123-wicore-fresh-tgt-fresh" -and $Org -eq $Tgt }
        Should -Invoke Invoke-E2ERest -Times 1 -Exactly -ParameterFilter { $Method -eq "DELETE" -and $Path -like "_apis/projects/f-old?hardDelete=true" }
        Should -Invoke Invoke-E2ERest -Times 1 -Exactly -ParameterFilter { $Method -eq "DELETE" -and $Path -like "_apis/projects/r-old?hardDelete=true" }
        Should -Invoke Invoke-E2ERest -Times 0 -Exactly -ParameterFilter { $Method -eq "DELETE" -and $Path -like "_apis/projects/r-young*" }
        $out | Should -Contain "removed fresh project $($Tgt)/amte2e-3389-p$($Old)abc123-wicore-fresh-tgt-fresh"
        @($out | Where-Object { $_ -like "kept project $($Tgt)/amte2e-3389-p$($Young)abc123-wicore-fresh-tgt-fresh: too young*" }).Count | Should -Be 1
    }

    It "never deletes a pool slot, the lease-store project or a project that is not -fresh" {
        $out = & $script:Sweep
        Should -Invoke Remove-E2EProject -Times 0 -Exactly
        Should -Invoke Invoke-E2ERest -Times 0 -Exactly -ParameterFilter { $Method -eq "DELETE" -and $Path -like "_apis/projects/pool*" }
        Should -Invoke Invoke-E2ERest -Times 0 -Exactly -ParameterFilter { $Method -eq "DELETE" -and $Path -like "_apis/projects/s-old*" }
        @($out | Where-Object { $_ -like "kept project $($Tgt)/amte2e-3389-p$($Old)abc123-wicore-src: protected*" }).Count | Should -Be 1
    }

    It "deletes old processes by the type id it checked, and keeps young, future-dated, undated and near-miss ones" {
        $out = & $script:Sweep
        Should -Invoke Remove-E2EProcess -Times 2 -Exactly
        Should -Invoke Remove-E2EProcess -Times 1 -Exactly -ParameterFilter { $Id -eq "t-old" }
        # A Test-E2EPool.ps1 run id (date plus counter) is swept when old.
        Should -Invoke Remove-E2EProcess -Times 1 -Exactly -ParameterFilter { $Id -eq "t-pooltest" }
        @($out | Where-Object { $_ -like "kept process $($Tgt)/amte2e-3389-p$($Young)abc123-wicore-process: too young*" }).Count | Should -Be 1
        @($out | Where-Object { $_ -like "kept process $($Tgt)/amte2e-3389-p$($Ahead)abc123-wicore-process: too young*" }).Count | Should -Be 1
        $out | Should -Contain "removed process $($Tgt)/amte2e-3389-p$($Old)abc123-wicore-process"
    }

    It "keeps a process a project is still on" {
        Mock Invoke-E2ERest { [pscustomobject]@{ projects = @([pscustomobject]@{ name = "amte2e-pool-05" }) } } -ParameterFilter { $Path -like "_apis/work/processes/t-old?*" }
        $out = & $script:Sweep
        Should -Invoke Remove-E2EProcess -Times 0 -Exactly -ParameterFilter { $Id -eq "t-old" }
        $out | Should -Contain "kept process $($Tgt)/amte2e-3389-p$($Old)abc123-wicore-process: in use by amte2e-pool-05"
    }

    It "keeps an old -fresh project while its run still holds a pool lease in any org" {
        Mock Get-E2EPoolProject { @([pscustomobject]@{ Org = $Tgt; Id = "pool4"; Name = "amte2e-pool-04"; Slot = 4; Lease = [pscustomobject]@{ Run = "proof-3389-$($Old)abc123"; Token = "m|4|r"; Expires = [datetime]::UtcNow.AddHours(1) }; State = "Held" }) }
        $out = & $script:Sweep
        Should -Invoke Remove-E2EDisposableProject -Times 0 -Exactly
        $out | Should -Contain "kept project $($Tgt)/amte2e-3389-p$($Old)abc123-wicore-fresh-tgt-fresh: its run still holds a pool lease"
    }

    It "takes over leases as its own owner, never the calling proof's, and restores the proof's afterwards" {
        $env:AMTE2E_POOL_OWNER = "1:proof-3389-mine"
        try {
            Mock Reset-E2EPoolProject { $global:SeenOwner = $env:AMTE2E_POOL_OWNER; throw "switch failed" }
            $out = & $script:Sweep
            $global:SeenOwner | Should -Match '^\d+:sweep-[0-9a-f]{12}$'
            $env:AMTE2E_POOL_OWNER | Should -Be "1:proof-3389-mine"
            @($out | Where-Object { $_ -like "  could not remove pool project lease*switch failed" }).Count | Should -Be 3
        } finally { $env:AMTE2E_POOL_OWNER = $null }
    }

    It "counts a process deleted by another run since the listing as removed, and goes on" {
        Mock Invoke-E2ERest $script:NotFound -ParameterFilter { $Path -like "_apis/work/processes/t-old?*" }
        $out = & $script:Sweep
        $out | Should -Contain "removed process $($Tgt)/amte2e-3389-p$($Old)abc123-wicore-process (already gone)"
        Should -Invoke Remove-E2EProcess -Times 0 -Exactly -ParameterFilter { $Id -eq "t-old" }
        Should -Invoke Remove-E2EProcess -Times 1 -Exactly -ParameterFilter { $Id -eq "t-pooltest" }
    }

    It "counts a delete that finds nothing as removed" {
        Mock Remove-E2EProcess $script:NotFound
        Mock Remove-E2EDisposableProject { $false }
        Mock Invoke-E2ERest $script:NotFound -ParameterFilter { $Method -eq "DELETE" }
        $out = & $script:Sweep
        $LASTEXITCODE | Should -Be 0
        $out | Should -Contain "removed process $($Tgt)/amte2e-3389-p$($Old)abc123-wicore-process (already gone)"
        @($out | Where-Object { $_ -like "LEFTOVERS*" }).Count | Should -Be 0
    }

    It "retries a process in use, then reports it and goes on" {
        Mock Remove-E2EProcess { $e = [Management.Automation.ErrorRecord]::new([Exception]::new("409"), "x", "InvalidOperation", $null); $e.ErrorDetails = [Management.Automation.ErrorDetails]::new('{"message":"The process is in use by a project."}'); throw $e } -ParameterFilter { $Id -eq "t-old" }
        $out = & $script:Sweep
        Should -Invoke Remove-E2EProcess -Times 4 -Exactly -ParameterFilter { $Id -eq "t-old" }
        Should -Invoke Remove-E2EProcess -Times 1 -Exactly -ParameterFilter { $Id -eq "t-pooltest" }
        @($out | Where-Object { $_ -like "  could not remove process $($Tgt)/amte2e-3389-p$($Old)abc123-wicore-process: The process is in use*" }).Count | Should -Be 1
        $LASTEXITCODE | Should -Be 1
    }

    It "stops after 50 deletes and lists what it left" {
        Mock Get-E2EProcesses { foreach ($i in 1..55) { [pscustomobject]@{ name = "amte2e-3389-p$($Old)n$i-x-process"; typeId = "t$i" } } }
        Mock Get-E2EProjectList { @() }
        Mock Get-E2EProjectList { @() } -ParameterFilter { $StateFilter -eq "deleted" }
        Mock Get-E2EPoolProject { @() }
        $out = & $script:Sweep
        Should -Invoke Remove-E2EProcess -Times 50 -Exactly
        @($out | Where-Object { $_ -like "left for the next run: process *" }).Count | Should -Be 5
    }

    It "stops trying to destroy recycled projects once Azure DevOps refuses, and still reaches the processes" {
        Mock Get-E2EProjectList { @() }
        Mock Get-E2EProjectList { foreach ($i in 1..60) { [pscustomobject]@{ id = "r$i"; name = "amte2e-3389-p$($Old)r$i-wicore-src" } } } -ParameterFilter { $StateFilter -eq "deleted" }
        Mock Invoke-E2ERest { $e = [Management.Automation.ErrorRecord]::new([Exception]::new("400"), "x", "InvalidOperation", $null); $e.ErrorDetails = [Management.Automation.ErrorDetails]::new('{"message":"VS800076: Hard deleting projects is not allowed on Azure DevOps Services."}'); throw $e } -ParameterFilter { $Method -eq "DELETE" }
        $out = & $script:Sweep
        Should -Invoke Invoke-E2ERest -Times 1 -Exactly -ParameterFilter { $Method -eq "DELETE" }
        $out | Should -Contain "kept 59 more recycled project(s) in $($Tgt): Azure DevOps refuses to destroy them; it purges them itself"
        Should -Invoke Remove-E2EProcess -Times 1 -Exactly -ParameterFilter { $Id -eq "t-old" }
    }

    It "stops after 5 minutes and lists what it left" {
        $script:Clock = 0
        Mock Get-Date { $script:Clock++; if ($script:Clock -le 2) { [datetime]::Now } else { [datetime]::Now.AddMinutes(6) } }
        $out = & $script:Sweep
        Should -Invoke Remove-E2EProcess -Times 0 -Exactly
        Should -Invoke Remove-E2EDisposableProject -Times 0 -Exactly
        @($out | Where-Object { $_ -like "left for the next run: process $($Tgt)/amte2e-3389-p$($Old)abc123-wicore-process" }).Count | Should -Be 1
    }

    It "with -SkipFields leaves every field alone and exits 0 when nothing failed" {
        & $script:Sweep | Out-Null
        $LASTEXITCODE | Should -Be 0
        Should -Invoke Remove-E2EField -Times 0 -Exactly
        Should -Invoke Get-E2EFields -Times 0 -Exactly
    }

    It "stops on an outage" {
        Mock Remove-E2EProcess { & (Get-Module E2EAzDo) { throw [E2EUnavailableException]::new("DELETE x returned HTTP 503") } }
        { & $script:Sweep } | Should -Throw "*HTTP 503*"
        Should -Invoke Remove-E2EProcess -Times 1 -Exactly
    }

    It "refuses -OlderThanHours with <With>" -ForEach @(@{ With = "-Prefix"; More = @{ Prefix = "amte2e-3389-" } }, @{ With = "-All"; More = @{ All = $true } }, @{ With = "-ClearPool"; More = @{ ClearPool = $true } }) {
        { & $script:Sweep $More } | Should -Throw "*-OlderThanHours*"
        Should -Invoke Remove-E2EProcess -Times 0 -Exactly
    }
}

# The proof removes its own run's objects with -Prefix and -SkipFields (#3389); without -SkipFields nothing changes (FR-008).
Describe "Remove-E2EObjects.ps1 -SkipFields with -Prefix (#3389)" {
    BeforeEach {
        Mock Set-E2EOrg {}
        Mock Invoke-E2ERest { [pscustomobject]@{ value = @(); projects = @() } }
        Mock Get-E2EProjects { @() }
        Mock Get-E2EProjectList { @() }
        Mock Get-E2EProcesses { @([pscustomobject]@{ name = "amte2e-3389-p12041100abc-wicore-process"; typeId = "t-run" }) }
        Mock Get-E2EFields { @([pscustomobject]@{ referenceName = "Custom.amte2e3389X" }) }
        Mock Get-E2EPoolProject { @() }
        Mock Get-E2EPoolLease { $null }
        Mock Remove-E2EProcess {}
        Mock Remove-E2EField {}
    }

    It "deletes the run's processes by checked id, no field, and exits 0" {
        & (Join-Path $PSScriptRoot "Remove-E2EObjects.ps1") -Organisations "nkdagility-adomt-source" -Prefix "amte2e-3389-p12041100abc-" -SkipFields 3>$null | Out-Null
        $LASTEXITCODE | Should -Be 0
        Should -Invoke Remove-E2EProcess -Times 1 -Exactly -ParameterFilter { $Id -eq "t-run" }
        Should -Invoke Remove-E2EField -Times 0 -Exactly
    }

    It "without -SkipFields deletes by name and the issue's fields, as before" {
        & (Join-Path $PSScriptRoot "Remove-E2EObjects.ps1") -Organisations "nkdagility-adomt-source" -Prefix "amte2e-3389-" | Out-Null
        Should -Invoke Remove-E2EProcess -Times 1 -Exactly -ParameterFilter { $Name -eq "amte2e-3389-p12041100abc-wicore-process" -and -not $Id }
        Should -Invoke Remove-E2EField -Times 1 -Exactly
    }
}
