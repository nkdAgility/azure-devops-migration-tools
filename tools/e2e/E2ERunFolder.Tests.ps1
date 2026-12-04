# Pester 5+. Run: Invoke-Pester ./tools/e2e
# Touches only a TestDrive folder; no test reaches Azure DevOps or the shared object-model cache.
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot "E2ERunFolder.psm1") -Force
}

Describe "Get-E2ETempRoot" {
    BeforeEach { $script:savedRoot = $env:AMTE2E_TEMP_ROOT }
    AfterEach { $env:AMTE2E_TEMP_ROOT = $script:savedRoot }

    It "uses AMTE2E_TEMP_ROOT when set" {
        $env:AMTE2E_TEMP_ROOT = "X:\somewhere"
        Get-E2ETempRoot | Should -Be "X:\somewhere"
    }

    It "falls back to D:\temp or the system temp folder" {
        $env:AMTE2E_TEMP_ROOT = $null
        $expected = if (Test-Path "D:\") { "D:\temp" } else { [IO.Path]::GetTempPath().TrimEnd('\') }
        Get-E2ETempRoot | Should -Be $expected
    }
}

Describe "Get-E2EItemName" {
    BeforeEach { $script:savedItem = $env:AMTE2E_ITEM; $env:AMTE2E_ITEM = $null }
    AfterEach { $env:AMTE2E_ITEM = $script:savedItem }

    It "prefers -Item" {
        $env:AMTE2E_ITEM = "111"
        Get-E2EItemName -Item "222" | Should -Be "222"
    }

    It "uses AMTE2E_ITEM next" {
        $env:AMTE2E_ITEM = "111"
        Get-E2EItemName | Should -Be "111"
    }

    It "reads .specify/items/current.json next" {
        $repo = Join-Path $TestDrive "repo"
        New-Item -ItemType Directory -Force (Join-Path $repo ".specify\items") | Out-Null
        '{ "number": 3418 }' | Set-Content (Join-Path $repo ".specify\items\current.json")
        Get-E2EItemName -RepoRoot $repo | Should -Be "3418"
    }

    It "falls back to no-item" {
        Get-E2EItemName -RepoRoot (Join-Path $TestDrive "empty") | Should -Be "no-item"
    }
}

Describe "Run folders" {
    BeforeEach {
        $script:savedRoot = $env:AMTE2E_TEMP_ROOT
        $env:AMTE2E_TEMP_ROOT = Join-Path $TestDrive ([Guid]::NewGuid().ToString("N").Substring(0, 6))
    }
    AfterEach { $env:AMTE2E_TEMP_ROOT = $script:savedRoot }

    It "creates root\item\run\cache owned by this process" {
        $run = New-E2ERunFolder -Item "9" -RunId "r1"
        $run.Cache | Should -Be (Join-Path $env:AMTE2E_TEMP_ROOT "9\r1\cache")
        Test-Path $run.Cache | Should -BeTrue
        $owners = @(Get-Content (Join-Path $run.RunFolder "owners.json") -Raw | ConvertFrom-Json)
        $owners[0].pid | Should -Be $PID
        Test-E2ERunOwnerAlive -RunFolder $run.RunFolder | Should -BeTrue
    }

    It "removes a folder of the same item whose owners have exited" {
        $dead = Join-Path $env:AMTE2E_TEMP_ROOT "9\killed"
        New-Item -ItemType Directory -Force (Join-Path $dead "cache") | Out-Null
        ConvertTo-Json -InputObject @([pscustomobject]@{ pid = $PID; start = "2000-01-01T00:00:00.0000000Z" }) | Set-Content (Join-Path $dead "owners.json")
        $run = New-E2ERunFolder -Item "9" -RunId "r2"
        $run.Swept | Should -Contain $dead
        Test-Path $dead | Should -BeFalse
    }

    It "keeps a folder with one live owner even when another has exited" {
        $live = Join-Path $env:AMTE2E_TEMP_ROOT "9\running"
        New-Item -ItemType Directory -Force $live | Out-Null
        ConvertTo-Json -InputObject @(
            [pscustomobject]@{ pid = 999999; start = "2000-01-01T00:00:00.0000000Z" },
            [pscustomobject]@{ pid = $PID; start = (Get-E2EProcessStart -ProcessId $PID) }) | Set-Content (Join-Path $live "owners.json")
        New-E2ERunFolder -Item "9" -RunId "r3" | Out-Null
        Test-Path $live | Should -BeTrue
    }

    It "never touches another item's folders" {
        $other = Join-Path $env:AMTE2E_TEMP_ROOT "10\killed"
        New-Item -ItemType Directory -Force $other | Out-Null
        ConvertTo-Json -InputObject @([pscustomobject]@{ pid = 999999; start = "2000-01-01T00:00:00.0000000Z" }) | Set-Content (Join-Path $other "owners.json")
        New-E2ERunFolder -Item "9" -RunId "r4" | Out-Null
        Test-Path $other | Should -BeTrue
    }

    It "leaves a folder with no owner record" {
        $bare = Join-Path $env:AMTE2E_TEMP_ROOT "9\bare"
        New-Item -ItemType Directory -Force $bare | Out-Null
        New-E2ERunFolder -Item "9" -RunId "r5" | Out-Null
        Test-Path $bare | Should -BeTrue
    }
}
