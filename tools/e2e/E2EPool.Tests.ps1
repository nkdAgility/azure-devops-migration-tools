# Pester 5+. Run: Invoke-Pester ./tools/e2e
# The scratch project pool (#3342). No test reaches Azure DevOps: Invoke-E2ERest is mocked inside the module.
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot "E2EAzDo.psm1") -Force -WarningAction SilentlyContinue
    Mock -ModuleName E2EAzDo Write-Host {}
}

Describe "lease text" {
    BeforeEach { $env:AMTE2E_POOL_OWNER = "4242:runA" }

    It "round-trips slot, owner and expiry" {
        $exp = [datetime]::UtcNow.AddHours(2)
        $l = ConvertFrom-E2EPoolLease (ConvertTo-E2EPoolLease -Slot 7 -Claimed ([datetime]::UtcNow) -Expires $exp -Item 3342)
        $l.Slot | Should -Be 7
        $l.Pid | Should -Be "4242"
        $l.Run | Should -Be "runA"
        $l.Item | Should -Be "3342"
        $l.Token | Should -Be "$([Environment]::MachineName)|4242|runA"
        [Math]::Abs(($l.Expires - $exp).TotalSeconds) | Should -BeLessThan 1
    }

    It "reads text that is not a lease as no lease" {
        ConvertFrom-E2EPoolLease "a team" | Should -BeNullOrEmpty
        ConvertFrom-E2EPoolLease "" | Should -BeNullOrEmpty
    }
}

Describe "lease state" {
    It "is <State> for <Case>" -ForEach @(
        @{ Case = "no lease"; State = "Free"; Lease = $null }
        @{ Case = "a past expiry"; State = "Expired"; Lease = [pscustomobject]@{ Expires = [datetime]::UtcNow.AddMinutes(-1); Machine = "elsewhere"; Pid = "" } }
        @{ Case = "another machine's live lease"; State = "Held"; Lease = [pscustomobject]@{ Expires = [datetime]::UtcNow.AddHours(1); Machine = "elsewhere"; Pid = "1" } }
        @{ Case = "a hand run (no pid)"; State = "Held"; Lease = [pscustomobject]@{ Expires = [datetime]::UtcNow.AddHours(1); Machine = [Environment]::MachineName; Pid = "" } }
        @{ Case = "this machine, owner running past expiry"; State = "Held"; Lease = [pscustomobject]@{ Expires = [datetime]::UtcNow.AddMinutes(-30); Machine = [Environment]::MachineName; Pid = "$PID" } }
        @{ Case = "this machine, owner running"; State = "Held"; Lease = [pscustomobject]@{ Expires = [datetime]::UtcNow.AddHours(1); Machine = [Environment]::MachineName; Pid = "$PID" } }
    ) {
        InModuleScope E2EAzDo -Parameters @{ L = $Lease; S = $State } { param($L, $S) Get-E2EPoolLeaseState $L | Should -Be $S }
    }

    It "is Orphaned when this machine's owner pid has exited" {
        $p = Start-Process pwsh -ArgumentList "-NoProfile", "-Command", "exit 0" -PassThru -NoNewWindow; $p.WaitForExit()
        InModuleScope E2EAzDo -Parameters @{ Dead = $p.Id } {
            param($Dead)
            Get-E2EPoolLeaseState ([pscustomobject]@{ Expires = [datetime]::UtcNow.AddHours(1); Machine = [Environment]::MachineName; Pid = "$Dead" }) | Should -Be "Orphaned"
        }
    }
}

Describe "pool names" {
    It "reads the slot of <Name> as <Slot>" -ForEach @(
        @{ Name = "amte2e-pool-07"; Slot = 7 }, @{ Name = "amte2e-pool-7"; Slot = 0 }, @{ Name = "amte2e-wicore-src"; Slot = 0 }, @{ Name = "migrationTarget1"; Slot = 0 }
    ) { Get-E2EPoolSlot $Name | Should -Be $Slot }

    It "keeps migrationSource1 and migrationTarget1 out of the guarded projects" {
        InModuleScope E2EAzDo {
            Mock Invoke-E2ERest { [pscustomobject]@{ value = @(
                [pscustomobject]@{ name = "migrationSource1" }, [pscustomobject]@{ name = "migrationTarget1" }, [pscustomobject]@{ name = "amte2e-pool-01" }, [pscustomobject]@{ name = "amt3326-src" }
            ) } }
            @(Get-E2EGuardedProjects "nkdagility-adomt-source").name | Should -Be @("amte2e-pool-01", "amt3326-src")
        }
    }
}

Describe "Assert-E2EPoolLeaseHeld" {
    BeforeEach { $env:AMTE2E_POOL_OWNER = "4242:runA" }

    It "says nobody holds it when the lease does not read, without waiting (the store reads its own writes, #3393)" {
        InModuleScope E2EAzDo {
            Mock Start-Sleep {}
            Mock Get-E2EPoolLease { $null }
            { Assert-E2EPoolLeaseHeld "p1" "nkdagility-adomt-target" } | Should -Throw "*held by nobody*"
            Should -Invoke Get-E2EPoolLease -Times 1 -Exactly
            Should -Invoke Start-Sleep -Times 0 -Exactly
        }
    }

    It "does not read again when another run holds it" {
        InModuleScope E2EAzDo {
            Mock Start-Sleep {}
            Mock Get-E2EPoolLease { [pscustomobject]@{ Slot = 3; Token = "other|9|runB" } }
            { Assert-E2EPoolLeaseHeld "p1" "nkdagility-adomt-target" } | Should -Throw "*held by other|9|runB*"
            Should -Invoke Get-E2EPoolLease -Times 1 -Exactly
        }
    }
}

Describe "Request-E2EPoolProject" {
    BeforeEach { $env:AMTE2E_POOL_OWNER = "4242:runA" }

    It "refuses a name outside the guard before any call" {
        InModuleScope E2EAzDo {
            Mock Invoke-E2ERest { throw "no call expected" }
            { Request-E2EPoolProject -Name "migrationTarget1" -Org "nkdagility-adomt-target" } | Should -Throw "*Refusing to touch*"
            Should -Invoke Invoke-E2ERest -Times 0 -Exactly
        }
    }

    It "fails when the pool is exhausted, naming each lease, and creates no project (Q-7)" {
        InModuleScope E2EAzDo {
            $held = [pscustomobject]@{ Token = "other|9|runB"; Expires = [datetime]::UtcNow.AddHours(1) }
            Mock Get-E2EProjectOrNull { $null } -ParameterFilter { $NameOrId -like "amte2e-*" }
            Mock Invoke-E2ERest { throw "no create expected" } -ParameterFilter { $Method -eq "POST" }
            Mock Get-E2EPoolProject { @([pscustomobject]@{ Org = "o"; Id = "p1"; Name = "amte2e-x-tgt"; Slot = 1; Lease = $held; State = "Held" }) }
            { Request-E2EPoolProject -Name "amte2e-new-tgt" -Org "nkdagility-adomt-target" } | Should -Throw "No free pool project in nkdagility-adomt-target. Leases: amte2e-x-tgt (slot amte2e-pool-01) held by other|9|runB*"
            Should -Invoke Invoke-E2ERest -Times 0 -Exactly -ParameterFilter { $Method -eq "POST" }
        }
    }

    It "returns the project this run holds under that label, switched to the process, without taking another (#3366)" {
        InModuleScope E2EAzDo {
            $mine = [pscustomobject]@{ Id = "p3"; Name = "amte2e-pool-03"; Slot = 3; Lease = [pscustomobject]@{ Label = "amte2e-x-tgt"; Run = "runA"; Token = (Get-E2EPoolOwner).Token }; State = "Held" }
            Mock Get-E2EPoolProject { @($mine) } -ParameterFilter { $Owner }
            Mock Get-E2EPoolProject { throw "no pool scan expected" } -ParameterFilter { $All }
            Mock Invoke-E2ERest { [pscustomobject]@{ id = "p3"; name = "amte2e-pool-03" } } -ParameterFilter { $Path -eq "_apis/projects/p3" }
            Mock Switch-E2EPoolProcess {}; Mock Set-E2EPoolLease {}; Mock New-E2EPoolLease { throw "no new claim expected" }
            $p = Request-E2EPoolProject -Name "amte2e-x-tgt" -Process "amte2e-other" -Org "nkdagility-adomt-target"
            $p.name | Should -Be "amte2e-pool-03"; $p.PoolSlot | Should -Be 3
            Should -Invoke Switch-E2EPoolProcess -Times 1 -Exactly -ParameterFilter { $ProjectId -eq "p3" -and $Process -eq "amte2e-other" }
        }
    }

    It "refuses a pool name this run does not hold (#3366)" {
        InModuleScope E2EAzDo {
            Mock Get-E2EPoolProject { @() } -ParameterFilter { $Owner }
            Mock New-E2EPoolLease { throw "no claim expected" }
            { Request-E2EPoolProject -Name "amte2e-pool-03" -Org "nkdagility-adomt-target" } | Should -Throw "Pool project nkdagility-adomt-target/amte2e-pool-03 is not held by this run*"
        }
    }

    It "moves to the next project when another taker wins the claim" {
        InModuleScope E2EAzDo {
            Mock Get-E2EProjectOrNull { $null } -ParameterFilter { $NameOrId -eq "amte2e-x-tgt" }
            Mock Invoke-E2ERest { [pscustomobject]@{ id = "p2"; name = "amte2e-x-tgt" } } -ParameterFilter { $Path -eq "_apis/projects/p2" }
            Mock Get-E2EPoolProject { @(
                [pscustomobject]@{ Id = "p1"; Name = "amte2e-pool-01"; Slot = 1; Lease = $null; State = "Free" }
                [pscustomobject]@{ Id = "p2"; Name = "amte2e-pool-02"; Slot = 2; Lease = $null; State = "Free" }
            ) }
            Mock New-E2EPoolLease { $ProjectId -eq "p2" }
            Mock Clear-E2EPoolProject {}; Mock Switch-E2EPoolProcess {}; Mock Assert-E2EPoolOffProcess {}; Mock Rename-E2EPoolProject {}; Mock Set-E2EPoolLease {}
            (Request-E2EPoolProject -Name "amte2e-x-tgt" -Org "nkdagility-adomt-target").PoolSlot | Should -Be 2
            Should -Invoke Clear-E2EPoolProject -Times 1 -Exactly -ParameterFilter { $ProjectId -eq "p2" }
        }
    }

    It "frees a failed slot's lease and tries the next slot" {
        InModuleScope E2EAzDo {
            Mock Get-E2EProjectOrNull { $null } -ParameterFilter { $NameOrId -eq "amte2e-x-tgt" }
            Mock Get-E2EPoolProject { @([pscustomobject]@{ Id = "p1"; Name = "amte2e-pool-01"; Slot = 1; Lease = $null; State = "Free" }, [pscustomobject]@{ Id = "p2"; Name = "amte2e-pool-02"; Slot = 2; Lease = $null; State = "Free" }) }
            Mock New-E2EPoolLease { $true }
            Mock Clear-E2EPoolProject { throw "VS403000 no permission to destroy" } -ParameterFilter { $ProjectId -eq "p1" }
            Mock Clear-E2EPoolProject {}
            Mock Switch-E2EPoolProcess {}; Mock Assert-E2EPoolOffProcess {}
            Mock Rename-E2EPoolProject {}
            Mock Set-E2EPoolLease {}
            Mock Invoke-E2ERest { [pscustomobject]@{ id = "p2"; name = "amte2e-x-tgt" } } -ParameterFilter { $Path -eq "_apis/projects/p2" }
            Mock Invoke-E2ERest { [pscustomobject]@{ id = "p1"; name = "amte2e-pool-01" } } -ParameterFilter { $Path -eq "_apis/projects/p1" }
            Mock Remove-E2EPoolLease {}
            (Request-E2EPoolProject -Name "amte2e-x-tgt" -Org "nkdagility-adomt-target").PoolSlot | Should -Be 2
            Should -Invoke Remove-E2EPoolLease -Times 1 -Exactly
        }
    }

    It "a take never renames: it returns the pool name and records the label in the lease (#3366)" {
        InModuleScope E2EAzDo {
            Mock Get-E2EPoolProject { @() } -ParameterFilter { $Owner }
            Mock Get-E2EPoolProject { @([pscustomobject]@{ Id = "p1"; Name = "amte2e-pool-01"; Slot = 1; Lease = $null; State = "Free" }) } -ParameterFilter { $All }
            Mock New-E2EPoolLease { $true }; Mock Clear-E2EPoolProject {}; Mock Switch-E2EPoolProcess {}; Mock Assert-E2EPoolOffProcess {}; Mock Set-E2EPoolLease {}
            Mock Rename-E2EPoolProject { throw "no rename expected" }
            Mock Invoke-E2ERest { [pscustomobject]@{ id = "p1"; name = "amte2e-pool-01" } } -ParameterFilter { $Path -eq "_apis/projects/p1" }
            (Request-E2EPoolProject -Name "amte2e-x-tgt" -Org "nkdagility-adomt-target").name | Should -Be "amte2e-pool-01"
            Should -Invoke New-E2EPoolLease -Times 1 -Exactly -ParameterFilter { $ProjectId -eq "p1" -and $Label -eq "amte2e-x-tgt" }
            Should -Invoke Rename-E2EPoolProject -Times 0 -Exactly
        }
    }

    It "takes the free slot changed longest ago, so a slot renamed recently by another run is taken last (#3366)" {
        InModuleScope E2EAzDo {
            Mock Get-E2EPoolProject { @() } -ParameterFilter { $Owner }
            Mock Get-E2EPoolProject { @(
                [pscustomobject]@{ Id = "p32"; Name = "amte2e-pool-32"; Slot = 32; Lease = $null; State = "Free"; LastUpdate = "2026-12-01T17:55:00Z" }
                [pscustomobject]@{ Id = "p25"; Name = "amte2e-pool-25"; Slot = 25; Lease = $null; State = "Free"; LastUpdate = "2026-11-28T19:37:10Z" }
            ) } -ParameterFilter { $All }
            Mock New-E2EPoolLease { $true }; Mock Clear-E2EPoolProject {}; Mock Switch-E2EPoolProcess {}; Mock Assert-E2EPoolOffProcess {}; Mock Set-E2EPoolLease {}
            Mock Invoke-E2ERest { [pscustomobject]@{ id = "p25"; name = "amte2e-pool-25" } } -ParameterFilter { $Path -eq "_apis/projects/p25" }
            (Request-E2EPoolProject -Name "amte2e-x-tgt" -Org "nkdagility-adomt-target").name | Should -Be "amte2e-pool-25"
            Should -Invoke New-E2EPoolLease -Times 0 -Exactly -ParameterFilter { $ProjectId -eq "p32" }
        }
    }

    It "a failed slot's lease is freed without a rename, and the failure names it (#3366)" {
        InModuleScope E2EAzDo {
            Mock Get-E2EPoolProject { @() } -ParameterFilter { $Owner }
            Mock Get-E2EPoolProject { @([pscustomobject]@{ Id = "p1"; Name = "amte2e-pool-01"; Slot = 1; Lease = $null; State = "Free" }) } -ParameterFilter { $All }
            Mock New-E2EPoolLease { $true }; Mock Clear-E2EPoolProject {}; Mock Switch-E2EPoolProcess {}; Mock Assert-E2EPoolOffProcess {}
            Mock Set-E2EPoolLease { throw "renew failed" }
            Mock Rename-E2EPoolProject { throw "no rename expected" }
            Mock Remove-E2EPoolLease {}
            { Request-E2EPoolProject -Name "amte2e-x-tgt" -Org "nkdagility-adomt-target" } | Should -Throw "*amte2e-pool-01: renew failed (lease freed)*"
            Should -Invoke Remove-E2EPoolLease -Times 1 -Exactly
            Should -Invoke Rename-E2EPoolProject -Times 0 -Exactly
        }
    }

    It "keeps the lease when it cannot be freed, so the slot expires and is found again (#3366)" {
        InModuleScope E2EAzDo {
            Mock Get-E2EPoolProject { @() } -ParameterFilter { $Owner }
            Mock Get-E2EPoolProject { @([pscustomobject]@{ Id = "p1"; Name = "amte2e-pool-01"; Slot = 1; Lease = $null; State = "Free" }) } -ParameterFilter { $All }
            Mock New-E2EPoolLease { $true }; Mock Clear-E2EPoolProject {}; Mock Switch-E2EPoolProcess {}
            Mock Set-E2EPoolLease { throw "renew failed" }
            Mock Remove-E2EPoolLease { throw "delete refused" }
            { Request-E2EPoolProject -Name "amte2e-x-tgt" -Org "nkdagility-adomt-target" } | Should -Throw "*lease kept until it expires: delete refused*"
        }
    }

    It "does not take an old-style renamed project with a stale lease: clean-up renames it back first (#3366)" {
        InModuleScope E2EAzDo {
            $stale = [pscustomobject]@{ Token = "m|1|old"; Expires = [datetime]::UtcNow.AddHours(-1) }
            Mock Get-E2EPoolProject { @() } -ParameterFilter { $Owner }
            Mock Get-E2EPoolProject { @([pscustomobject]@{ Id = "p9"; Name = "amte2e-3258-old-src"; Slot = 9; Lease = $stale; State = "Expired" }) } -ParameterFilter { $All }
            Mock Remove-E2EPoolStaleLease { throw "no takeover expected" }
            { Request-E2EPoolProject -Name "amte2e-x-tgt" -Org "nkdagility-adomt-target" } | Should -Throw "No free pool project in nkdagility-adomt-target.*"
        }
    }

    It "does not renew a lease with less than the margin left" {
        InModuleScope E2EAzDo {
            Mock Get-E2EPoolLease { [pscustomobject]@{ Slot = 3; Token = (Get-E2EPoolOwner).Token; Expires = [datetime]::UtcNow.AddMinutes(5); Team = [pscustomobject]@{ id = "t1" } } }
            Mock Invoke-E2ERest { throw "no patch expected" }
            { Set-E2EPoolLease "p1" "nkdagility-adomt-target" -Renew } | Should -Throw "*less than 15 minutes*"
        }
    }

    It "never renews an expired lease" {
        InModuleScope E2EAzDo {
            Mock Get-E2EPoolLease { [pscustomobject]@{ Slot = 3; Token = (Get-E2EPoolOwner).Token; Expires = [datetime]::UtcNow.AddMinutes(-1); Team = [pscustomobject]@{ id = "t1" } } }
            Mock Invoke-E2ERest { throw "no patch expected" }
            { Set-E2EPoolLease "p1" "nkdagility-adomt-target" -Renew } | Should -Throw "*not renewed*"
        }
    }

    It "reads a bad lease value as unreadable instead of failing" {
        InModuleScope E2EAzDo { ConvertFrom-E2EPoolLease "slot=01;expires=invalid" | Should -BeNullOrEmpty; ConvertFrom-E2EPoolLease "slot=x;expires=2026-01-01T00:00:00Z" | Should -BeNullOrEmpty }
    }
}

# The pool logic against an in-memory store with the same compare-and-swap rules as the Git ref store (#3393):
# create only if absent, replace and delete only if the record is still the one that was read.
Describe "lease store (#3393)" {
    BeforeEach {
        $env:AMTE2E_POOL_OWNER = "4242:runA"
        InModuleScope E2EAzDo {
            $script:store = @{}; $script:version = 0
            Mock Get-E2EPoolLeaseRecords { foreach ($k in @($script:store.Keys)) { [pscustomobject]@{ Slot = $k; ObjectId = $script:store[$k].Id; Text = $script:store[$k].Text } } }
            Mock New-E2EPoolLeaseRecord { if ($script:store.ContainsKey($Slot)) { return $false }; $script:store[$Slot] = @{ Id = "c$(++$script:version)"; Text = $Text }; $true }
            Mock Set-E2EPoolLeaseRecord { if (-not $script:store.ContainsKey($Slot) -or $script:store[$Slot].Id -ne $ObjectId) { return $false }; $script:store[$Slot] = @{ Id = "c$(++$script:version)"; Text = $Text }; $true }
            Mock Remove-E2EPoolLeaseRecord { if (-not $script:store.ContainsKey($Slot) -or $script:store[$Slot].Id -ne $ObjectId) { return $false }; $script:store.Remove($Slot); $true }
            Mock Invoke-E2ERest { throw "no Azure DevOps call expected: $Method $Path" }
        }
    }

    It "a take, a renewal and a give-back change only the store, never a team" {
        InModuleScope E2EAzDo {
            New-E2EPoolLease "p3" 3 "nkdagility-adomt-target" | Should -BeTrue
            (Get-E2EPoolLease "p3" "nkdagility-adomt-target").Project | Should -Be "p3"
            Set-E2EPoolLease "p3" "nkdagility-adomt-target" -Renew
            Remove-E2EPoolLease "p3" "nkdagility-adomt-target"
            $script:store.Count | Should -Be 0
            Should -Invoke Invoke-E2ERest -Times 0 -Exactly
        }
    }

    It "two takers racing for one slot: exactly one wins" {
        InModuleScope E2EAzDo {
            $a = New-E2EPoolLease "p3" 3 "nkdagility-adomt-target"
            $env:AMTE2E_POOL_OWNER = "4343:runB"
            $b = New-E2EPoolLease "p3" 3 "nkdagility-adomt-target"
            @($a, $b) | Should -Be @($true, $false)
            (Get-E2EPoolLease "p3" "nkdagility-adomt-target").Run | Should -Be "runA"
        }
    }

    It "a renewal that loses to a takeover stops and reports the lease lost" {
        InModuleScope E2EAzDo {
            New-E2EPoolLease "p3" 3 "nkdagility-adomt-target" | Should -BeTrue
            # Between the renewal's read and its write, another run replaces the record.
            Mock Set-E2EPoolLeaseRecord { $false }
            { Set-E2EPoolLease "p3" "nkdagility-adomt-target" -Renew } | Should -Throw "*did not hold*"
        }
    }

    It "takes over an <Case> lease, and only if it is unchanged since it was read" -ForEach @(
        @{ Case = "expired"; Owner = "4343:runB"; Expires = -1 }
        @{ Case = "orphaned"; Owner = "DEAD:runC"; Expires = 1 }
    ) {
        $dead = Start-Process pwsh -ArgumentList "-NoProfile", "-Command", "exit 0" -PassThru -NoNewWindow; $dead.WaitForExit()
        InModuleScope E2EAzDo -Parameters @{ Owner = $Owner.Replace("DEAD", "$($dead.Id)"); Hours = $Expires } {
            param($Owner, $Hours)
            $env:AMTE2E_POOL_OWNER = $Owner
            $machine = if ($Owner -like "4343:*") { "elsewhere" } else { [Environment]::MachineName }
            $text = (ConvertTo-E2EPoolLease -Slot 3 -Claimed ([datetime]::UtcNow) -Expires ([datetime]::UtcNow.AddHours($Hours)) -Project "p3").Replace("machine=$([Environment]::MachineName)", "machine=$machine")
            New-E2EPoolLeaseRecord -Org "o" -Slot 3 -Text $text | Out-Null
            $env:AMTE2E_POOL_OWNER = "4242:runA"
            $stale = Get-E2EPoolLease "p3" "o"
            # Someone renewed it in between: the takeover must not delete the newer record.
            $script:store[3] = @{ Id = "renewed"; Text = $script:store[3].Text }
            Remove-E2EPoolStaleLease "p3" $stale "o" | Should -BeFalse
            # Unchanged since it was read: it is taken over.
            $stale = Get-E2EPoolLease "p3" "o"
            Remove-E2EPoolStaleLease "p3" $stale "o" | Should -BeTrue
            New-E2EPoolLease "p3" 3 "o" | Should -BeTrue
        }
    }

    It "the reserved lease project is never listed as a pool project" {
        InModuleScope E2EAzDo {
            Mock Get-E2EGuardedProjects { @([pscustomobject]@{ id = "r"; name = "amte2e-pool-01" }, [pscustomobject]@{ id = "p2"; name = "amte2e-pool-02" }) }
            @(Get-E2EPoolProject -Org "o").Name | Should -Be @("amte2e-pool-02")
            @(Get-E2EPoolProject -Org "o" -All).Name | Should -Be @("amte2e-pool-02")
        }
    }
}

Describe "Reset-E2EPoolProject" {
    BeforeEach { $env:AMTE2E_POOL_OWNER = "4242:runA" }

    It "refuses a project that is not a leased pool project, and never deletes it" {
        InModuleScope E2EAzDo {
            Mock Invoke-E2ERest { [pscustomobject]@{ id = "p1"; name = "amte2e-old-tgt" } } -ParameterFilter { -not $Method -or $Method -eq "GET" }
            Mock Invoke-E2ERest { throw "no change expected" } -ParameterFilter { $Method -and $Method -ne "GET" }
            Mock Get-E2EPoolLease { $null }
            { Reset-E2EPoolProject -Name "amte2e-old-tgt" -Org "nkdagility-adomt-target" } | Should -Throw "*not a leased pool project*"
        }
    }

    It "refuses a project held by another run unless forced" {
        InModuleScope E2EAzDo {
            Mock Invoke-E2ERest { [pscustomobject]@{ id = "p1"; name = "amte2e-x-tgt" } } -ParameterFilter { -not $Method -or $Method -eq "GET" }
            Mock Get-E2EPoolLease { [pscustomobject]@{ Slot = 4; Token = "other|9|runB" } }
            { Reset-E2EPoolProject -Name "amte2e-x-tgt" -Org "nkdagility-adomt-target" } | Should -Throw "*held by other|9|runB*"
        }
    }

    It "clears, switches back to amte2e-agile, renames to its slot and deletes the lease last" {
        InModuleScope E2EAzDo {
            $script:order = [System.Collections.Generic.List[string]]::new()
            Mock Invoke-E2ERest { [pscustomobject]@{ id = "p1"; name = "amte2e-x-tgt" } } -ParameterFilter { -not $Method -or $Method -eq "GET" }
            Mock Get-E2EPoolLease { [pscustomobject]@{ Slot = 4; Token = (Get-E2EPoolOwner).Token } }
            Mock Clear-E2EPoolProject { $script:order.Add("clear") }
            Mock Switch-E2EPoolProcess { $script:order.Add("switch $Process") }; Mock Assert-E2EPoolOffProcess { $script:order.Add("off $Process") }
            Mock Rename-E2EPoolProject { $script:order.Add("rename $Name") }
            Mock Remove-E2EPoolLease { $script:order.Add("lease") }
            Reset-E2EPoolProject -Name "amte2e-x-tgt" -Org "nkdagility-adomt-target" | Should -Be "amte2e-pool-04"
            $script:order | Should -Be @("clear", "switch amte2e-agile", "off amte2e-agile", "rename amte2e-pool-04", "lease")
        }
    }

    It "keeps the lease when clearing fails, so a half-cleared project is never offered" {
        InModuleScope E2EAzDo {
            Mock Invoke-E2ERest { [pscustomobject]@{ id = "p1"; name = "amte2e-x-tgt" } } -ParameterFilter { -not $Method -or $Method -eq "GET" }
            Mock Get-E2EPoolLease { [pscustomobject]@{ Slot = 4; Token = (Get-E2EPoolOwner).Token } }
            Mock Clear-E2EPoolProject { throw "boom" }
            Mock Remove-E2EPoolLease {}
            { Reset-E2EPoolProject -Name "amte2e-x-tgt" -Org "nkdagility-adomt-target" } | Should -Throw "boom"
            Should -Invoke Remove-E2EPoolLease -Times 0 -Exactly
        }
    }
}

Describe "clearing work items" {
    It "deletes a <Type> through <Route>" -ForEach @(
        @{ Type = "Test Case"; Route = "the test case API"; Expect = "pid/_apis/test/testcases/5" }
        @{ Type = "Task"; Route = "the work item API with destroy"; Expect = "_apis/wit/workitems/5?destroy=true" }
    ) {
        InModuleScope E2EAzDo -Parameters @{ T = $Type; E = $Expect } {
            param($T, $E)
            Mock Invoke-E2ERest {}
            Mock Set-E2EPoolLeftover { throw "not a leftover" }
            Remove-E2EPoolWorkItem "pid" "proj" ([pscustomobject]@{ id = 5; fields = @{ "System.WorkItemType" = $T } }) "o"
            Should -Invoke Invoke-E2ERest -Times 1 -Exactly -ParameterFilter { $Path -eq $E -and $Method -eq "DELETE" }
        }
    }

    It "keeps a <Type> as a leftover, since no API can delete it" -ForEach @(@{ Type = "Shared Steps" }, @{ Type = "Shared Parameter" }) {
        InModuleScope E2EAzDo -Parameters @{ T = $Type } {
            param($T)
            Mock Invoke-E2ERest { throw "no delete expected" }
            Mock Set-E2EPoolLeftover {}
            Remove-E2EPoolWorkItem "pid" "proj" ([pscustomobject]@{ id = 5; fields = @{ "System.WorkItemType" = $T } }) "o"
            Should -Invoke Set-E2EPoolLeftover -Times 1 -Exactly -ParameterFilter { $Id -eq 5 -and $ProjectName -eq "proj" }
        }
    }

    It "names the project's one repo after the project, since the project is never renamed (#3366)" {
        InModuleScope E2EAzDo {
            Mock Assert-E2EPoolLeaseHeld {}
            Mock Get-E2EProjectWorkItemIds { @() }
            Mock Get-E2EChildNodes { @{ Root = @{ id = 1 }; Children = @() } }
            Mock Get-E2EDashboards { @() }
            Mock Get-E2EQueryItems { @() }
            Mock Test-E2EPoolClear { @() }
            Mock Get-E2EList { if ($Path -eq "pid/_apis/git/repositories") { @([pscustomobject]@{ id = "r1"; name = "amte2e-pool-new-abc123" }) } else { @() } }
            Mock Invoke-E2ERest { if ($Path -eq "_apis/projects/pid") { [pscustomobject]@{ id = "pid"; name = "amte2e-pool-07"; defaultTeam = @{ id = "t" } } } }
            Clear-E2EPoolProject "pid" "o"
            Should -Invoke Invoke-E2ERest -Times 1 -Exactly -ParameterFilter { $Path -eq "pid/_apis/git/repositories/r1" -and $Method -eq "PATCH" -and $Body.name -eq "amte2e-pool-07" }
        }
    }

    It "leaves leftovers out of queries" {
        Get-E2EPoolLeftoverFilter | Should -Be "NOT ([System.Title] = 'amte2e-pool leftover' AND [System.WorkItemType] IN ('Shared Steps','Shared Parameter'))"
    }
}

Describe "disposable projects (linkscope gone, wicore-fresh target)" {
    # The flag is cleared for each case and put back after, so a shell that ran a live proof gives the same result.
    BeforeEach { $script:savedFlag = $env:AMTE2E_FRESH_PROJECTS; $env:AMTE2E_FRESH_PROJECTS = $null }
    AfterEach { $env:AMTE2E_FRESH_PROJECTS = $script:savedFlag }

    It "refuses an existing target-org fresh project, which is not brand-new" {
        $env:AMTE2E_FRESH_PROJECTS = "1"
        InModuleScope E2EAzDo {
            Mock Invoke-E2ERest { [pscustomobject]@{ id = "p1"; name = "amte2e-x-fresh" } }
            { New-E2EDisposableProject -Name "amte2e-x-fresh" -Org "nkdagility-adomt-target" } | Should -Throw "*already exists*"
            Should -Invoke Invoke-E2ERest -Times 0 -Exactly -ParameterFilter { $Method -eq "POST" }
        }
    }

    It "fails a removal whose lookup fails for a reason other than not found" {
        InModuleScope E2EAzDo {
            Mock Invoke-E2ERest { throw "503 Service Unavailable" }
            { Remove-E2EDisposableProject -Name "amte2e-x-gone" -Org "nkdagility-adomt-source" } | Should -Throw "*503*"
        }
    }

    # D-1 (a) (#3389): the start-of-proof sweep deletes another run's -fresh project once that run is 36 hours old.
    It "removes a -fresh target project whose run is at least 36 hours old in any time zone (36 + 26 by this clock) without the flag, and still refuses a younger one or a new one" {
        InModuleScope E2EAzDo {
            $flag = $env:AMTE2E_FRESH_PROJECTS; $env:AMTE2E_FRESH_PROJECTS = $null
            try {
                $old = "amte2e-3389-p$((Get-Date).AddHours(-70).ToString('MMddHHmm'))abc-wicore-fresh-tgt-fresh"
                $young = "amte2e-3389-p$((Get-Date).AddHours(-50).ToString('MMddHHmm'))abc-wicore-fresh-tgt-fresh"
                Mock Get-E2EProjectOrNull { [pscustomobject]@{ id = "f1"; name = $script:OldName } }
                Mock Invoke-E2ERest {} -ParameterFilter { $Method -eq "DELETE" }
                $script:OldName = $old
                Remove-E2EDisposableProject -Name $old -Org "nkdagility-adomt-target" -Id "f1" | Should -BeTrue
                Should -Invoke Invoke-E2ERest -Times 1 -Exactly -ParameterFilter { $Method -eq "DELETE" -and $Path -eq "_apis/projects/f1" }
                { Remove-E2EDisposableProject -Name $young -Org "nkdagility-adomt-target" -Id "f2" } | Should -Throw "*set AMTE2E_FRESH_PROJECTS=1*"
                { New-E2EDisposableProject -Name $old -Org "nkdagility-adomt-target" } | Should -Throw "*set AMTE2E_FRESH_PROJECTS=1*"
            }
            finally { $env:AMTE2E_FRESH_PROJECTS = $flag }
        }
    }

    It "refuses <Case>" -ForEach @(
        @{ Case = "a gone project in the target org"; Name = "amte2e-x-gone"; Org = "nkdagility-adomt-target"; Msg = "*only names matching '-fresh$'*" }
        @{ Case = "a fresh project in the source org"; Name = "amte2e-x-fresh"; Org = "nkdagility-adomt-source"; Msg = "*only names matching '-gone$'*" }
        @{ Case = "a name that is not a gone project"; Name = "amte2e-x-src"; Org = "nkdagility-adomt-source"; Msg = "*only names matching*" }
        @{ Case = "another org"; Name = "amte2e-x-fresh"; Org = "nkdagility-preview"; Msg = "*only the test orgs*" }
        @{ Case = "a fresh target project without the flag"; Name = "amte2e-x-fresh"; Org = "nkdagility-adomt-target"; Msg = "*set AMTE2E_FRESH_PROJECTS=1*" }
        @{ Case = "a name outside the guard"; Name = "migration-gone"; Org = "nkdagility-adomt-source"; Msg = "*Refusing to touch*" }
    ) {
        InModuleScope E2EAzDo -Parameters @{ N = $Name; O = $Org; M = $Msg } {
            param($N, $O, $M)
            Mock Invoke-E2ERest { throw "no call expected" }
            { New-E2EDisposableProject -Name $N -Org $O } | Should -Throw $M
            { Remove-E2EDisposableProject -Name $N -Org $O } | Should -Throw $M
            Should -Invoke Invoke-E2ERest -Times 0 -Exactly
        }
    }
}

Describe "replies that are not JSON (#3351)" {
    BeforeEach { $env:AMTE2E_POOL_OWNER = "4242:runA" }
    BeforeAll {
        $script:Html = "<!DOCTYPE html><html><body>Azure DevOps is busy</body></html>"
        $script:Org = "nkdagility-adomt-source"
    }

    It "HTML then JSON: reads again after a wait and returns the JSON" {
        InModuleScope E2EAzDo -Parameters @{ Html = $Html; Org = $Org } {
            param($Html, $Org)
            $script:Headers = @{ Authorization = "x" }; $script:n = 0
            Mock Start-Sleep {}
            Mock Invoke-RestMethod { $script:n++; if ($script:n -lt 3) { $Html } else { [pscustomobject]@{ value = @(@{ name = "t" }) } } }
            (Invoke-E2ERest "_apis/projects/p1/teams" -Org $Org).value[0].name | Should -Be "t"
            Should -Invoke Invoke-RestMethod -Times 3 -Exactly
            Should -Invoke Start-Sleep -Times 1 -Exactly -ParameterFilter { $Seconds -eq 15 }
            Should -Invoke Start-Sleep -Times 1 -Exactly -ParameterFilter { $Seconds -eq 30 }
        }
    }

    It "JSON that comes back as text is returned as it is, not retried" {
        InModuleScope E2EAzDo -Parameters @{ Org = $Org } {
            param($Org)
            $script:Headers = @{ Authorization = "x" }
            Mock Start-Sleep {}
            Mock Invoke-RestMethod { '{"value":[{"name":"a","Name":"b"}]}' }
            Invoke-E2ERest "p1/_apis/wit/workitemtypes" -Org $Org | Should -BeOfType [string]
            Should -Invoke Invoke-RestMethod -Times 1 -Exactly
            Should -Invoke Start-Sleep -Times 0 -Exactly
        }
    }

    It "permanent HTML: one clear line naming the call and the organisation, after 6 tries" {
        InModuleScope E2EAzDo -Parameters @{ Html = $Html; Org = $Org } {
            param($Html, $Org)
            $script:Headers = @{ Authorization = "x" }
            Mock Start-Sleep {}
            Mock Invoke-RestMethod { $Html }
            $e = { Invoke-E2ERest "_apis/projects/p1/teams" -Org $Org } | Should -Throw -PassThru
            $e.Exception | Should -BeOfType [E2EUnavailableException]
            $e.Exception.Message | Should -Be "GET _apis/projects/p1/teams in $Org returned HTML instead of JSON after 6 tries; Azure DevOps is unavailable. Every lease is kept."
            Should -Invoke Invoke-RestMethod -Times 6 -Exactly
        }
    }

    It "a write answered with HTML is not sent again" {
        InModuleScope E2EAzDo -Parameters @{ Html = $Html; Org = $Org } {
            param($Html, $Org)
            $script:Headers = @{ Authorization = "x" }
            Mock Start-Sleep {}
            Mock Invoke-RestMethod { $Html }
            { Invoke-E2ERest "_apis/projects/p1/teams" -Org $Org -Method POST -Body @{ name = "x" } } | Should -Throw "POST _apis/projects/p1/teams in $Org returned HTML instead of JSON; it is not sent again*"
            Should -Invoke Invoke-RestMethod -Times 1 -Exactly
        }
    }

    It "HTTP <Status> on a read is waited out like an HTML page" -ForEach @(@{ Status = 429 }, @{ Status = 503 }) {
        InModuleScope E2EAzDo -Parameters @{ Org = $Org; Status = $Status } {
            param($Org, $Status)
            $script:Headers = @{ Authorization = "x" }; $script:n = 0; $script:s = $Status
            Mock Start-Sleep {}
            Mock Invoke-RestMethod { $script:n++; if ($script:n -eq 1) { throw [Microsoft.PowerShell.Commands.HttpResponseException]::new("busy", [System.Net.Http.HttpResponseMessage]::new($script:s)) }; [pscustomobject]@{ value = @() } }
            Invoke-E2ERest "_apis/projects" -Org $Org | Out-Null
            Should -Invoke Invoke-RestMethod -Times 2 -Exactly
        }
    }

    It "any other HTTP error is not retried" {
        InModuleScope E2EAzDo -Parameters @{ Org = $Org } {
            param($Org)
            $script:Headers = @{ Authorization = "x" }
            Mock Start-Sleep {}
            Mock Invoke-RestMethod { throw [Microsoft.PowerShell.Commands.HttpResponseException]::new("gone", [System.Net.Http.HttpResponseMessage]::new(404)) }
            { Invoke-E2ERest "_apis/projects/x" -Org $Org } | Should -Throw "gone"
            Should -Invoke Invoke-RestMethod -Times 1 -Exactly
        }
    }

    It "an unreadable teams reply never reads as no lease" {
        InModuleScope E2EAzDo -Parameters @{ Html = $Html; Org = $Org } {
            param($Html, $Org)
            $script:Headers = @{ Authorization = "x" }
            Mock Start-Sleep {}
            Mock Invoke-RestMethod { $Html }
            { Get-E2EPoolLease "p1" $Org } | Should -Throw "*returned HTML instead of JSON*"
            { Assert-E2EPoolLeaseHeld "p1" $Org } | Should -Throw "*returned HTML instead of JSON*"
            { Get-E2EList "_apis/projects/p1/teams" $Org } | Should -Throw "*returned HTML instead of JSON*"
        }
    }

    It "giving a project back while Azure DevOps stays unavailable deletes nothing" {
        InModuleScope E2EAzDo -Parameters @{ Html = $Html; Org = $Org } {
            param($Html, $Org)
            $script:Headers = @{ Authorization = "x" }
            Mock Start-Sleep {}
            Mock Get-E2EProjectOrNull { [pscustomobject]@{ id = "p1"; name = "amte2e-x-src" } }
            Mock Invoke-RestMethod { $Html }
            { Reset-E2EPoolProject -Name "amte2e-x-src" -Org $Org } | Should -Throw "*returned HTML instead of JSON*"
            Should -Invoke Invoke-RestMethod -Times 0 -Exactly -ParameterFilter { $Method -ne "GET" -and $Method }
        }
    }

    It "a take that meets an unavailable Azure DevOps stops at once and keeps the lease" {
        InModuleScope E2EAzDo -Parameters @{ Org = $Org } {
            param($Org)
            Mock Get-E2EProjectOrNull { $null }
            Mock Get-E2EPoolProject { @([pscustomobject]@{ Org = $Org; Id = "p1"; Name = "amte2e-pool-01"; Slot = 1; Lease = $null; State = "Free" }, [pscustomobject]@{ Org = $Org; Id = "p2"; Name = "amte2e-pool-02"; Slot = 2; Lease = $null; State = "Free" }) }
            Mock New-E2EPoolLease { $true }
            Mock Clear-E2EPoolProject { throw [E2EUnavailableException]::new("GET x in $Org returned HTML instead of JSON after 6 tries; Azure DevOps is unavailable. Every lease is kept.") }
            Mock Remove-E2EPoolLease {}
            { Request-E2EPoolProject -Name "amte2e-new-src" -Org $Org } | Should -Throw "GET x in $Org returned HTML*"
            Should -Invoke Remove-E2EPoolLease -Times 0 -Exactly
            Should -Invoke New-E2EPoolLease -Times 1 -Exactly
        }
    }

    It "Wait-E2EOperation reads past an HTML page" {
        InModuleScope E2EAzDo -Parameters @{ Html = $Html } {
            param($Html)
            $script:Headers = @{ Authorization = "x" }; $script:n = 0
            Mock Start-Sleep {}
            Mock Invoke-RestMethod { $script:n++; if ($script:n -eq 1) { $Html } else { [pscustomobject]@{ status = "succeeded" } } }
            (Wait-E2EOperation ([pscustomobject]@{ id = 1; url = "https://dev.azure.com/nkdagility-adomt-source/_apis/operations/1" })).status | Should -Be "succeeded"
        }
    }
}

Describe "replies that are not JSON: limits and lease safety (#3351 review)" {
    BeforeEach { $env:AMTE2E_POOL_OWNER = "4242:runA" }

    It "a persistent HTTP <Status> on a read stops after 6 tries, waiting 5, 15 and 30 seconds" -ForEach @(@{ Status = 429 }, @{ Status = 503 }) {
        InModuleScope E2EAzDo -Parameters @{ Status = $Status } {
            param($Status)
            $script:Headers = @{ Authorization = "x" }; $script:s = $Status
            Mock Start-Sleep {}
            Mock Invoke-RestMethod { throw [Microsoft.PowerShell.Commands.HttpResponseException]::new("busy", [System.Net.Http.HttpResponseMessage]::new($script:s)) }
            $e = { Invoke-E2ERest "_apis/projects" -Org "nkdagility-adomt-source" } | Should -Throw -PassThru
            $e.Exception | Should -BeOfType [E2EUnavailableException]
            $e.Exception.Message | Should -Be "GET _apis/projects in nkdagility-adomt-source returned HTTP $Status after 6 tries; Azure DevOps is unavailable. Every lease is kept."
            Should -Invoke Invoke-RestMethod -Times 6 -Exactly
            foreach ($w in 15, 30) { Should -Invoke Start-Sleep -Times 1 -Exactly -ParameterFilter { $Seconds -eq $w } }; Should -Invoke Start-Sleep -Times 3 -Exactly -ParameterFilter { $Seconds -eq 60 }
        }
    }

    It "a dropped connection does not use up the busy tries" {
        InModuleScope E2EAzDo {
            $script:Headers = @{ Authorization = "x" }; $script:n = 0
            Mock Start-Sleep {}
            Mock Invoke-RestMethod { $script:n++; if ($script:n -le 2) { throw [System.Net.Http.HttpRequestException]::new("dropped") }; "<html>busy</html>" }
            { Invoke-E2ERest "_apis/projects" -Org "nkdagility-adomt-source" } | Should -Throw "*HTML instead of JSON after 6 tries*"
            Should -Invoke Invoke-RestMethod -Times 8 -Exactly
        }
    }

    It "a dropped connection is an outage: a write is not sent again, a read stops after 3 tries" {
        InModuleScope E2EAzDo {
            $script:Headers = @{ Authorization = "x" }
            Mock Start-Sleep {}
            Mock Invoke-RestMethod { throw [System.Net.Http.HttpRequestException]::new("forcibly closed") }
            $e = $null; try { Invoke-E2ERest "_apis/wit/workitems/`$Bug" -Org "nkdagility-adomt-source" -Method POST -Body @() } catch { $e = $_.Exception }
            $e.GetType().Name | Should -Be "E2EUnavailableException"
            $e.Message | Should -BeLike "*connection was dropped*not sent again*"
            Should -Invoke Invoke-RestMethod -Times 1 -Exactly
            $e = $null; try { Invoke-E2ERest "_apis/projects" -Org "nkdagility-adomt-source" } catch { $e = $_.Exception }
            $e.GetType().Name | Should -Be "E2EUnavailableException"
            $e.Message | Should -BeLike "*connection was dropped*after 3 tries*"
        }
    }

    It "an empty body on a read is not an empty answer; on a write it is fine" {
        InModuleScope E2EAzDo {
            $script:Headers = @{ Authorization = "x" }
            Mock Start-Sleep {}
            Mock Invoke-RestMethod { "" }
            { Get-E2EPoolLease "p1" "nkdagility-adomt-source" } | Should -Throw "*returned an empty reply after 6 tries*"
            { Invoke-E2ERest "_apis/projects/p1/teams/t1" -Org "nkdagility-adomt-source" -Method DELETE } | Should -Not -Throw
        }
    }

    It "listing the pool while Azure DevOps answers with HTML throws, and never reports a project as Free" {
        InModuleScope E2EAzDo {
            $script:Headers = @{ Authorization = "x" }
            Mock Start-Sleep {}
            Mock Get-E2EGuardedProjects { @([pscustomobject]@{ id = "p1"; name = "amte2e-pool-01" }) }
            Mock Invoke-RestMethod { "<!DOCTYPE html><html></html>" }
            { Get-E2EPoolProject -Org "nkdagility-adomt-source" } | Should -Throw "*returned HTML instead of JSON*"
        }
    }

    It "clearing a project stops at once on an unavailable Azure DevOps, rather than collecting it as one step's failure" {
        InModuleScope E2EAzDo {
            $errors = [System.Collections.Generic.List[string]]::new()
            { Invoke-E2EStep { throw [E2EUnavailableException]::new("GET x in o returned HTML instead of JSON after 6 tries; Azure DevOps is unavailable. Every lease is kept.") } "a step" $errors } | Should -Throw "GET x in o returned HTML*"
            $errors.Count | Should -Be 0
        }
    }

    It "Wait-E2EOperation stops with the clear line when the poll keeps answering with HTML" {
        InModuleScope E2EAzDo {
            $script:Headers = @{ Authorization = "x" }
            Mock Start-Sleep {}
            Mock Invoke-RestMethod { "<html>busy</html>" }
            $e = { Wait-E2EOperation ([pscustomobject]@{ id = 1; url = "https://dev.azure.com/nkdagility-adomt-source/_apis/operations/1" }) } | Should -Throw -PassThru
            $e.Exception | Should -BeOfType [E2EUnavailableException]
            $e.Exception.Message | Should -Be "GET _apis/operations/1 in nkdagility-adomt-source returned HTML instead of JSON after 6 tries; Azure DevOps is unavailable. Every lease is kept."
            # The proof's stop line trims a child's error text down to this message; it must come out clean.
            ("     | " + $e.Exception.Message) -replace '^.*?(\S+ \S+ in \S+ returned)', '$1' | Should -Be $e.Exception.Message
        }
    }

    It "Wait-E2EOperation does not retry any other HTTP error" {
        InModuleScope E2EAzDo {
            $script:Headers = @{ Authorization = "x" }
            Mock Start-Sleep {}
            Mock Invoke-RestMethod { throw [Microsoft.PowerShell.Commands.HttpResponseException]::new("denied", [System.Net.Http.HttpResponseMessage]::new(401)) }
            { Wait-E2EOperation ([pscustomobject]@{ id = 1; url = "https://dev.azure.com/nkdagility-adomt-source/_apis/operations/1" }) } | Should -Throw "denied"
            Should -Invoke Invoke-RestMethod -Times 1 -Exactly
        }
    }
}

Describe "claiming a slot while Azure DevOps is unavailable (#3351, Codex review)" {
    BeforeEach { $env:AMTE2E_POOL_OWNER = "4242:runA" }

    It "a claim answered with HTML stops the take at once, without claiming another slot" {
        InModuleScope E2EAzDo {
            $script:Headers = @{ Authorization = "x" }
            Mock Start-Sleep {}
            Mock Get-E2EProjectOrNull { $null }
            Mock Get-E2EPoolProject { @([pscustomobject]@{ Org = "o"; Id = "p1"; Name = "amte2e-pool-01"; Slot = 1; Lease = $null; State = "Free" }, [pscustomobject]@{ Org = "o"; Id = "p2"; Name = "amte2e-pool-02"; Slot = 2; Lease = $null; State = "Free" }) }
            Mock Get-E2EPoolLeaseRepo { "r" }
            Mock Invoke-RestMethod { "<!DOCTYPE html><html></html>" }
            { Request-E2EPoolProject -Name "amte2e-new-src" -Org "nkdagility-adomt-source" } | Should -Throw "POST _apis/git/repositories/r/pushes in nkdagility-adomt-source returned HTML instead of JSON; it is not sent again*"
            Should -Invoke Invoke-RestMethod -Times 1 -Exactly -ParameterFilter { $Method -eq "POST" }
        }
    }

    It "a claim another run won still reads as lost, and the next slot is tried" {
        InModuleScope E2EAzDo {
            Mock Get-E2EPoolLeaseRepo { "r" }
            Mock Invoke-E2ERest { throw "TF401028: The reference 'refs/heads/lease/01' has already been updated by another client" } -ParameterFilter { $Method -eq "POST" }
            New-E2EPoolLease "p1" 1 "nkdagility-adomt-source" | Should -BeFalse
        }
    }
}

Describe "unavailable Azure DevOps during the clear check (#3351, Codex review)" {
    It "the inventory stops on an unavailable Azure DevOps instead of counting the surface as unreadable" {
        InModuleScope E2EAzDo {
            Mock Invoke-E2ERest { [pscustomobject]@{ id = "p1"; name = "amte2e-x"; defaultTeam = @{ id = "t0" } } } -ParameterFilter { $Path -eq "_apis/projects/p1" }
            Mock Get-E2EList { throw [E2EUnavailableException]::new("GET p1/_apis/git/repositories in o returned HTML instead of JSON after 6 tries; Azure DevOps is unavailable. Every lease is kept.") }
            { Get-E2EPoolInventory "p1" "o" } | Should -Throw "GET p1/_apis/git/repositories in o returned HTML*"
        }
    }

    It "an ordinary failure to read one surface still counts as -1" {
        InModuleScope E2EAzDo {
            Mock Invoke-E2ERest { [pscustomobject]@{ id = "p1"; name = "amte2e-x"; defaultTeam = @{ id = "t0" } } } -ParameterFilter { $Path -eq "_apis/projects/p1" }
            Mock Get-E2EList { throw "403 forbidden" }
            Mock Get-E2EProjectWorkItemIds { throw "403 forbidden" }
            Mock Get-E2EChildNodes { throw "403 forbidden" }
            Mock Get-E2EPoolLeftoverProblems { throw "403 forbidden" }
            Mock Get-E2EQueryItems { throw "403 forbidden" }
            Mock Get-E2EDashboards { throw "403 forbidden" }
            (Get-E2EPoolInventory "p1" "o").workItems | Should -Be -1
        }
    }
}

Describe "busy and empty replies to writes (#3351, CodeRabbit review)" {
    It "HTTP <Status> on a write is not sent again and reads as Azure DevOps unavailable" -ForEach @(@{ Status = 429 }, @{ Status = 503 }) {
        InModuleScope E2EAzDo -Parameters @{ Status = $Status } {
            param($Status)
            $script:Headers = @{ Authorization = "x" }; $script:s = $Status
            Mock Start-Sleep {}
            Mock Invoke-RestMethod { throw [Microsoft.PowerShell.Commands.HttpResponseException]::new("busy", [System.Net.Http.HttpResponseMessage]::new($script:s)) }
            $e = { Invoke-E2ERest "_apis/projects/p1/teams" -Org "nkdagility-adomt-source" -Method POST -Body @{ name = "x" } } | Should -Throw -PassThru
            $e.Exception | Should -BeOfType [E2EUnavailableException]
            $e.Exception.Message | Should -Be "POST _apis/projects/p1/teams in nkdagility-adomt-source returned HTTP $Status; it is not sent again, as it may have been applied. Every lease is kept."
            Should -Invoke Invoke-RestMethod -Times 1 -Exactly
        }
    }

    It "an empty reply to a WIQL query (a POST) is not read as no work items" {
        InModuleScope E2EAzDo {
            $script:Headers = @{ Authorization = "x" }
            Mock Start-Sleep {}
            Mock Invoke-RestMethod { "" }
            { Get-E2EProjectWorkItemIds "p1" "nkdagility-adomt-source" } | Should -Throw "POST p1/_apis/wit/wiql*returned an empty reply after 6 tries; Azure DevOps is unavailable*"
        }
    }

    It "a refused write (not busy) is still rethrown as it was" {
        InModuleScope E2EAzDo {
            $script:Headers = @{ Authorization = "x" }
            Mock Invoke-RestMethod { throw [Microsoft.PowerShell.Commands.HttpResponseException]::new("conflict", [System.Net.Http.HttpResponseMessage]::new(409)) }
            $e = { Invoke-E2ERest "_apis/projects/p1/teams" -Org "nkdagility-adomt-source" -Method POST -Body @{ name = "x" } } | Should -Throw -PassThru
            $e.Exception | Should -Not -BeOfType [E2EUnavailableException]
        }
    }
}

Describe "an outage during a failed slot's recovery (#3351, CodeRabbit review)" {
    It "stops the take, keeping the slot's lease, instead of trying the next slot" {
        InModuleScope E2EAzDo {
            $env:AMTE2E_POOL_OWNER = "4242:runA"
            Mock Get-E2EProjectOrNull { $null }
            Mock Get-E2EPoolProject { @([pscustomobject]@{ Org = "o"; Id = "p1"; Name = "amte2e-pool-01"; Slot = 1; Lease = $null; State = "Free" }, [pscustomobject]@{ Org = "o"; Id = "p2"; Name = "amte2e-pool-02"; Slot = 2; Lease = $null; State = "Free" }) }
            Mock New-E2EPoolLease { $true }
            Mock Clear-E2EPoolProject { throw "Could not clear o/amte2e-pool-01: a step failed" }
            # Freeing the lease reads the teams list; Azure DevOps is unavailable there (#3366: no rename to undo first).
            Mock Remove-E2EPoolLease { throw [E2EUnavailableException]::new("GET _apis/projects/p1/teams in o returned HTML instead of JSON after 4 tries; Azure DevOps is unavailable. Every lease is kept.") }
            { Request-E2EPoolProject -Name "amte2e-new-src" -Org "o" } | Should -Throw "GET _apis/projects/p1/teams in o returned HTML*"
            Should -Invoke New-E2EPoolLease -Times 1 -Exactly
        }
    }
}

Describe "every catch that answers for a failure passes an outage on (#3351, CodeRabbit review)" {
    BeforeAll { $script:Down = "GET x in o returned HTML instead of JSON after 6 tries; Azure DevOps is unavailable. Every lease is kept." }
    BeforeEach { $env:AMTE2E_POOL_OWNER = "4242:runA" }

    It "releasing the pool stops at the first outage and does not go on to release the next project" {
        InModuleScope E2EAzDo -Parameters @{ Down = $Down } {
            param($Down)
            Mock Get-E2EPoolProject { @([pscustomobject]@{ Name = "amte2e-a"; Slot = 1; Lease = [pscustomobject]@{ Token = "t" } }, [pscustomobject]@{ Name = "amte2e-b"; Slot = 2; Lease = [pscustomobject]@{ Token = "t" } }) }
            $script:resets = 0
            Mock Reset-E2EPoolProject { $script:resets++; throw [E2EUnavailableException]::new($Down) }
            { Clear-E2EPool -Org "o" -Owner "runA" } | Should -Throw "GET x in o returned HTML*"
            $script:resets | Should -Be 1
        }
    }

    It "the rename's name-clash lookup stops on an outage instead of reading it as no clash" {
        InModuleScope E2EAzDo -Parameters @{ Down = $Down } {
            param($Down)
            Mock Invoke-E2ERest { [pscustomobject]@{ id = "p1"; name = "amte2e-pool-01" } } -ParameterFilter { $Path -eq "_apis/projects/p1" }
            Mock Invoke-E2ERest { throw [E2EUnavailableException]::new($Down) } -ParameterFilter { $Path -like "_apis/projects/amte2e-new*" }
            Mock Assert-E2EPoolLeaseHeld { throw "no rename expected" }
            { Rename-E2EPoolProject "p1" "amte2e-new-src" "o" } | Should -Throw "GET x in o returned HTML*"
            Should -Invoke Assert-E2EPoolLeaseHeld -Times 0 -Exactly
        }
    }

    It "a takeover's delete of a stale lease stops on an outage instead of reading it as lost" {
        InModuleScope E2EAzDo -Parameters @{ Down = $Down } {
            param($Down)
            $lease = [pscustomobject]@{ Record = [pscustomobject]@{ Slot = 1; ObjectId = "c1"; Text = "d" } }
            Mock Get-E2EPoolLease { $lease }
            Mock Get-E2EPoolLeaseState { "Expired" }
            Mock Get-E2EPoolLeaseRepo { "r" }
            Mock Invoke-E2ERest { throw [E2EUnavailableException]::new($Down) } -ParameterFilter { $Method -eq "POST" }
            { Remove-E2EPoolStaleLease "p1" $lease "o" } | Should -Throw "GET x in o returned HTML*"
        }
    }
}

Describe "a renamed project is ready only when the work item store knows its name (#3351, rename lag)" {
    It "waits while the hierarchy does not know the new name, then returns" {
        InModuleScope E2EAzDo {
            $script:n = 0
            Mock Start-Sleep {}
            Mock Invoke-E2ERest { $script:n++; if ($script:n -lt 3) { throw "The project specified is not found in hierarchy." }; [pscustomobject]@{ workItems = @() } } -ParameterFilter { $Path -like "_apis/wit/wiql*" }
            { Wait-E2EProjectInHierarchy "amte2e-x-tgt" "o" } | Should -Not -Throw
            $script:n | Should -Be 3
        }
    }

    It "a give-back clears and switches back but never renames a pool project (#3366)" {
        InModuleScope E2EAzDo {
            Mock Get-E2EProjectOrNull { [pscustomobject]@{ id = "p4"; name = "amte2e-pool-04" } }
            Mock Get-E2EPoolLease { [pscustomobject]@{ Slot = 4; Token = (Get-E2EPoolOwner).Token; Label = "amte2e-x-src" } }
            Mock Clear-E2EPoolProject {}; Mock Switch-E2EPoolProcess {}; Mock Assert-E2EPoolOffProcess {}; Mock Remove-E2EPoolLease {}
            Mock Rename-E2EPoolProject { throw "no rename expected" }
            Reset-E2EPoolProject -Name "amte2e-pool-04" -Org "o" | Should -Be "amte2e-pool-04"
            Should -Invoke Rename-E2EPoolProject -Times 0 -Exactly
            Should -Invoke Remove-E2EPoolLease -Times 1 -Exactly
        }
    }

    It "a give-back by label finds the project this run holds under it (#3366)" {
        InModuleScope E2EAzDo {
            Mock Get-E2EProjectOrNull { $null }
            Mock Get-E2EPoolHeld { [pscustomobject]@{ Id = "p4"; Name = "amte2e-pool-04"; Slot = 4 } }
            Mock Invoke-E2ERest { [pscustomobject]@{ id = "p4"; name = "amte2e-pool-04" } } -ParameterFilter { $Path -eq "_apis/projects/p4" }
            Mock Get-E2EPoolLease { [pscustomobject]@{ Slot = 4; Token = (Get-E2EPoolOwner).Token; Label = "amte2e-x-src" } }
            Mock Clear-E2EPoolProject {}; Mock Switch-E2EPoolProcess {}; Mock Assert-E2EPoolOffProcess {}; Mock Remove-E2EPoolLease {}; Mock Rename-E2EPoolProject {}
            Remove-E2EProject "amte2e-x-src" -Org "o"
            Should -Invoke Clear-E2EPoolProject -Times 1 -Exactly -ParameterFilter { $ProjectId -eq "p4" }
            Should -Invoke Rename-E2EPoolProject -Times 0 -Exactly
        }
    }

    It "a crashed run's project from before #3366 is renamed back to its pool name on give-back" {
        InModuleScope E2EAzDo {
            Mock Get-E2EProjectOrNull { [pscustomobject]@{ id = "p5"; name = "amte2e-3258-old-src" } }
            Mock Get-E2EPoolLease { [pscustomobject]@{ Slot = 5; Token = (Get-E2EPoolOwner).Token; Label = "" } }
            Mock Clear-E2EPoolProject {}; Mock Switch-E2EPoolProcess {}; Mock Assert-E2EPoolOffProcess {}; Mock Remove-E2EPoolLease {}; Mock Rename-E2EPoolProject {}
            Reset-E2EPoolProject -Name "amte2e-3258-old-src" -Org "o" | Should -Be "amte2e-pool-05"
            Should -Invoke Rename-E2EPoolProject -Times 1 -Exactly -ParameterFilter { $ProjectId -eq "p5" -and $Name -eq "amte2e-pool-05" }
        }
    }

    It "the label survives the lease text round trip and a renewal (#3366)" {
        InModuleScope E2EAzDo {
            $t = ConvertTo-E2EPoolLease -Slot 7 -Claimed ([datetime]::UtcNow) -Expires ([datetime]::UtcNow.AddHours(2)) -Item 3366 -Label "amte2e-3366-p1-wicore-src"
            (ConvertFrom-E2EPoolLease $t).Label | Should -Be "amte2e-3366-p1-wicore-src"
            $record = [pscustomobject]@{ Slot = 7; ObjectId = "c1"; Text = $t }
            Mock Assert-E2EPoolLeaseHeld { (ConvertFrom-E2EPoolLease $record.Text) | Add-Member -NotePropertyName Record -NotePropertyValue $record -PassThru -Force }
            Mock Set-E2EPoolLeaseRecord { $script:sent = $Text; $true }
            Set-E2EPoolLease "p1" "o" -Renew
            (ConvertFrom-E2EPoolLease $script:sent).Label | Should -Be "amte2e-3366-p1-wicore-src"
        }
    }

    It "Resolve-E2EPoolName finds each label's pool project in either org, scoped to a run (#3366)" {
        InModuleScope E2EAzDo {
            Mock Get-E2EPoolProject { @([pscustomobject]@{ Name = "amte2e-pool-11"; Lease = [pscustomobject]@{ Label = "x-src"; Run = "r1" } }, [pscustomobject]@{ Name = "amte2e-pool-12"; Lease = [pscustomobject]@{ Label = "x-src"; Run = "r2" } }) } -ParameterFilter { $Org -eq "s" }
            Mock Get-E2EPoolProject { @([pscustomobject]@{ Name = "amte2e-pool-21"; Lease = [pscustomobject]@{ Label = "x-tgt"; Run = "r1" } }) } -ParameterFilter { $Org -eq "t" }
            $r = Resolve-E2EPoolName -Labels "x-src", "x-tgt", "x-none" -Run "r1" -Org "s", "t"
            $r["x-src"].Name | Should -Be "amte2e-pool-11"; $r["x-src"].Org | Should -Be "s"
            $r["x-tgt"].Name | Should -Be "amte2e-pool-21"; $r["x-tgt"].Org | Should -Be "t"
            $r.Contains("x-none") | Should -BeFalse
        }
    }

    It "Resolve-E2EPoolName refuses a label held twice (#3366)" {
        InModuleScope E2EAzDo {
            Mock Get-E2EPoolProject { @([pscustomobject]@{ Name = "amte2e-pool-11"; Lease = [pscustomobject]@{ Label = "x-src"; Run = "r1" } }, [pscustomobject]@{ Name = "amte2e-pool-12"; Lease = [pscustomobject]@{ Label = "x-src"; Run = "r2" } }) }
            { Resolve-E2EPoolName -Labels "x-src" -Org "s" } | Should -Throw "Label 'x-src' is held twice*"
        }
    }
}

Describe "a label held by two leases (#3472)" {
    BeforeEach { $env:AMTE2E_POOL_OWNER = "4242:mine" }

    It "resolves a label to this run's lease when a dead lease of another run holds it too" {
        InModuleScope E2EAzDo {
            Mock Get-E2EPoolProject { @([pscustomobject]@{ Name = "amte2e-pool-11"; State = "Held"; Lease = [pscustomobject]@{ Label = "x-src"; Run = "mine"; Pid = "4242" } }, [pscustomobject]@{ Name = "amte2e-pool-19"; State = "Orphaned"; Lease = [pscustomobject]@{ Label = "x-src"; Run = "old"; Pid = "1" } }) } -ParameterFilter { $Org -eq "s" }
            Mock Get-E2EPoolProject { @() } -ParameterFilter { $Org -eq "t" }
            $r = Resolve-E2EPoolName -Labels "x-src" -Org "s", "t"
            $r["x-src"].Name | Should -Be "amte2e-pool-11"; $r["x-src"].Org | Should -Be "s"
        }
    }

    It "resolves a label held by one lease of another run to it, whatever its state (a seed run as its own process)" {
        InModuleScope E2EAzDo {
            Mock Get-E2EPoolProject { @([pscustomobject]@{ Name = "amte2e-pool-19"; State = "Orphaned"; Lease = [pscustomobject]@{ Label = "x-src"; Run = "seed"; Pid = "1" } }) }
            (Resolve-E2EPoolName -Labels "x-src" -Org "s")["x-src"].Name | Should -Be "amte2e-pool-19"
        }
    }

    It "refuses a label held by two other runs, naming each holder's state, run and pid and the remedy" {
        InModuleScope E2EAzDo {
            Mock Get-E2EPoolProject { @([pscustomobject]@{ Name = "amte2e-pool-11"; State = "Held"; Lease = [pscustomobject]@{ Label = "x-src"; Run = "r1"; Pid = "11" } }, [pscustomobject]@{ Name = "amte2e-pool-19"; State = "Orphaned"; Lease = [pscustomobject]@{ Label = "x-src"; Run = "r2"; Pid = "19" } }) }
            { Resolve-E2EPoolName -Labels "x-src" -Org "s" } | Should -Throw "Label 'x-src' is held twice: s/amte2e-pool-11 (Held, run r1, pid 11) and s/amte2e-pool-19 (Orphaned, run r2, pid 19). Run with AMTE2E_POOL_OWNER*-Prefix x-src."
        }
    }

    It "refuses a label this run holds twice, once in each org" {
        InModuleScope E2EAzDo {
            Mock Get-E2EPoolProject { @([pscustomobject]@{ Name = "amte2e-pool-11"; State = "Held"; Lease = [pscustomobject]@{ Label = "x-src"; Run = "mine"; Pid = "4242" } }) } -ParameterFilter { $Org -eq "s" }
            Mock Get-E2EPoolProject { @([pscustomobject]@{ Name = "amte2e-pool-21"; State = "Held"; Lease = [pscustomobject]@{ Label = "x-src"; Run = "mine"; Pid = "4242" } }) } -ParameterFilter { $Org -eq "t" }
            { Resolve-E2EPoolName -Labels "x-src" -Org "s", "t" } | Should -Throw "Label 'x-src' is held twice: s/amte2e-pool-11*t/amte2e-pool-21*"
        }
    }

    It "a take frees other runs' dead leases under its label and keeps live ones, its own and other labels'" {
        InModuleScope E2EAzDo {
            $lease = { param($Label, $Run) [pscustomobject]@{ Label = $Label; Run = $Run; Pid = "1" } }
            Mock Get-E2EPoolProject { @(
                    [pscustomobject]@{ Id = "orph"; Name = "amte2e-pool-19"; State = "Orphaned"; Lease = (& $lease "x-src" "old") }
                    [pscustomobject]@{ Id = "exp"; Name = "amte2e-pool-18"; State = "Expired"; Lease = (& $lease "x-src" "old2") }
                    [pscustomobject]@{ Id = "live"; Name = "amte2e-pool-17"; State = "Held"; Lease = (& $lease "x-src" "other") }
                    [pscustomobject]@{ Id = "own"; Name = "amte2e-pool-16"; State = "Orphaned"; Lease = (& $lease "x-src" "mine") }
                    [pscustomobject]@{ Id = "else"; Name = "amte2e-pool-15"; State = "Orphaned"; Lease = (& $lease "y-src" "old") }) } -ParameterFilter { $Org -eq "s" }
            Mock Get-E2EPoolProject { @() } -ParameterFilter { $Org -eq "t" }
            Mock Remove-E2EPoolStaleLease { $true }
            Remove-E2EPoolLabelStaleLease -Label "x-src" -Org "s", "t"
            Should -Invoke Remove-E2EPoolStaleLease -Times 2 -Exactly
            Should -Invoke Remove-E2EPoolStaleLease -Times 1 -Exactly -ParameterFilter { $ProjectId -eq "orph" -and $Org -eq "s" }
            Should -Invoke Remove-E2EPoolStaleLease -Times 1 -Exactly -ParameterFilter { $ProjectId -eq "exp" }
        }
    }

    It "a reclaim that fails or loses its race does not stop the take; an outage does" {
        InModuleScope E2EAzDo {
            Mock Get-E2EPoolProject { @([pscustomobject]@{ Id = "a"; Name = "amte2e-pool-19"; State = "Orphaned"; Lease = [pscustomobject]@{ Label = "x-src"; Run = "old"; Pid = "1" } }, [pscustomobject]@{ Id = "b"; Name = "amte2e-pool-18"; State = "Expired"; Lease = [pscustomobject]@{ Label = "x-src"; Run = "old2"; Pid = "2" } }) }
            Mock Remove-E2EPoolStaleLease { $false } -ParameterFilter { $ProjectId -eq "a" }
            Mock Remove-E2EPoolStaleLease { throw "refused" } -ParameterFilter { $ProjectId -eq "b" }
            { Remove-E2EPoolLabelStaleLease -Label "x-src" -Org "s" } | Should -Not -Throw
            Mock Remove-E2EPoolStaleLease { throw [E2EUnavailableException]::new("down") } -ParameterFilter { $ProjectId -eq "a" }
            { Remove-E2EPoolLabelStaleLease -Label "x-src" -Org "s" } | Should -Throw "down"
        }
    }

    It "the take reclaims its label before it claims a slot" {
        InModuleScope E2EAzDo {
            $script:order = [System.Collections.Generic.List[string]]::new()
            Mock Get-E2EPoolProject { @() } -ParameterFilter { $Owner }
            Mock Remove-E2EPoolLabelStaleLease { $script:order.Add("reclaim") }
            Mock Get-E2EPoolProject { @([pscustomobject]@{ Id = "p1"; Name = "amte2e-pool-01"; Slot = 1; Lease = $null; State = "Free" }) } -ParameterFilter { $All }
            Mock New-E2EPoolLease { $script:order.Add("claim"); $true }
            Mock Clear-E2EPoolProject {}; Mock Switch-E2EPoolProcess {}; Mock Assert-E2EPoolOffProcess {}; Mock Set-E2EPoolLease {}
            Mock Invoke-E2ERest { [pscustomobject]@{ id = "p1"; name = "amte2e-pool-01" } }
            Request-E2EPoolProject -Name "amte2e-x-src" -Org "s" | Out-Null
            ($script:order -join ",") | Should -Be "reclaim,claim"
            Should -Invoke Remove-E2EPoolLabelStaleLease -Times 1 -Exactly -ParameterFilter { $Label -eq "amte2e-x-src" }
        }
    }

    It "names the project and the wait when the store never learns the name" {
        InModuleScope E2EAzDo {
            Mock Start-Sleep {}
            Mock Invoke-E2ERest { throw "The project specified is not found in hierarchy." } -ParameterFilter { $Path -like "_apis/wit/wiql*" }
            { Wait-E2EProjectInHierarchy "amte2e-x-tgt" "o" -Tries 4 -WaitSeconds 3 } | Should -Throw "Project o/amte2e-x-tgt answers by its name, but the work item store still did not know it after 12 seconds*"
        }
    }

    It "stops at once on an unavailable Azure DevOps" {
        InModuleScope E2EAzDo {
            Mock Start-Sleep {}
            Mock Invoke-E2ERest { throw [E2EUnavailableException]::new("POST _apis/wit/wiql in o returned HTML instead of JSON; it is not sent again, as it may have been applied. Every lease is kept.") } -ParameterFilter { $Path -like "_apis/wit/wiql*" }
            { Wait-E2EProjectInHierarchy "amte2e-x-tgt" "o" } | Should -Throw "POST _apis/wit/wiql in o returned HTML*"
            Should -Invoke Invoke-E2ERest -Times 1 -Exactly -ParameterFilter { $Path -like "_apis/wit/wiql*" }
        }
    }

    It "New-E2EProject returns the pool project only after the hierarchy wait on its own name (#3366)" {
        InModuleScope E2EAzDo {
            Mock Request-E2EPoolProject { [pscustomobject]@{ id = "p1"; name = "amte2e-pool-01"; PoolSlot = 1 } }
            Mock Invoke-E2ERest { [pscustomobject]@{ value = @() } } -ParameterFilter { $Path -like "*classificationnodes*" }
            Mock Wait-E2EProjectInHierarchy {}
            (New-E2EProject -Name "amte2e-x-tgt" -Org "nkdagility-adomt-target").name | Should -Be "amte2e-pool-01"
            Should -Invoke Invoke-E2ERest -Times 1 -Exactly -ParameterFilter { $Path -eq "amte2e-pool-01/_apis/wit/classificationnodes" }
            Should -Invoke Wait-E2EProjectInHierarchy -Times 1 -Exactly -ParameterFilter { $Name -eq "amte2e-pool-01" }
        }
    }
}

Describe "an HTML page parsed as XML (#3351, Codex review)" {
    It "is not an answer: the read retries, then stops with the clear line, and never reads as no lease" {
        InModuleScope E2EAzDo {
            $script:Headers = @{ Authorization = "x" }
            Mock Start-Sleep {}
            Mock Invoke-RestMethod { [xml]'<html><head><title>Azure DevOps</title></head><body>busy</body></html>' }
            { Get-E2EPoolLease "p1" "nkdagility-adomt-source" } | Should -Throw "*returned HTML instead of JSON after 6 tries*"
            Should -Invoke Invoke-RestMethod -Times 6 -Exactly
        }
    }

    It "a parsed XML page on a write is not sent again" {
        InModuleScope E2EAzDo {
            $script:Headers = @{ Authorization = "x" }
            Mock Invoke-RestMethod { [xml]'<html><body>busy</body></html>' }
            { Invoke-E2ERest "_apis/projects/p1/teams" -Org "nkdagility-adomt-source" -Method POST -Body @{ name = "x" } } | Should -Throw "*returned HTML instead of JSON; it is not sent again*"
            Should -Invoke Invoke-RestMethod -Times 1 -Exactly
        }
    }
}

Describe "WIQL queries are reads (#3351, CodeRabbit review)" {
    It "a WIQL query answered with HTML is retried like a read, then returns the JSON" {
        InModuleScope E2EAzDo {
            $script:Headers = @{ Authorization = "x" }; $script:n = 0
            Mock Start-Sleep {}
            Mock Invoke-RestMethod { $script:n++; if ($script:n -lt 3) { "<html>busy</html>" } else { [pscustomobject]@{ workItems = @([pscustomobject]@{ id = 7 }) } } }
            @(Get-E2EProjectWorkItemIds "p1" "nkdagility-adomt-source") | Should -Be @(7)
            Should -Invoke Invoke-RestMethod -Times 3 -Exactly
        }
    }

    It "the hierarchy check retries a WIQL query answered with HTML" {
        InModuleScope E2EAzDo {
            $script:Headers = @{ Authorization = "x" }; $script:n = 0
            Mock Start-Sleep {}
            Mock Invoke-RestMethod { $script:n++; if ($script:n -lt 2) { "<html>busy</html>" } else { [pscustomobject]@{ workItems = @() } } }
            { Wait-E2EProjectInHierarchy "amte2e-x-tgt" "nkdagility-adomt-target" } | Should -Not -Throw
            Should -Invoke Invoke-RestMethod -Times 2 -Exactly
        }
    }

    It "any other POST answered with HTML is still not sent again" {
        InModuleScope E2EAzDo {
            $script:Headers = @{ Authorization = "x" }
            Mock Invoke-RestMethod { "<html>busy</html>" }
            { Invoke-E2ERest "p1/_apis/wit/classificationnodes/Areas" -Org "nkdagility-adomt-target" -Method POST -Body @{ name = "x" } } | Should -Throw "*it is not sent again*"
            Should -Invoke Invoke-RestMethod -Times 1 -Exactly
        }
    }
}

Describe "Clear-E2EPoolProject waits for the repo listing to be the new repo, by id (#3369)" {
    BeforeEach {
        InModuleScope E2EAzDo {
            $env:AMTE2E_POOL_OWNER = "4242:runA"
            $script:oldRepo = [pscustomobject]@{ id = "old1"; name = "amte2e-pool-01"; defaultBranch = "refs/heads/main" }
            $script:newRepo = [pscustomobject]@{ id = "new1"; name = "amte2e-pool-new-abc123" }
            $script:listings = [System.Collections.Generic.Queue[object]]::new()
            Mock Assert-E2EPoolLeaseHeld {}
            Mock Invoke-E2ERest { [pscustomobject]@{ id = "p1"; name = "amte2e-pool-01"; defaultTeam = @{ id = "t0" } } } -ParameterFilter { $Path -eq "_apis/projects/p1" }
            Mock Invoke-E2ERest { $script:newRepo } -ParameterFilter { $Path -eq "p1/_apis/git/repositories" -and $Method -eq "POST" }
            Mock Invoke-E2ERest {} -ParameterFilter { $Method -eq "DELETE" }
            # #3359's leftover query: no leftovers here.
            Mock Invoke-E2ERest { [pscustomobject]@{ workItems = @() } } -ParameterFilter { $Path -eq "p1/_apis/wit/wiql" }
            # #3366 renames the one repo after the project once the wait is over; it does so by id.
            Mock Invoke-E2ERest {} -ParameterFilter { $Method -eq "PATCH" -and $Path -eq "p1/_apis/git/repositories/new1" }
            Mock Get-E2EList { @() }
            Mock Get-E2EList { if ($script:listings.Count -gt 1) { $script:listings.Dequeue() } else { $script:listings.Peek() } } -ParameterFilter { $Path -eq "p1/_apis/git/repositories" }
            Mock Get-E2EProjectWorkItemIds { @() }
            Mock Get-E2EDashboards { @() }
            Mock Get-E2EQueryItems { @() }
            Mock Get-E2EChildNodes { [pscustomobject]@{ Root = @{ id = 1 }; Children = @() } }
            Mock Test-E2EPoolClear { @() }
            Mock Start-Sleep {}
        }
    }

    It "returns as soon as the listing is exactly the new repo, after the deleted one lingers" {
        InModuleScope E2EAzDo {
            $script:listings.Enqueue(@($script:oldRepo))
            1..3 | ForEach-Object { $script:listings.Enqueue(@($script:oldRepo, $script:newRepo)) }
            $script:listings.Enqueue(@($script:newRepo))
            { Clear-E2EPoolProject "p1" "o" } | Should -Not -Throw
            # three lingering reads, then three reads of only the new repo in a row: five waits in between
            Should -Invoke Start-Sleep -Times 5 -Exactly -ParameterFilter { $Seconds -eq 5 }
            Should -Invoke Invoke-E2ERest -Times 1 -Exactly -ParameterFilter { $Path -eq "p1/_apis/git/repositories/old1" -and $Method -eq "DELETE" }
        }
    }

    It "does not take one read of only the new repo as settled when the deleted repo shows again" {
        InModuleScope E2EAzDo {
            $script:listings.Enqueue(@($script:oldRepo))
            $script:listings.Enqueue(@($script:newRepo))
            $script:listings.Enqueue(@($script:oldRepo, $script:newRepo))
            $script:listings.Enqueue(@($script:newRepo))
            $script:listings.Enqueue(@($script:newRepo))
            $script:listings.Enqueue(@($script:newRepo))
            { Clear-E2EPoolProject "p1" "o" } | Should -Not -Throw
            # new, old+new (the count starts again), then three of only the new repo: four waits in between
            Should -Invoke Start-Sleep -Times 4 -Exactly
            # six reads while waiting, then one more to name the repo after the project (#3366)
            Should -Invoke Get-E2EList -Times 7 -Exactly -ParameterFilter { $Path -eq "p1/_apis/git/repositories" }
        }
    }

    It "fails loudly, naming the stale repo and the time waited, when the deleted repo stays listed" {
        InModuleScope E2EAzDo {
            $script:listings.Enqueue(@($script:oldRepo))
            $script:listings.Enqueue(@($script:oldRepo, $script:newRepo))
            $e = { Clear-E2EPoolProject "p1" "o" } | Should -Throw -PassThru
            $e.Exception.Message | Should -BeLike "*stale repo amte2e-pool-01 (old1)*after 300s*lease is kept*"
            Should -Invoke Test-E2EPoolClear -Times 0 -Exactly
            Should -Invoke Start-Sleep -Times 60 -Exactly
        }
    }

    It "does not take an empty listing as done" {
        InModuleScope E2EAzDo {
            $script:listings.Enqueue(@($script:oldRepo))
            $script:listings.Enqueue(@())
            { Clear-E2EPoolProject "p1" "o" } | Should -Throw "*lists no repo*new repo new1 is not listed*after 300s*"
        }
    }

    It "says the listing never held still, not that it lists no repo, when only the new repo shows but never 3 reads in a row" {
        InModuleScope E2EAzDo {
            $script:reads = 0
            Mock Get-E2EList { $script:reads++; if ($script:reads -eq 1) { @($script:oldRepo) } elseif ($script:reads % 2) { @() } else { @($script:newRepo) } } -ParameterFilter { $Path -eq "p1/_apis/git/repositories" }
            { Clear-E2EPoolProject "p1" "o" } | Should -Throw "*did not list only the new repo new1 for 3 reads in a row*after 300s*"
        }
    }

    It "does not take a listing of one other repo as done" {
        InModuleScope E2EAzDo {
            $script:listings.Enqueue(@($script:oldRepo))
            $script:listings.Enqueue(@($script:oldRepo))
            { Clear-E2EPoolProject "p1" "o" } | Should -Throw "*stale repo amte2e-pool-01 (old1)*new repo new1 is not listed*"
        }
    }

    It "an outage while waiting stops the clear as an outage" {
        InModuleScope E2EAzDo {
            $script:listings.Enqueue(@($script:oldRepo))
            $script:n = 0
            Mock Get-E2EList { $script:n++; if ($script:n -gt 1) { throw [E2EUnavailableException]::new("GET p1/_apis/git/repositories in o returned HTML instead of JSON after 4 tries; Azure DevOps is unavailable. Every lease is kept.") }; @($script:oldRepo) } -ParameterFilter { $Path -eq "p1/_apis/git/repositories" }
            $e = { Clear-E2EPoolProject "p1" "o" } | Should -Throw -PassThru
            $e.Exception | Should -BeOfType [E2EUnavailableException]
        }
    }
}

Describe "Get-E2EPoolInventory names the repo it could not read (#3369)" {
    BeforeEach {
        InModuleScope E2EAzDo {
            Mock Invoke-E2ERest { [pscustomobject]@{ id = "p1"; name = "amte2e-x"; defaultTeam = @{ id = "t0" } } } -ParameterFilter { $Path -eq "_apis/projects/p1" }
            Mock Get-E2EList { @() }
            Mock Get-E2EProjectWorkItemIds { @() }
            Mock Get-E2EChildNodes { [pscustomobject]@{ Root = @{ id = 1 }; Children = @() } }
            Mock Get-E2EPoolLeftoverProblems { @() }
            Mock Get-E2EQueryItems { @() }
            Mock Get-E2EDashboards { @() }
        }
    }

    It "reports repoRefs=-1 with the repo id and the error when its refs cannot be read" {
        InModuleScope E2EAzDo {
            Mock Get-E2EList { @([pscustomobject]@{ id = "old1"; name = "gone" }) } -ParameterFilter { $Path -eq "p1/_apis/git/repositories" }
            Mock Get-E2EList { throw "TF401019: The Git repository with name or identifier old1 does not exist" } -ParameterFilter { $Path -eq "p1/_apis/git/repositories/old1/refs" }
            $why = @{}
            $inv = Get-E2EPoolInventory "p1" "o" -Why $why
            $inv.repoRefs | Should -Be -1
            $inv.reposNotOne | Should -Be 0
            $why.repoRefs | Should -BeLike "*gone (old1)*TF401019*"
            @(Test-E2EPoolClear "p1" "o") | Should -Be @("repoRefs=-1 (repo gone (old1) could not be read: TF401019: The Git repository with name or identifier old1 does not exist)")
        }
    }

    It "reports Azure DevOps's own reason from the reply body, not only the HTTP status" {
        InModuleScope E2EAzDo {
            Mock Get-E2EList { @([pscustomobject]@{ id = "old1"; name = "gone" }) } -ParameterFilter { $Path -eq "p1/_apis/git/repositories" }
            Mock Get-E2EList {
                $er = [Management.Automation.ErrorRecord]::new([Exception]::new("Response status code does not indicate success: 404 (Not Found)."), "x", "NotSpecified", $null)
                $er.ErrorDetails = [Management.Automation.ErrorDetails]::new('{"message":"TF401019: The Git repository with name or identifier old1 does not exist"}')
                throw $er
            } -ParameterFilter { $Path -eq "p1/_apis/git/repositories/old1/refs" }
            $why = @{}
            $null = Get-E2EPoolInventory "p1" "o" -Why $why
            $why.repoRefs | Should -BeLike "*gone (old1) could not be read: TF401019*"
        }
    }

    It "names the listed repos when the listing does not hold exactly one" {
        InModuleScope E2EAzDo {
            Mock Get-E2EList { @([pscustomobject]@{ id = "old1"; name = "gone" }, [pscustomobject]@{ id = "new1"; name = "fresh" }) } -ParameterFilter { $Path -eq "p1/_apis/git/repositories" }
            $why = @{}
            (Get-E2EPoolInventory "p1" "o" -Why $why).repoRefs | Should -Be -1
            $why.repoRefs | Should -Be "the listing holds 2 repos: gone (old1), fresh (new1)"
        }
    }

    It "a cleared project still reads 0 everywhere, so the numeric contract is unchanged" {
        InModuleScope E2EAzDo {
            Mock Get-E2EList { @([pscustomobject]@{ id = "new1"; name = "fresh" }) } -ParameterFilter { $Path -eq "p1/_apis/git/repositories" }
            @(Test-E2EPoolClear "p1" "o").Count | Should -Be 0
        }
    }

    It "an outage while reading refs still stops the check" {
        InModuleScope E2EAzDo {
            Mock Get-E2EList { @([pscustomobject]@{ id = "old1"; name = "gone" }) } -ParameterFilter { $Path -eq "p1/_apis/git/repositories" }
            Mock Get-E2EList { throw [E2EUnavailableException]::new("GET refs in o returned HTML instead of JSON after 4 tries; Azure DevOps is unavailable. Every lease is kept.") } -ParameterFilter { $Path -like "*/refs" }
            $e = { Get-E2EPoolInventory "p1" "o" } | Should -Throw -PassThru
            $e.Exception | Should -BeOfType [E2EUnavailableException]
        }
    }
}

Describe "Assert-E2EPoolOffProcess (#3362)" {
    BeforeEach {
        InModuleScope E2EAzDo {
            Mock Start-Sleep {}
            Mock Get-E2EProcessId { "agile-id" }
            Mock Invoke-E2ERest { [pscustomobject]@{ value = @([pscustomobject]@{ name = "Bug" }, [pscustomobject]@{ name = "Task" }) } } -ParameterFilter { $Path -like "_apis/work/processes/*/workitemtypes" }
            # Called with the project id (a GUID), as the pool does; a harness-name check on it would refuse it.
            Mock Invoke-E2ERest { [pscustomobject]@{ workItems = @([pscustomobject]@{ id = 1 }, [pscustomobject]@{ id = 2 }) } } -ParameterFilter { $Path -like "*/_apis/wit/wiql*" -and $Method -eq "POST" }
            Mock Invoke-E2ERest { [pscustomobject]@{ value = @(
                [pscustomobject]@{ referenceName = "Microsoft.BugCategory"; workItemTypes = @([pscustomobject]@{ name = "Bug" }) },
                [pscustomobject]@{ referenceName = "Microsoft.HiddenCategory"; workItemTypes = @([pscustomobject]@{ name = "Shared Steps" }, [pscustomobject]@{ name = "Shared Parameter" }) }) } } -ParameterFilter { $Path -like "*/_apis/wit/workitemtypecategories" }
        }
    }

    It "counts the shared system types (Shared Steps, Shared Parameter) as on the process" {
        InModuleScope E2EAzDo {
            Mock Invoke-E2ERest { [pscustomobject]@{ value = @([pscustomobject]@{ fields = @{ 'System.WorkItemType' = "Shared Steps" } }, [pscustomobject]@{ fields = @{ 'System.WorkItemType' = "Shared Parameter" } }) } } -ParameterFilter { $Path -like "_apis/wit/workitems?ids=*" }
            { Assert-E2EPoolOffProcess "2f412c3a-ff84-4a15-a3af-57a032c071de" "amte2e-agile" "org" -Tries 1 } | Should -Not -Throw
        }
    }

    It "waits while work items still read with the old process's types, then returns" {
        InModuleScope E2EAzDo {
            $script:reads = 0
            Mock Invoke-E2ERest {
                $script:reads++
                $t = if ($script:reads -lt 3) { "Old Bug" } else { "Bug" }
                [pscustomobject]@{ value = @([pscustomobject]@{ fields = @{ 'System.WorkItemType' = $t } }, [pscustomobject]@{ fields = @{ 'System.WorkItemType' = "Task" } }) }
            } -ParameterFilter { $Path -like "_apis/wit/workitems?ids=*" }
            { Assert-E2EPoolOffProcess "2f412c3a-ff84-4a15-a3af-57a032c071de" "amte2e-agile" "org" } | Should -Not -Throw
            $script:reads | Should -Be 3
        }
    }

    It "counts a VS402805 read as not yet moved" {
        InModuleScope E2EAzDo {
            $script:reads = 0
            Mock Invoke-E2ERest {
                $script:reads++
                if ($script:reads -eq 1) { throw "VS402805: Cannot find work item type with reference name 'amte2e-x-process.Bug'" }
                [pscustomobject]@{ value = @([pscustomobject]@{ fields = @{ 'System.WorkItemType' = "Bug" } }) }
            } -ParameterFilter { $Path -like "_apis/wit/workitems?ids=*" }
            { Assert-E2EPoolOffProcess "2f412c3a-ff84-4a15-a3af-57a032c071de" "amte2e-agile" "org" } | Should -Not -Throw
            $script:reads | Should -Be 2
        }
    }

    It "throws one line naming the project and the types left when they never move" {
        InModuleScope E2EAzDo {
            Mock Invoke-E2ERest { [pscustomobject]@{ value = @([pscustomobject]@{ fields = @{ 'System.WorkItemType' = "Old Bug" } }) } } -ParameterFilter { $Path -like "_apis/wit/workitems?ids=*" }
            { Assert-E2EPoolOffProcess "2f412c3a-ff84-4a15-a3af-57a032c071de" "amte2e-agile" "org" -Tries 3 } | Should -Throw "*2f412c3a*Old Bug*lease is kept*"
        }
    }

    It "passes an outage on" {
        InModuleScope E2EAzDo {
            Mock Invoke-E2ERest { throw [E2EUnavailableException]::new("GET x returned HTTP 503 after 6 tries") } -ParameterFilter { $Path -like "_apis/wit/workitems?ids=*" }
            { Assert-E2EPoolOffProcess "2f412c3a-ff84-4a15-a3af-57a032c071de" "amte2e-agile" "org" } | Should -Throw "*HTTP 503*"
            Should -Invoke Invoke-E2ERest -Times 1 -ParameterFilter { $Path -like "_apis/wit/workitems?ids=*" }
        }
    }
}

Describe "give-back keeps the lease until the work items are off the old process (#3362)" {
    It "does not release the lease when the check fails" {
        InModuleScope E2EAzDo {
            $env:AMTE2E_POOL_OWNER = "4242:runA"
            Mock Get-E2EProjectOrNull { [pscustomobject]@{ id = "p1"; name = "amte2e-x-tgt" } }
            Mock Get-E2EPoolLease { [pscustomobject]@{ Token = (Get-E2EPoolOwner).Token; Slot = 1 } }
            Mock Clear-E2EPoolProject {}
            Mock Switch-E2EPoolProcess {}
            Mock Assert-E2EPoolOffProcess { throw "still on the old process" }
            Mock Rename-E2EPoolProject {}
            Mock Remove-E2EPoolLease {}
            { Reset-E2EPoolProject -Name "amte2e-x-tgt" -Org "org" } | Should -Throw "*old process*"
            Should -Invoke Remove-E2EPoolLease -Times 0
        }
    }
}

Describe "the process switch is asked for again (#3359)" {
    BeforeEach {
        InModuleScope E2EAzDo {
            $script:ProcessSwitchPolls = 2
            Mock Start-Sleep {}
            Mock Get-E2EProcessId { "agile-id" }
            Mock Assert-E2EPoolLeaseHeld {}
            Mock Invoke-E2ERest { [pscustomobject]@{ id = "p1"; name = "amte2e-pool-03" } } -ParameterFilter { $Path -eq "_apis/projects/p1" }
            Mock Invoke-E2ERest {} -ParameterFilter { $Path -like "*projectprocessmigration" }
            Mock Invoke-E2ERest { [pscustomobject]@{ value = @() } } -ParameterFilter { $Path -like "*workitemtypes" }
        }
    }
    AfterEach { InModuleScope E2EAzDo { $script:ProcessSwitchPolls = 40 } }

    It "asks again when the first wait ends unswitched, and succeeds on a later attempt" {
        InModuleScope E2EAzDo {
            $script:reads = 0
            # Unswitched for the first attempt's 3 reads (plus the read before it) and the second's first read.
            Mock Get-E2EProjectProcessId { $script:reads++; if ($script:reads -le 5) { "other" } else { "agile-id" } }
            Switch-E2EPoolProcess "p1" "amte2e-agile" "o"
            Should -Invoke Invoke-E2ERest -Times 2 -Exactly -ParameterFilter { $Path -like "*projectprocessmigration" }
        }
    }

    It "a refused repeat request still waits for the earlier switch, and still ends in the one line" {
        InModuleScope E2EAzDo {
            $script:posts = 0
            Mock Invoke-E2ERest { $script:posts++; if ($script:posts -gt 1) { throw "A process migration is already in progress." } } -ParameterFilter { $Path -like "*projectprocessmigration" }
            Mock Get-E2EProjectProcessId { "other" }
            $err = $null
            try { Switch-E2EPoolProcess "p1" "amte2e-agile" "o" } catch { $err = $_.Exception.Message }
            $err | Should -Be "Project amte2e-pool-03 in o did not switch to process 'amte2e-agile' after 3 attempts; the lease is kept."
            Should -Invoke Invoke-E2ERest -Times 3 -Exactly -ParameterFilter { $Path -like "*projectprocessmigration" }
        }
    }

    It "after a refused repeat request it keeps polling, and succeeds when the earlier switch finishes" {
        InModuleScope E2EAzDo {
            $script:posts = 0; $script:reads = 0
            Mock Invoke-E2ERest { $script:posts++; if ($script:posts -gt 1) { throw "A process migration is already in progress." } } -ParameterFilter { $Path -like "*projectprocessmigration" }
            # Unswitched through the first attempt (the read before it plus 3 polls), switched on the second attempt's second poll.
            Mock Get-E2EProjectProcessId { $script:reads++; if ($script:reads -le 5) { "other" } else { "agile-id" } }
            Switch-E2EPoolProcess "p1" "amte2e-agile" "o"
            Should -Invoke Invoke-E2ERest -Times 2 -Exactly -ParameterFilter { $Path -like "*projectprocessmigration" }
        }
    }

    It "a repeat request refused for another reason is reported at once" {
        InModuleScope E2EAzDo {
            $script:posts = 0
            Mock Invoke-E2ERest { $script:posts++; if ($script:posts -gt 1) { throw "Forbidden" } } -ParameterFilter { $Path -like "*projectprocessmigration" }
            Mock Get-E2EProjectProcessId { "other" }
            { Switch-E2EPoolProcess "p1" "amte2e-agile" "o" } | Should -Throw "Forbidden"
            Should -Invoke Invoke-E2ERest -Times 2 -Exactly -ParameterFilter { $Path -like "*projectprocessmigration" }
        }
    }

    It "a refused first request is not hidden" {
        InModuleScope E2EAzDo {
            Mock Invoke-E2ERest { throw "Forbidden" } -ParameterFilter { $Path -like "*projectprocessmigration" }
            Mock Get-E2EProjectProcessId { "other" }
            { Switch-E2EPoolProcess "p1" "amte2e-agile" "o" } | Should -Throw "Forbidden"
        }
    }

    It "after 3 attempts throws one line naming the project and saying the lease is kept" {
        InModuleScope E2EAzDo {
            Mock Get-E2EProjectProcessId { "other" }
            $err = $null
            try { Switch-E2EPoolProcess "p1" "amte2e-agile" "o" } catch { $err = $_.Exception.Message }
            $err | Should -Be "Project amte2e-pool-03 in o did not switch to process 'amte2e-agile' after 3 attempts; the lease is kept."
            $err | Should -Not -Match "`n"
            Should -Invoke Invoke-E2ERest -Times 3 -Exactly -ParameterFilter { $Path -like "*projectprocessmigration" }
        }
    }

    It "a reset that hits it keeps the lease" {
        InModuleScope E2EAzDo {
            $env:AMTE2E_POOL_OWNER = "4242:runA"
            Mock Invoke-E2ERest { [pscustomobject]@{ id = "p1"; name = "amte2e-x-tgt" } } -ParameterFilter { -not $Method -or $Method -eq "GET" }
            Mock Get-E2EPoolLease { [pscustomobject]@{ Slot = 4; Token = (Get-E2EPoolOwner).Token } }
            Mock Clear-E2EPoolProject {}
            Mock Switch-E2EPoolProcess { throw "Project amte2e-x-tgt in o did not switch to process 'amte2e-agile' after 3 attempts; the lease is kept." }
            Mock Remove-E2EPoolLease {}
            { Reset-E2EPoolProject -Name "amte2e-x-tgt" -Org "nkdagility-adomt-target" } | Should -Throw "*after 3 attempts; the lease is kept.*"
            Should -Invoke Remove-E2EPoolLease -Times 0 -Exactly
        }
    }
}

Describe "the clear makes copies of leftovers allowed leftovers (#3359)" {
    It "runs Set-E2EPoolLeftover on each leftover-titled item, and on no ordinary item" {
        InModuleScope E2EAzDo {
            Mock Assert-E2EPoolLeaseHeld {}
            Mock Start-Sleep {}
            Mock Invoke-E2ERest { [pscustomobject]@{ id = "p1"; name = "amte2e-x-tgt"; defaultTeam = @{ id = "t" } } } -ParameterFilter { $Path -eq "_apis/projects/p1" }
            Mock Invoke-E2ERest { [pscustomobject]@{ workItems = @(@{ id = 7 }, @{ id = 8 }) } } -ParameterFilter { $Path -eq "p1/_apis/wit/wiql" }
            Mock Invoke-E2ERest { [pscustomobject]@{ value = @([pscustomobject]@{ id = 9; fields = @{ "System.WorkItemType" = "Task" } }) } } -ParameterFilter { $Path -like "_apis/wit/workitems?ids=*" }
            Mock Invoke-E2ERest {}
            $script:idsRead = 0
            Mock Get-E2EProjectWorkItemIds { $script:idsRead++; if ($script:idsRead -eq 1) { 9 } }
            Mock Get-E2EList { @([pscustomobject]@{ id = "r"; name = "amte2e-x-tgt" }) } -ParameterFilter { $Path -eq "p1/_apis/git/repositories" }
            Mock Get-E2EList { @() }
            Mock Get-E2EDashboards { @() }
            Mock Get-E2EQueryItems { @() }
            Mock Get-E2EChildNodes { [pscustomobject]@{ Root = @{ id = 1 }; Children = @() } }
            Mock Set-E2EPoolLeftover {}
            Mock Test-E2EPoolClear {}
            Clear-E2EPoolProject "p1" "o"
            Should -Invoke Set-E2EPoolLeftover -Times 2 -Exactly
            Should -Invoke Set-E2EPoolLeftover -Times 1 -Exactly -ParameterFilter { $Id -eq 7 -and $ProjectName -eq "amte2e-x-tgt" }
            Should -Invoke Set-E2EPoolLeftover -Times 1 -Exactly -ParameterFilter { $Id -eq 8 }
            Should -Invoke Set-E2EPoolLeftover -Times 0 -Exactly -ParameterFilter { $Id -eq 9 }
            Should -Invoke Invoke-E2ERest -Times 1 -Exactly -ParameterFilter { $Path -eq "_apis/wit/workitems/9?destroy=true" }
        }
    }
}

Describe "Get-E2EPoolKeptReport names the projects an outage leaves leased (#3369)" {
    It "lists every held project in each org, then the -Prefix hint" {
        InModuleScope E2EAzDo {
            Mock Get-E2EPoolProject { @([pscustomobject]@{ Org = $Org; Id = "p3"; Name = "amte2e-3326-p1-wicore-src"; Slot = 3 }) } -ParameterFilter { $Org -eq "src" -and $Owner -eq "proof-3326-r1" }
            Mock Get-E2EPoolProject { @() } -ParameterFilter { $Org -eq "tgt" }
            $lines = @(Get-E2EPoolKeptReport -Orgs "src", "tgt" -Owner "proof-3326-r1" -Item 3326)
            $lines | Should -Be @(
                "Azure DevOps unavailable: pool projects kept leased:"
                "  src/amte2e-3326-p1-wicore-src (pool slot amte2e-pool-03)"
                "  tgt: none"
                "give them back later with tools/e2e/Remove-E2EObjects.ps1 -Prefix amte2e-3326-")
        }
    }

    It "says it could not list them when the listing fails too, keeps the hint and does not throw" {
        InModuleScope E2EAzDo {
            Mock Get-E2EPoolProject { throw [E2EUnavailableException]::new("GET _apis/projects in src returned HTML instead of JSON after 4 tries; Azure DevOps is unavailable. Every lease is kept.") }
            $lines = @(Get-E2EPoolKeptReport -Orgs "src" -Owner "r" -Item 3326)
            $lines[1] | Should -BeLike "  src: could not list them (GET _apis/projects in src returned HTML*"
            $lines[-1] | Should -Be "give them back later with tools/e2e/Remove-E2EObjects.ps1 -Prefix amte2e-3326-"
        }
    }
}

Describe "a later release clears an earlier NOT RELEASED (#3359)" {
    It "NOT RELEASED then released for the same project leaves nothing not released" {
        InModuleScope E2EAzDo {
            $n = [ordered]@{}
            Update-E2EPoolReleaseState $n "NOT RELEASED o/amte2e-x-tgt: Clearing o/amte2e-x-tgt left: repoRefs=-1"
            Update-E2EPoolReleaseState $n "released o/amte2e-x-tgt -> amte2e-pool-04 (cleared)"
            $n.Count | Should -Be 0
        }
    }

    It "NOT RELEASED with no later release still fails, with its last failure" {
        InModuleScope E2EAzDo {
            $n = [ordered]@{}
            Update-E2EPoolReleaseState $n "NOT RELEASED o/amte2e-x-tgt: first"
            Update-E2EPoolReleaseState $n "NOT RELEASED o/amte2e-x-tgt: second"
            @($n.Values) | Should -Be @("NOT RELEASED o/amte2e-x-tgt: second")
        }
    }

    It "a release of another project does not clear it" {
        InModuleScope E2EAzDo {
            $n = [ordered]@{}
            Update-E2EPoolReleaseState $n "NOT RELEASED o/amte2e-x-tgt: boom"
            Update-E2EPoolReleaseState $n "released o/amte2e-y-tgt -> amte2e-pool-05 (cleared)"
            Update-E2EPoolReleaseState $n "released p/amte2e-x-tgt -> amte2e-pool-01 (cleared)"
            @($n.Keys) | Should -Be @("o/amte2e-x-tgt")
        }
    }
}

Describe "Assert-E2EToken refreshes an Entra token before it expires (#3362)" {
    AfterEach { InModuleScope E2EAzDo { $script:Headers = $null; $script:TokenExpires = $null } }

    It "fetches a new token when the one held has less than 5 minutes left" {
        InModuleScope E2EAzDo {
            $script:Headers = @{ Authorization = "Bearer old" }; $script:TokenExpires = [datetime]::UtcNow.AddMinutes(3)
            Mock Initialize-E2E { $script:Headers = @{ Authorization = "Bearer new" }; $script:TokenExpires = [datetime]::UtcNow.AddMinutes(60) }
            Assert-E2EToken
            Should -Invoke Initialize-E2E -Times 1 -Exactly
            $script:Headers.Authorization | Should -Be "Bearer new"
        }
    }

    It "keeps a token with time left, and headers set without an expiry" {
        InModuleScope E2EAzDo {
            Mock Initialize-E2E {}
            $script:Headers = @{ Authorization = "Bearer ok" }; $script:TokenExpires = [datetime]::UtcNow.AddMinutes(40)
            Assert-E2EToken
            $script:TokenExpires = $null
            Assert-E2EToken
            Should -Invoke Initialize-E2E -Times 0 -Exactly
        }
    }

    It "a read retried after the token ran out is sent with the new token" {
        InModuleScope E2EAzDo {
            Mock Start-Sleep {}
            $script:Headers = @{ Authorization = "Bearer old" }; $script:TokenExpires = [datetime]::UtcNow.AddMinutes(30)
            Mock Initialize-E2E { $script:Headers = @{ Authorization = "Bearer new" }; $script:TokenExpires = [datetime]::UtcNow.AddMinutes(60) }
            $script:sent = @(); $script:n = 0
            Mock Invoke-RestMethod {
                $script:sent += $Headers.Authorization; $script:n++
                # The first try gets the sign-in page; by the retry the held token has run out.
                if ($script:n -eq 1) { $script:TokenExpires = [datetime]::UtcNow.AddMinutes(1); return "<html>sign in</html>" }
                [pscustomobject]@{ value = @() }
            }
            Invoke-E2ERest "_apis/projects" -Org "nkdagility-adomt-source" | Out-Null
            $script:sent | Should -Be @("Bearer old", "Bearer new")
        }
    }

    It "reads the token's expiry from az" {
        InModuleScope E2EAzDo {
            Remove-Item Env:AMT_TEST_PAT -ErrorAction SilentlyContinue
            $exp = [DateTimeOffset]::UtcNow.AddMinutes(20).ToUnixTimeSeconds()
            Mock az { "{ ""t"": ""tok"", ""e"": $exp }" }
            Initialize-E2E
            $script:Headers.Authorization | Should -Be "Bearer tok"
            [math]::Abs(($script:TokenExpires - [DateTimeOffset]::FromUnixTimeSeconds($exp).UtcDateTime).TotalSeconds) | Should -BeLessThan 1
        }
    }
}

Describe "Each scenario's run gets its own token (#3362)" {
    It "Reset-E2EToken drops the token held and fetches a new one, even one with time left" {
        InModuleScope E2EAzDo {
            $script:Headers = @{ Authorization = "Bearer earlier-scenario" }; $script:TokenExpires = [datetime]::UtcNow.AddMinutes(50)
            Mock Initialize-E2E { $script:Headers = @{ Authorization = "Bearer this-scenario" }; $script:TokenExpires = [datetime]::UtcNow.AddMinutes(60) }
            $r = Reset-E2EToken
            Should -Invoke Initialize-E2E -Times 1 -Exactly
            $script:Headers.Authorization | Should -Be "Bearer this-scenario"
            $r.Expires | Should -BeGreaterThan ([datetime]::UtcNow.AddMinutes(55))
        }
    }

    It "Get-E2EAuthHeader gives this process's token, renewed when under 5 minutes are left" {
        InModuleScope E2EAzDo {
            $script:Headers = @{ Authorization = "Bearer old" }; $script:TokenExpires = [datetime]::UtcNow.AddMinutes(3)
            Mock Initialize-E2E { $script:Headers = @{ Authorization = "Bearer new" }; $script:TokenExpires = [datetime]::UtcNow.AddMinutes(60) }
            Get-E2EAuthHeader | Should -Be "Bearer new"
            Get-E2EAuthHeader | Should -Be "Bearer new"
            Should -Invoke Initialize-E2E -Times 1 -Exactly
        }
    }

    It "no scenario script asks az for a token itself" {
        $hits = @(Get-ChildItem (Join-Path $PSScriptRoot 'scenarios') -Recurse -Filter *.ps1 | Select-String -Pattern 'get-access-token' -SimpleMatch)
        $hits | Should -BeNullOrEmpty
    }

    It "proof.ps1 fetches a token at the start of every scenario, before its seed" {
        $text = Get-Content (Join-Path $PSScriptRoot '..\..\.specify\memory\proof.ps1') -Raw
        $loop = $text.LastIndexOf('foreach ($d in Get-ChildItem tools/e2e/scenarios -Directory) {')
        $reset = $text.IndexOf('Reset-E2EToken', $loop)
        $seed = $text.IndexOf('pwsh -NoProfile -File $seed', $loop)
        $loop | Should -BeGreaterThan -1
        $reset | Should -BeGreaterThan $loop
        $reset | Should -BeLessThan $seed
    }
}

# Every harness wait is timed where it happens (#3391). Waits are appended to AMTE2E_WAITS_LOG as JSON lines.
Describe "waits are recorded (#3391)" {
    BeforeEach {
        $script:Log = Join-Path $TestDrive "waits-$([Guid]::NewGuid().ToString('N')).jsonl"
        $env:AMTE2E_WAITS_LOG = $script:Log; $env:AMTE2E_TIMING_SCENARIO = 'wicore'; $env:AMTE2E_TIMING_PHASE = 'seed'
        $env:AMTE2E_POOL_OWNER = "4242:runA"
    }
    AfterEach { $env:AMTE2E_WAITS_LOG = $null; $env:AMTE2E_TIMING_SCENARIO = $null; $env:AMTE2E_TIMING_PHASE = $null }

    It "Wait-E2E -Kind <Kind> appends one line naming the scenario, phase and kind" -ForEach @(@{ Kind = 'Process' }, @{ Kind = 'Other' }, @{ Kind = 'Outage' }) {
        InModuleScope E2EAzDo -Parameters @{ Kind = $Kind } {
            param($Kind)
            Mock Start-Sleep {}
            Wait-E2E -Seconds 3 -Kind $Kind
            Should -Invoke Start-Sleep -Times 1 -Exactly -ParameterFilter { $Seconds -eq 3 }
        }
        $lines = @(Get-Content $script:Log)
        $lines.Count | Should -Be 1
        $w = $lines[0] | ConvertFrom-Json
        $w.scenario | Should -Be 'wicore'; $w.phase | Should -Be 'seed'; $w.kind | Should -Be $Kind.ToLower()
        $w.seconds | Should -BeGreaterOrEqual 0
    }

    It "records nothing for -Kind None, nor when no waits file is named" {
        InModuleScope E2EAzDo { Mock Start-Sleep {}; Wait-E2E -Seconds 3 -Kind None }
        Test-Path $script:Log | Should -BeFalse
        $env:AMTE2E_WAITS_LOG = $null
        InModuleScope E2EAzDo { Mock Start-Sleep {}; Wait-E2E -Seconds 3 -Kind Other }
        Test-Path $script:Log | Should -BeFalse
    }

    It "ignores a waits file it cannot write, and still waits" {
        $env:AMTE2E_WAITS_LOG = Join-Path $TestDrive 'no\such\folder\waits.jsonl'
        InModuleScope E2EAzDo { Mock Start-Sleep {}; { Wait-E2E -Seconds 3 -Kind Other } | Should -Not -Throw; Should -Invoke Start-Sleep -Times 1 -Exactly }
    }

    It "a pool take records one pool wait, less the process switch inside it (FR-007)" {
        InModuleScope E2EAzDo {
            Mock Request-E2EPoolProjectTimed { Wait-E2E -Seconds 0.3 -Kind Process; Start-Sleep -Milliseconds 200; [pscustomobject]@{ name = 'amte2e-pool-01' } }
            (Request-E2EPoolProject -Name 'amte2e-3391-x-src' -Org 'nkdagility-adomt-source').name | Should -Be 'amte2e-pool-01'
        }
        $w = @(Get-Content $script:Log | ConvertFrom-Json)
        @($w.kind) | Should -Be @('process', 'pool')
        $w[0].seconds | Should -BeGreaterOrEqual 0.25
        $w[1].seconds | Should -BeGreaterOrEqual 0.15
        $w[1].seconds | Should -BeLessThan 0.45
    }

    It "an outage inside a pool take is counted once, as outage" {
        InModuleScope E2EAzDo {
            Mock Start-Sleep {}
            $script:Headers = @{ Authorization = "x" }; $script:n = 0
            Mock Invoke-RestMethod { $script:n++; if ($script:n -lt 3) { [Threading.Thread]::Sleep(150); $r = [Net.Http.HttpResponseMessage]::new([Net.HttpStatusCode]::ServiceUnavailable); throw [Microsoft.PowerShell.Commands.HttpResponseException]::new("busy", $r) }; [pscustomobject]@{ id = 'p1' } }
            Mock Request-E2EPoolProjectTimed { Invoke-E2ERest "_apis/projects/p1" -Org 'nkdagility-adomt-source' }
            Request-E2EPoolProject -Name 'amte2e-3391-x-src' -Org 'nkdagility-adomt-source' | Out-Null
        }
        $w = @(Get-Content $script:Log | ConvertFrom-Json)
        @($w.kind) | Should -Be @('outage', 'pool')
        $w[0].seconds | Should -BeGreaterOrEqual 0.25
        $w[1].seconds | Should -BeLessThan 0.25
    }

    It "an outage retry in Invoke-E2ERest is one outage wait, from the first failed request to the answer" {
        InModuleScope E2EAzDo {
            Mock Start-Sleep {}
            $script:Headers = @{ Authorization = "x" }; $script:n = 0
            Mock Invoke-RestMethod { $script:n++; if ($script:n -lt 4) { $r = [Net.Http.HttpResponseMessage]::new([Net.HttpStatusCode]::ServiceUnavailable); throw [Microsoft.PowerShell.Commands.HttpResponseException]::new("busy", $r) }; [pscustomobject]@{ value = @() } }
            Invoke-E2ERest "_apis/projects" -Org 'nkdagility-adomt-source' | Out-Null
            Should -Invoke Start-Sleep -Times 3 -Exactly
        }
        @(Get-Content $script:Log | ConvertFrom-Json).kind | Should -Be @('outage')
    }

    It "an outage that stops the run is recorded too, and a request that succeeds records nothing" {
        InModuleScope E2EAzDo {
            Mock Start-Sleep {}
            $script:Headers = @{ Authorization = "x" }
            Mock Invoke-RestMethod { [pscustomobject]@{ value = @() } }
            Invoke-E2ERest "_apis/projects" -Org 'nkdagility-adomt-source' | Out-Null
            Mock Invoke-RestMethod { $r = [Net.Http.HttpResponseMessage]::new([Net.HttpStatusCode]::ServiceUnavailable); throw [Microsoft.PowerShell.Commands.HttpResponseException]::new("busy", $r) }
            { Invoke-E2ERest "_apis/projects" -Org 'nkdagility-adomt-source' } | Should -Throw "*Azure DevOps is unavailable*"
        }
        @(Get-Content $script:Log | ConvertFrom-Json).kind | Should -Be @('outage')
    }
}
