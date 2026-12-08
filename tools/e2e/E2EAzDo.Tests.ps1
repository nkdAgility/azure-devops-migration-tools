# Pester 5+. Run: Invoke-Pester ./tools/e2e
# No test reaches Azure DevOps.
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot "E2EAzDo.psm1") -Force -WarningAction SilentlyContinue
}

Describe "Test-E2EAzureDevOpsUrl" {
    It "is true for an Azure DevOps Services organisation" {
        Test-E2EAzureDevOpsUrl "https://dev.azure.com/nkdagility-adomt-source/" | Should -BeTrue
        Test-E2EAzureDevOpsUrl "https://contoso.visualstudio.com/" | Should -BeTrue
    }

    It "is false for an on-premises collection, so the harness runs it as named (#3434)" {
        Test-E2EAzureDevOpsUrl "http://10.255.255.1:8080/tfs/DefaultCollection/" | Should -BeFalse
        Test-E2EAzureDevOpsUrl "https://tfs.contoso.local/tfs/DefaultCollection" | Should -BeFalse
    }

    It "is false for something that is not a URL" {
        Test-E2EAzureDevOpsUrl "" | Should -BeFalse
        Test-E2EAzureDevOpsUrl "not a url" | Should -BeFalse
    }
}

Describe "Invoke-MigrationE2E pool lookup" {
    It "looks up pool projects only for Azure DevOps Services endpoints" {
        $text = Get-Content (Join-Path $PSScriptRoot "Invoke-MigrationE2E.ps1") -Raw
        $skip = $text.IndexOf('Test-E2EAzureDevOpsUrl')
        $lookup = $text.IndexOf('Get-E2EProjectOrNull')
        $skip | Should -BeGreaterThan 0
        $skip | Should -BeLessThan $lookup
    }
}
