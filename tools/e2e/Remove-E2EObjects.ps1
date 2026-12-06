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
.EXAMPLE
    ./tools/e2e/Remove-E2EObjects.ps1 -OlderThanHours 36 -SkipFields
.NOTES
    -OlderThanHours <n> (#3389) is the sweep every proof runs before it creates anything. It touches only objects named
    amte2e-<item>-p<MMddHHmm>... whose run started at least <n> hours ago in any time zone (<n> + 26 hours by this
    machine's clock): it gives back pool projects whose lease names such a run (at most 3, under its own lease owner),
    deletes such -fresh projects by id unless their run still holds a pool lease, and destroys them where Azure DevOps
    allows, then deletes such processes by the type id whose users it checked. It stops after 50 deletes or 5 minutes and lists what it left.
    No proof runs that long, so a run that old is not running. Fields carry no run date, so it deletes none.
    -SkipFields leaves every Custom.amte2e* field alone and exits 0 when nothing failed (1 when something did).
#>
[CmdletBinding(SupportsShouldProcess)]
param([string[]]$Organisations = @("nkdagility-adomt-source", "nkdagility-adomt-target"), [string]$Prefix, [switch]$All, [switch]$ClearPool, [double]$OlderThanHours, [switch]$SkipFields)
$ErrorActionPreference = "Stop"
Import-Module (Join-Path $PSScriptRoot "E2EAzDo.psm1") -Force -WarningAction SilentlyContinue
Import-Module (Join-Path $PSScriptRoot "E2EProcess.psm1") -Force

# The projects on a process: every project Azure DevOps lists on it, and every leased pool project whose process it is.
# With -GoneAsFalse a process deleted since it was listed (its own read answers 404) returns $false; every other failure,
# the lease and project lookups' included, is thrown.
function Get-E2EProcessUsers($Process, [string]$Org, [switch]$GoneAsFalse) {
    if (-not $Process.typeId) { throw "Process $Org/$($Process.name) has no id, so who uses it cannot be read." }
    try { $read = Invoke-E2ERest "_apis/work/processes/$($Process.typeId)?`$expand=projects" -Org $Org }
    catch { if ($GoneAsFalse -and (Test-E2ENotFound $_)) { return $false }; throw }
    $on = @($read.projects | ForEach-Object name)
    $leased = @(Get-E2EPoolProject -Org $Org -All | Where-Object Lease | Where-Object { (Get-E2EProjectProcessId $_.Id $Org) -eq $Process.typeId } | ForEach-Object Name)
    @($on + $leased | Where-Object { $_ } | Sort-Object -Unique)
}
function Test-E2ENotFound($ErrorRecord) { $ErrorRecord.Exception.Response -and [int]$ErrorRecord.Exception.Response.StatusCode -eq 404 }
# Deletes one process; returns $null once it is gone, or why it is not. Projects deleted moments ago can still hold the
# process, so an "in use" answer is retried before it is reported. Azure DevOps being unavailable stops the run, and the
# delete is never sent again. -ById deletes the process whose users were checked (#3389); one already gone is removed.
function Remove-E2EScratchProcess($Process, [string]$Org, [switch]$ById) {
    for ($try = 1; ; $try++) {
        try { if ($ById) { Remove-E2EProcess $Process.name -Org $Org -Id $Process.typeId } else { Remove-E2EProcess $Process.name -Org $Org }; return $null }
        catch {
            Assert-E2EAvailable $_
            if ($ById -and (Test-E2ENotFound $_)) { return "" }
            $why = "$(($_.ErrorDetails.Message | ConvertFrom-Json -ErrorAction SilentlyContinue).message)"
            if ($try -ge 4 -or $why -notmatch "in use|being used|used by|project") { return $(if ($why) { $why } else { $_.Exception.Message }) }
            Start-Sleep -Seconds 15
        }
    }
}

if ($PSBoundParameters.ContainsKey('OlderThanHours')) {
    if ($All -or $Prefix -or $ClearPool) { throw "Use -OlderThanHours on its own (with -SkipFields): it picks objects by their run's date, not by a prefix." }
    if ($OlderThanHours -le 0) { throw "-OlderThanHours must be more than 0." }
    # The caps keep a proof's start short (FR-005); what is left is listed, and the next proof's sweep takes it.
    $script:deadline = (Get-Date).AddMinutes(5); $script:deletes = 0; $script:gaveBack = 0
    $left = @(); $leftovers = @()
    $budget = { $script:deletes -lt 50 -and (Get-Date) -lt $script:deadline }
    # Age of a dated name, as "old", or the reason it is kept; $null for a name with no run date (never touched).
    # -Least: the age is the least the run can have, whatever time zone made it.
    $ageOf = { param([string]$Name) $a = Get-E2EDatedRunAge $Name -Least; if ($null -eq $a) { $null } elseif ($a.TotalHours -ge $OlderThanHours) { "old" } else { "too young (its run started $([Math]::Round($a.TotalHours, 1)) hours ago)" } }
    # A -fresh project has no lease of its own, so its run is live while that run still holds a pool lease in any org:
    # the run prefixes (amte2e-<item>-p<run id>-) of every Held lease named proof-<item>-<run id>.
    $liveRuns = @(foreach ($o in $Organisations) {
        foreach ($h in @(Get-E2EPoolProject -Org $o -All | Where-Object { $_.Lease -and $_.State -eq 'Held' })) {
            if ("$($h.Lease.Run)" -match '^proof-(\d+)-(.+)$') { "amte2e-$($Matches[1])-p$($Matches[2])-" }
        }
    })
    # Leases the sweep takes over are its own, never the calling proof's: a give-back that fails part-way leaves its
    # lease out of the proof's own release (#3389).
    $savedOwner = $env:AMTE2E_POOL_OWNER
    $env:AMTE2E_POOL_OWNER = "${PID}:sweep-" + [Guid]::NewGuid().ToString("N").Substring(0, 12)
    try {
    foreach ($org in $Organisations) {
        Set-E2EOrg $org
        # Pool projects are only ever given back, never deleted. The take prefers free slots, so a dead run's leases are
        # given back here: those whose lease names a proof run that old (its run is proof-<item>-<run id>), 3 at most.
        foreach ($h in @(Get-E2EPoolProject -Org $org -All | Where-Object Lease)) {
            if ("$($h.Lease.Run)" -notmatch '^proof-(\d+)-(.+)$') { continue }
            $age = & $ageOf "amte2e-$($Matches[1])-p$($Matches[2])"
            if (-not $age) { continue }
            if ($age -ne "old") { "kept pool project $org/$($h.Name): $age"; continue }
            if ($script:gaveBack -ge 3 -or -not (& $budget)) { $left += "pool project $org/$($h.Name) (held by $($h.Lease.Run))"; continue }
            if (-not $PSCmdlet.ShouldProcess("$org/$($h.Name)", "Release pool project (held by $($h.Lease.Run))")) { "would give back pool project $org/$($h.Name) (held by $($h.Lease.Run))"; continue }
            $script:gaveBack++
            # -StaleOnly: a lease that is still live (renewed since) is kept.
            try { $slot = Reset-E2EPoolProject -Name $h.Name -Org $org -Force -StaleOnly; "gave back pool project $org/$($h.Name) -> $slot (held by $($h.Lease.Run))" }
            catch { Assert-E2EAvailable $_; if ($_.Exception.Message -like "*held by a live run*") { "kept pool project $org/$($h.Name): in use, $($_.Exception.Message)" } else { $leftovers += "could not remove pool project lease $org/$($h.Name): $($_.Exception.Message)" } }
        }
        # Only -fresh projects are deleted, by the id listed here and while they still have that name; every other project
        # (pool slots, the lease-store project, anything a person made) is protected.
        foreach ($p in @(Get-E2EProjectList -Org $org | Where-Object { $_.name })) {
            $age = & $ageOf $p.name
            if (-not $age) { continue }
            if ($p.name -notmatch '-fresh$' -or (Get-E2EPoolSlot $p.name) -or (Get-E2EPoolLease $p.id $org)) { "kept project $org/$($p.name): protected (only -fresh projects are deleted)"; continue }
            if ($age -ne "old") { "kept project $org/$($p.name): $age"; continue }
            $owner = $liveRuns | Where-Object { $p.name.StartsWith($_) } | Select-Object -First 1
            if ($owner) { "kept project $($org)/$($p.name): its run still holds a pool lease"; continue }
            if (-not (& $budget)) { $left += "project $org/$($p.name)"; continue }
            if (-not $PSCmdlet.ShouldProcess("$org/$($p.name)", "Delete fresh project")) { "would delete fresh project $org/$($p.name)"; continue }
            $script:deletes++
            try {
                $gone = -not (Remove-E2EDisposableProject $p.name -Org $org -Id $p.id)
                # Destroyed at once where Azure DevOps allows, so its process is free; otherwise its process stays in use.
                try { Wait-E2EOperation (Invoke-E2ERest "_apis/projects/$($p.id)?hardDelete=true" -Org $org -Method DELETE -ApiVersion "7.1-preview.4") | Out-Null }
                catch { Assert-E2EAvailable $_; if (-not (Test-E2ENotFound $_)) { "kept deleted project $org/$($p.name) in the recycle bin: Azure DevOps refused to destroy it ($(($_.ErrorDetails.Message | ConvertFrom-Json -ErrorAction SilentlyContinue).message))" } }
                "removed fresh project $org/$($p.name)$(if ($gone) { ' (already gone)' })"
            }
            catch { Assert-E2EAvailable $_; if (Test-E2ENotFound $_) { "removed fresh project $org/$($p.name) (already gone)" } else { $leftovers += "could not remove project $org/$($p.name): $($_.Exception.Message)" } }
        }
        # Azure DevOps Services refuses every hard delete (VS800076), so after the first refusal the org's other recycled
        # projects are not tried: a refusal deletes nothing, and counting each one would use up the 50 deletes before
        # any process is reached (#3389).
        $purgeRefused = $null
        foreach ($p in @(Get-E2EProjectList -Org $org -StateFilter deleted | Where-Object { $_.name })) {
            $age = & $ageOf $p.name
            if (-not $age) { continue }
            if ($age -ne "old") { "kept project $org/$($p.name): $age"; continue }
            if ($purgeRefused) { $purgeSkipped++; continue }
            if (-not (& $budget)) { $left += "recycled project $org/$($p.name)"; continue }
            if (-not $PSCmdlet.ShouldProcess("$org/$($p.name)", "Destroy recycled project")) { "would destroy recycled project $org/$($p.name)"; continue }
            $script:deletes++
            try { Wait-E2EOperation (Invoke-E2ERest "_apis/projects/$($p.id)?hardDelete=true" -Org $org -Method DELETE -ApiVersion "7.1-preview.4") | Out-Null; "removed recycled project $org/$($p.name)" }
            catch {
                Assert-E2EAvailable $_
                if (Test-E2ENotFound $_) { "removed recycled project $org/$($p.name) (already gone)" }
                else { $script:deletes--; $purgeRefused = "$(($_.ErrorDetails.Message | ConvertFrom-Json -ErrorAction SilentlyContinue).message)"; $purgeSkipped = 0; "kept recycled project $org/$($p.name): Azure DevOps refused to destroy it ($purgeRefused)" }
            }
        }
        if ($purgeRefused -and $purgeSkipped) { "kept $purgeSkipped more recycled project(s) in $($org): Azure DevOps refuses to destroy them; it purges them itself" }
        foreach ($pr in @(Get-E2EProcesses -Org $org)) {
            $age = & $ageOf $pr.name
            if (-not $age) { continue }
            if ($age -ne "old") { "kept process $org/$($pr.name): $age"; continue }
            if (-not (& $budget)) { $left += "process $org/$($pr.name)"; continue }
            # A process a project is still on stays (#3362); the type id checked here is the one deleted.
            # Another proof may have deleted it since the listing: that is already done, and the sweep goes on.
            $users = Get-E2EProcessUsers $pr $org -GoneAsFalse
            if ($users -is [bool]) { "removed process $org/$($pr.name) (already gone)"; continue }
            $users = @($users)
            if ($users.Count) { "kept process $org/$($pr.name): in use by $($users -join ', ')"; continue }
            if (-not $PSCmdlet.ShouldProcess("$org/$($pr.name)", "Delete process")) { "would delete process $org/$($pr.name)"; continue }
            $script:deletes++
            $why = Remove-E2EScratchProcess $pr $org -ById
            if ($null -eq $why) { "removed process $org/$($pr.name)" } elseif (-not $why) { "removed process $org/$($pr.name) (already gone)" } else { $leftovers += "could not remove process $org/$($pr.name): $why" }
        }
    }
    } finally { $env:AMTE2E_POOL_OWNER = $savedOwner }
    foreach ($l in $left) { "left for the next run: $l" }
    if ($leftovers) { "LEFTOVERS:"; $leftovers | ForEach-Object { "  $_" } }
    if (-not $SkipFields) { Write-Warning "-OlderThanHours deletes no fields: they carry no run date."; exit 1 }
    exit $(if ($leftovers) { 1 } else { 0 })
}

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
if ($SkipFields) { $fieldFilter = $null; "field filter: none (-SkipFields)" }
else { "field filter: " + $(if ($fieldFilter) { $fieldFilter } else { "none (prefix '$Prefix' owns no fields)" }) }

$verb = if ($WhatIfPreference) { "would delete" } else { "deleted" }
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
        $bin = @(Get-E2EProjectList -Org $org -StateFilter deleted) | Where-Object { $_.name.StartsWith($Prefix) }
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
        # With -SkipFields (a proof removing its own run's objects, #3389) the process checked above is deleted by its id.
        $why = Remove-E2EScratchProcess $pr $org -ById:$SkipFields
        if ($null -eq $why -or -not $why) { "deleted process $org/$($pr.name)" } else { $leftovers += "process $org/$($pr.name): $why" }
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
if ($SkipFields) { exit $(if ($leftovers) { 1 } else { 0 }) }
if (-not $fieldFilter) { Write-Warning "Cannot map prefix '$Prefix' to a field filter; no fields were deleted."; exit 1 }
