# Loads the end-to-end scenario harness: the AzureDevOpsMigration.E2EScenarios module from
# https://github.com/nkdAgility/azure-devops-migration-e2e-scenarios, at the version pinned here.
#   . tools/Use-E2EScenarios.ps1          # then Get-E2EScenario, Invoke-E2EScenario, Initialize-E2EPool, ...
#
# To work on a scenario or the harness itself, clone that repo and set AMTE2E_SCENARIOS_PATH to the clone: the
# module is then loaded from it instead of the pinned package, so a change is run here before it is published back.
# Otherwise the pinned version is installed from GitHub Packages when it is missing, with the GitHub CLI's token
# (or GITHUB_TOKEN), which needs read:packages.
param([string]$Version = '0.1.0')
$ErrorActionPreference = 'Stop'
$name = 'AzureDevOpsMigration.E2EScenarios'

if ($env:AMTE2E_SCENARIOS_PATH) {
    $manifest = Join-Path $env:AMTE2E_SCENARIOS_PATH "src/$name/$name.psd1"
    if (-not (Test-Path $manifest)) { throw "AMTE2E_SCENARIOS_PATH ($env:AMTE2E_SCENARIOS_PATH) is not a clone of azure-devops-migration-e2e-scenarios: no $manifest" }
    Import-Module $manifest -Force -Global
    return
}

$have = Get-Module -ListAvailable $name | Where-Object { "$($_.Version)" -eq $Version } | Select-Object -First 1
if (-not $have) {
    $token = $env:GITHUB_TOKEN
    if (-not $token) { $token = (gh auth token 2>$null) }
    if (-not $token) { throw "$name $Version is not installed, and there is no GitHub token to install it: run 'gh auth login' (with read:packages) or set GITHUB_TOKEN" }
    $feed = 'https://nuget.pkg.github.com/nkdAgility/index.json'
    if (-not (Get-PSResourceRepository -Name nkdAgility-GitHub -ErrorAction SilentlyContinue)) {
        Register-PSResourceRepository -Name nkdAgility-GitHub -Uri $feed -Trusted
    }
    $cred = [pscredential]::new('token', (ConvertTo-SecureString $token -AsPlainText -Force))
    Install-PSResource $name -Version $Version -Repository nkdAgility-GitHub -Credential $cred -Scope CurrentUser -TrustRepository -Reinstall
    $have = Get-Module -ListAvailable $name | Where-Object { "$($_.Version)" -eq $Version } | Select-Object -First 1
    if (-not $have) { throw "$name $Version was installed but cannot be found on PSModulePath" }
}
Import-Module $have.Path -Force -Global
