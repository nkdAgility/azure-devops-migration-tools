<#
.SYNOPSIS
    Deletes one issue's e2e scratch projects, processes and Custom.amte2e<issue>* fields from the test organisations, or,
    with -All, every amte2e-* project and process and every Custom.amte2e* field. Reports leftovers.
.DESCRIPTION
    -Prefix amt<issue>- or amte2e-<issue>- removes that issue's projects and processes and its Custom.amte2e<issue>* fields.
    Any other -Prefix (for example amte2e-fields-) removes its projects and processes but no fields, because no field can be
    tied to it, and exits 1. A prefix that matches every e2e object is refused; use -All for that. -WhatIf lists what would
    be deleted and deletes nothing.

    Order matters: projects first (processes in use can't be deleted), then processes, then fields (fields in use by a process
    can't be deleted). Deleted projects go to the organisation's recycle bin; they are then destroyed so the processes they used
    can be deleted too.
.EXAMPLE
    ./tools/e2e/Remove-E2EObjects.ps1 -Prefix amte2e-3278- -WhatIf
.EXAMPLE
    ./tools/e2e/Remove-E2EObjects.ps1 -All
#>
[CmdletBinding(SupportsShouldProcess)]
param([string[]]$Organisations = @("nkdagility-adomt-source", "nkdagility-adomt-target"), [string]$Prefix, [switch]$All, [switch]$ClearPool)
$ErrorActionPreference = "Stop"
Import-Module (Join-Path $PSScriptRoot "E2EAzDo.psm1") -Force -WarningAction SilentlyContinue
Import-Module (Join-Path $PSScriptRoot "E2EProcess.psm1") -Force

if ($ClearPool) {
    if ($All -or $Prefix) { throw "Use -ClearPool on its own: it gives back every leased pool project and touches no process or field." }
    foreach ($org in $Organisations) {
        foreach ($h in @(Get-E2EPoolProject -Org $org -All | Where-Object Lease)) {
            if (-not $PSCmdlet.ShouldProcess("$org/$($h.Name)", "Release pool project (held by $($h.Lease.Token))")) { "would release $org/$($h.Name) -> $(Format-E2EPoolName $h.Slot) (held by $($h.Lease.Token), until $($h.Lease.Expires.ToString('o')))"; continue }
            "releasing $org/$($h.Name), held by $($h.Lease.Token)"
            try { $slot = Reset-E2EPoolProject -Name $h.Name -Org $org -Force; if (-not (Get-E2EPoolSlot "$slot")) { throw "the project was $slot when it was reset" }; "released $org/$($h.Name) -> $slot (cleared)" } catch { Assert-E2EAvailable $_; "NOT RELEASED $org/$($h.Name): $($_.Exception.Message)"; $failedRelease = $true }
        }
        # Lease records no project matches (unreadable text, or a project no longer in the pool) and lease teams left by
        # harness versions before #3393 cannot block a take, but are removed so the store and the projects stay clean.
        $pool = @(Get-E2EPoolProject -Org $org -All)
        foreach ($r in @(Get-E2EPoolLeaseRecords $org)) {
            $lease = ConvertFrom-E2EPoolLease $r.Text
            if ($lease -and ($pool.Id -contains $lease.Project)) { continue }
            if (-not $PSCmdlet.ShouldProcess("$org lease/$('{0:D2}' -f $r.Slot)", "Delete stray lease record")) { "would delete stray lease record $org lease/$('{0:D2}' -f $r.Slot)"; continue }
            if (Remove-E2EPoolLeaseRecord -Org $org -Slot $r.Slot -ObjectId $r.ObjectId) { "deleted stray lease record $org lease/$('{0:D2}' -f $r.Slot)" }
        }
        foreach ($p in $pool) {
            if (-not $PSCmdlet.ShouldProcess("$org/$($p.Name)", "Delete old lease team")) { continue }
            foreach ($t in @(Remove-E2EPoolLeaseTeam $p.Id $org)) { "deleted old lease team $t from $org/$($p.Name)" }
        }
        "pool in $($org): $(@(Get-E2EPoolProject -Org $org).Count) free"
    }
    if ($failedRelease) { exit 1 }
    exit 0
}
if (-not $All -and -not $Prefix) { throw "Give -Prefix amt<issue>- (or amte2e-<issue>-) to clean one issue, -All for every e2e object, or -ClearPool to give back every leased pool project." }
$fieldFilter = Get-E2EFieldFilter -Prefix $Prefix -All:$All
if ($All) { $Prefix = "amte2e-" }
Assert-E2EName $Prefix
$prefixItem = if ($Prefix -match '^amt(?:e2e-)?(\d+)-$') { $Matches[1] }
"field filter: " + $(if ($fieldFilter) { $fieldFilter } else { "none (prefix '$Prefix' owns no fields)" })

$verb = if ($WhatIfPreference) { "would delete" } else { "deleted" }
# The projects on a process: every project Azure DevOps lists on it, and every leased pool project whose process it is.
function Get-E2EProcessUsers($Process, [string]$Org) {
    if (-not $Process.typeId) { throw "Process $Org/$($Process.name) has no id, so who uses it cannot be read." }
    $on = @((Invoke-E2ERest "_apis/work/processes/$($Process.typeId)?`$expand=projects" -Org $Org).projects | ForEach-Object name)
    $leased = @(Get-E2EPoolProject -Org $Org -All | Where-Object Lease | Where-Object { (Get-E2EProjectProcessId $_.Id $Org) -eq $Process.typeId } | ForEach-Object Name)
    @($on + $leased | Where-Object { $_ } | Sort-Object -Unique)
}
function Get-ScopedFields([string]$Org) { if ($fieldFilter) { @(Get-E2EFields -Org $Org) | Where-Object { $_.referenceName -match $fieldFilter } } }
$leftovers = @()
foreach ($org in $Organisations) {
    Set-E2EOrg $org
    $keptProcesses = @()
    # Projects are never deleted (#3342): a deleted project counts toward the org's 1,000-project limit for about 28 days.
    # Pool projects leased under this prefix are given back (cleared, back on amte2e-agile, renamed amte2e-pool-NN), so
    # the processes they used can be deleted below. Any other project of the prefix is left and reported.
    # A lease a live run still holds is left alone (only -ClearPool overrides it): -All and a prefix only give back
    # projects whose run has expired or exited.
    # Pool projects keep their own names (#3366), so a project is the prefix's when its lease's label starts with it (or,
    # for a crashed run from before #3366, its old scenario name does).
    # A take that failed part-way leaves its lease on a project still named amte2e-pool-NN, so an issue's prefix also
    # matches a lease whose item is that issue (#3379).
    foreach ($h in @(Get-E2EPoolProject -Org $org -All | Where-Object { $_.Lease -and ($ClearPool -or $All -or $_.Name.StartsWith($Prefix) -or "$($_.Lease.Label)".StartsWith($Prefix) -or ($prefixItem -and $_.Lease.Item -eq $prefixItem)) })) {
        # A run stopped moments ago may still be exiting, so its lease reads Held. Its project is kept, and so is the
        # process it uses (deleting it would fail with VS1300700); the next clean-up or take gives it back (#3359).
        if (-not $ClearPool -and $h.State -eq "Held" -and $h.Lease.Machine -eq [Environment]::MachineName) {
            $keptProcesses += "$(Get-E2EProjectProcessId $h.Id $org)"
            "kept pool project $org/$($h.Name): its run (pid $($h.Lease.Pid)) is still running here; run the clean-up again once it has exited"; continue
        }
        if (-not $ClearPool -and $h.State -eq "Held") { "kept pool project $org/$($h.Name): held by a live run ($($h.Lease.Token)) until $($h.Lease.Expires.ToString('o'))"; continue }
        if (-not $PSCmdlet.ShouldProcess("$org/$($h.Name)", "Release pool project (held by $($h.Lease.Token))")) { "would release $org/$($h.Name) -> $(Format-E2EPoolName $h.Slot) (held by $($h.Lease.Token))"; continue }
        # -StaleOnly: the lease is checked again at the reset, so a run that claimed or renewed it since the listing keeps it.
        try {
            $slot = Reset-E2EPoolProject -Name $h.Name -Org $org -Force -StaleOnly
            if (Get-E2EPoolSlot "$slot") { "released $org/$($h.Name) -> $slot (cleared)" } else { "nothing to release for $org/$($h.Name): it was $slot" }
        }
        catch { Assert-E2EAvailable $_; if ($_.Exception.Message -like "*held by a live run*") { "kept pool project $($org)/$($h.Name): $($_.Exception.Message)" } else { $leftovers += "pool project $org/$($h.Name): $($_.Exception.Message)" } }
    }
    foreach ($p in @(Get-E2EProjects -Org $org -Prefix $Prefix | Where-Object { -not (Get-E2EPoolSlot $_.name) -and -not (Get-E2EPoolLease $_.id $org) })) {
        "kept project $org/$($p.name): not a pool project; projects are never deleted (adopt it with Initialize-E2EPool.ps1)"
    }
    # Destroy scratch projects waiting in the recycle bin so their processes are no longer referenced.
    try {
        $bin = (Invoke-E2ERest "_apis/projects?stateFilter=deleted&`$top=500" -Org $org).value | Where-Object { $_.name.StartsWith($Prefix) }
        foreach ($p in $bin) {
            if (-not $PSCmdlet.ShouldProcess("$org/$($p.name)", "Destroy recycled project")) { "$verb recycled project $org/$($p.name)"; continue }
            try { Wait-E2EOperation (Invoke-E2ERest "_apis/projects/$($p.id)?hardDelete=true" -Org $org -Method DELETE -ApiVersion "7.1-preview.4") | Out-Null; "destroyed recycled project $org/$($p.name)" }
            catch { Assert-E2EAvailable $_; $leftovers += "project $org/$($p.name): soft-deleted, in the recycle bin until Azure DevOps purges it ($(($_.ErrorDetails.Message | ConvertFrom-Json -ErrorAction SilentlyContinue).message))" }
        }
    } catch { Assert-E2EAvailable $_; "recycle bin not listed for $($org): $($_.Exception.Message)" }
    foreach ($pr in @(Get-E2EProcesses -Org $org -Prefix $Prefix | Where-Object { "$($_.typeId)" -notin $keptProcesses })) {
        if (-not $PSCmdlet.ShouldProcess("$org/$($pr.name)", "Delete process")) { "$verb process $org/$($pr.name)"; continue }
        # A process another run's pool project is on, or was on until its give-back, must stay (#3362): deleting it
        # leaves that project's work items with a type Azure DevOps cannot find (VS402805). It is deleted by a later
        # clean-up, so it is not a leftover.
        $users = @(Get-E2EProcessUsers $pr $org)
        if ($users.Count) { "kept process $org/$($pr.name): in use by $($users -join ', ')"; continue }
        # Projects deleted moments ago can still hold the process, so an "in use" answer is retried before it is
        # reported. Azure DevOps being unavailable stops the run, and the delete is never sent again.
        for ($try = 1; ; $try++) {
            try { Remove-E2EProcess $pr.name -Org $org; "deleted process $org/$($pr.name)"; break }
            catch {
                Assert-E2EAvailable $_
                $why = "$(($_.ErrorDetails.Message | ConvertFrom-Json -ErrorAction SilentlyContinue).message)"
                if ($try -ge 4 -or $why -notmatch "in use|being used|used by|project") { $leftovers += "process $org/$($pr.name): $(if ($why) { $why } else { $_.Exception.Message })"; break }
                Start-Sleep -Seconds 15
            }
        }
    }
    foreach ($f in @(Get-ScopedFields $org)) {
        if (-not $PSCmdlet.ShouldProcess("$org/$($f.referenceName)", "Delete field")) { "$verb field $org/$($f.referenceName)"; continue }
        try { Remove-E2EField $f.referenceName -Org $org; "deleted field $org/$($f.referenceName)" } catch { Assert-E2EAvailable $_; $leftovers += "field $org/$($f.referenceName): $(($_.ErrorDetails.Message | ConvertFrom-Json -ErrorAction SilentlyContinue).message)" }
    }
    if (-not $WhatIfPreference) {
        $remaining = @(Get-E2EProjects -Org $org -Prefix $Prefix | Where-Object { -not (Get-E2EPoolSlot $_.name) }).name + @(Get-E2EProcesses -Org $org -Prefix $Prefix).name + @(Get-ScopedFields $org).referenceName | Where-Object { $_ }
        "remaining in $($org): " + $(if ($remaining) { $remaining -join ", " } else { "none" })
    }
}
if ($leftovers) { "LEFTOVERS:"; $leftovers | ForEach-Object { "  $_" } }
if (-not $fieldFilter) { Write-Warning "Cannot map prefix '$Prefix' to a field filter; no fields were deleted."; exit 1 }
