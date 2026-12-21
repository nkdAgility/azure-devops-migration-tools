# Loads the end-to-end scenario harness: the AzureDevOpsMigration.E2EScenarios module from
# https://github.com/nkdAgility/azure-devops-migration-e2e-scenarios, at the version pinned here.
#   . tools/Use-E2EScenarios.ps1           # then Get-E2EScenario, Invoke-E2EScenario, Initialize-E2EPool, ...
#
# To work on a scenario or the harness itself, clone that repo and set AMTE2E_SCENARIOS_PATH to the clone: the
# module is then loaded from it instead of the pinned package, so a change is run here before it is published back.
# Otherwise the pinned version is installed from GitHub Packages when it is missing. On a workstation that uses only
# the GitHub CLI's stored login (gh auth login), which needs read:packages; GITHUB_TOKEN and GH_TOKEN are ignored there,
# since a stray one would hide the login. In GitHub Actions (GITHUB_ACTIONS=true) it uses the workflow's GITHUB_TOKEN.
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
    $fix = "run 'gh auth refresh -h github.com -s read:packages' (or 'gh auth login -h github.com -s read:packages')"
    if ($env:GITHUB_ACTIONS -eq 'true') {
        $token = $env:GITHUB_TOKEN; $from = 'the workflow''s GITHUB_TOKEN'
        if (-not $token) { throw "$name $Version is not installed: pass the workflow's GITHUB_TOKEN (with packages: read) to this step" }
    } else {
        # The stored login only: gh reads GITHUB_TOKEN and GH_TOKEN before it, so both are hidden while it is asked.
        $hidden = @{ GITHUB_TOKEN = $env:GITHUB_TOKEN; GH_TOKEN = $env:GH_TOKEN }
        try { $env:GITHUB_TOKEN = $null; $env:GH_TOKEN = $null; $token = "$(gh auth token --hostname github.com 2>$null)".Trim() }
        finally { $env:GITHUB_TOKEN = $hidden.GITHUB_TOKEN; $env:GH_TOKEN = $hidden.GH_TOKEN }
        $from = 'your GitHub CLI login'
        if (-not $token) { throw "$name $Version is not installed, and the GitHub CLI is not signed in: $fix" }
    }
    $feed = 'https://nuget.pkg.github.com/nkdAgility/index.json'
    # The token goes to this repository's address, so an existing registration must point at the nkdAgility feed.
    $existing = Get-PSResourceRepository -Name nkdAgility-GitHub -ErrorAction SilentlyContinue
    if (-not $existing) { Register-PSResourceRepository -Name nkdAgility-GitHub -Uri $feed -Trusted }
    elseif ("$($existing.Uri)".TrimEnd('/') -ne $feed) { throw "the PowerShell repository nkdAgility-GitHub points to $($existing.Uri), not ${feed}: remove it (Unregister-PSResourceRepository nkdAgility-GitHub) and run again" }
    $cred = [pscredential]::new('token', (ConvertTo-SecureString $token -AsPlainText -Force))
    try { Install-PSResource $name -Version $Version -Repository nkdAgility-GitHub -Credential $cred -Scope CurrentUser -TrustRepository -Reinstall -ErrorAction Stop }
    catch {
        if ("$_" -match '401|403') { throw "$name $Version could not be installed: $from has no access to GitHub Packages. $(if ($env:GITHUB_ACTIONS -eq 'true') { 'Give the job packages: read, and the package access for this repository.' } else { $fix })" }
        throw
    }
    $have = Get-Module -ListAvailable $name | Where-Object { "$($_.Version)" -eq $Version } | Select-Object -First 1
    if (-not $have) { throw "$name $Version was installed but cannot be found on PSModulePath" }
}
Import-Module $have.Path -Force -Global
