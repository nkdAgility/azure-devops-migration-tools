# Opens or updates the item's pull request (open-pr.ps1), then waits until its checks pass (pr-check.ps1).
# Fails when a check fails or the wait runs out, so the run stops there.
param([Parameter(Mandatory)]$Id, [int]$WaitMinutes = 50, [int]$PollSeconds = 60, [string]$Root = '.')
$ErrorActionPreference = 'Stop'
$Id = "$Id".TrimStart('#')
Push-Location $Root
try {
    & pwsh -NoProfile -File (Join-Path $PSScriptRoot 'open-pr.ps1')
    if ($LASTEXITCODE -ne 0) { exit 1 }
    $until = (Get-Date).AddMinutes($WaitMinutes)
    while ($true) {
        $out = & pwsh -NoProfile -File (Join-Path $PSScriptRoot 'pr-check.ps1') -Id $Id 2>&1 | Out-String
        if ($LASTEXITCODE -eq 0) { "#$Id`: pull request open, checks passing"; exit 0 }
        if ($out -match '(?i)fail|changes requested|closed') { Write-Error "#$Id`: $($out.Trim())"; exit 1 }
        if ((Get-Date) -gt $until) { Write-Error "#$Id`: checks still running after $WaitMinutes minutes"; exit 1 }
        Start-Sleep $PollSeconds
    }
} finally { Pop-Location }
