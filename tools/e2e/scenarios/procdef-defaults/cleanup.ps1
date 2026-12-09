# Deletes what procdef-defaults (#3454) created. Remove-E2EObjects.ps1 matches only amte2e names.
$ErrorActionPreference = "Stop"
Import-Module (Join-Path $PSScriptRoot "..\..\E2EAzDo.psm1") -Force
foreach ($org in "nkdagility-adomt-source", "nkdagility-adomt-target") {
    Set-E2EOrg $org
    # Seeded projects are pool projects held under these labels; releasing one moves it back to the base process.
    # Run this in the same session as seed.ps1, or with AMTE2E_POOL_OWNER set to the seed's owner.
    foreach ($project in "amt3454-src", "amt3454-tgt") { Remove-E2EProject $project $org }
    # A project is deleted asynchronously, and its process cannot be deleted until it is gone.
    foreach ($process in "amt3454-scratch", "amt3454-scratch2", "amt3454-scratch-tgt") {
        for ($try = 1; $try -le 20; $try++) {
            try { Remove-E2EProcess $process $org; break } catch { if ($try -eq 20) { throw }; Start-Sleep -Seconds 15 }
        }
    }
}
"cleaned procdef-defaults"
