#Requires -Version 7
<#
.SYNOPSIS
    The scratch project pool (#3342). Scenarios take a fixed pool project instead of creating one, and give it back
    instead of deleting it, because deleted projects count toward the org's 1,000-project limit for about 28 days.

.DESCRIPTION
    A free pool project is named amte2e-pool-NN and is on amte2e-agile. Taking one claims it by creating its lease in
    the lease store (#3393), which refuses a second lease for a slot, so exactly one taker wins, on any machine. The
    lease holds the claim (slot, project, machine, owner pid, run, item, label, expiry). The taker clears the
    project and switches it to the requested process; the project keeps its pool name, and the name the caller asked for
    is recorded as the lease's label (#3366: the tool's work item store can trail a rename by many minutes). Releasing
    clears it, switches it back and deletes the lease last. No project is ever created, deleted or renamed here,
    except that a crashed run's project from before #3366 is renamed back to its pool name on release.

    Every project name passes Assert-E2EName before it is touched, so migrationSource1/migrationTarget1 never are.
    Dot-sourced by E2EAzDo.psm1 (so it shares its session state, the token and the guard), whose Invoke-E2ERest, Assert-E2EName, Wait-E2EOperation and Get-E2EProcessId it uses.
#>
$script:PoolPrefix = "amte2e-pool-"
# The lease team of older harness versions (#3393): only cleared now, never created.
$script:LeaseTeam = "amte2e-pool-lease"
$script:LeaseHours = 2
$script:BaseProcess = "amte2e-agile"

# The lease store (#3393). Only the store file touches Azure DevOps for leases, so it can be swapped (for example for an
# Azure Blob lease) without changing the pool logic below. The reserved project holds the store and is never taken.
$script:LeaseStore = "GitRef"
. (Join-Path $PSScriptRoot "E2EPoolLeaseStore.$($script:LeaseStore).ps1")

# ---------------------------------------------------------------- owner and lease

# The owner is the proof (AMTE2E_POOL_OWNER = "<pid>:<run>"), so seeds run as child processes share its claims.
# Without it, this process makes a run id and sets the variable, so its own children share it too. Its own pid is
# the owner pid, so once it exits its leases read as Orphaned and a later clean-up on this machine can give them back.
function Get-E2EPoolOwner {
    if (-not $env:AMTE2E_POOL_OWNER) { $env:AMTE2E_POOL_OWNER = "${PID}:" + [Guid]::NewGuid().ToString("N").Substring(0, 12) }
    $ownerPid, $run = $env:AMTE2E_POOL_OWNER.Split(":", 2)
    [pscustomobject]@{ Machine = [Environment]::MachineName; Pid = $ownerPid; Run = $run; Token = "$([Environment]::MachineName)|$ownerPid|$run" }
}

# The label is the name the caller asked for (#3366): the project keeps its pool name, and the label is how the seed,
# the migration config and the assertions find it again.
function ConvertTo-E2EPoolLease([int]$Slot, [datetime]$Claimed, [datetime]$Expires, [string]$Item = "", [string]$Project = "", [string]$Label = "") {
    $o = Get-E2EPoolOwner
    "slot={0:D2};project={1};machine={2};pid={3};run={4};item={5};label={6};claimed={7};expires={8}" -f $Slot, $Project, $o.Machine, $o.Pid, $o.Run, $Item, $Label, $Claimed.ToUniversalTime().ToString("o"), $Expires.ToUniversalTime().ToString("o")
}

function ConvertFrom-E2EPoolLease([string]$Text) {
    if (-not $Text) { return $null }
    $h = @{}
    foreach ($kv in $Text.Split(";")) { $k, $v = $kv.Split("=", 2); if ($k) { $h[$k.Trim()] = "$v".Trim() } }
    # A value that does not parse makes the whole text unreadable ($null), never an error: one bad lease must not stop
    # the scan of the others. Get-E2EPoolLease then treats it as an unreadable lease.
    $slot = 0; $expires = [datetime]::MinValue; $claimed = [datetime]::UtcNow
    if (-not [int]::TryParse("$($h.slot)", [ref]$slot) -or $slot -le 0) { return $null }
    if (-not [datetime]::TryParse("$($h.expires)", $null, "RoundtripKind", [ref]$expires)) { return $null }
    if ($h.claimed -and -not [datetime]::TryParse("$($h.claimed)", $null, "RoundtripKind", [ref]$claimed)) { return $null }
    [pscustomobject]@{
        Slot = $slot; Project = $h.project; Machine = $h.machine; Pid = $h.pid; Run = $h.run; Item = $h.item; Label = $h.label
        Claimed = $claimed.ToUniversalTime()
        Expires = $expires.ToUniversalTime()
        Token = "$($h.machine)|$($h.pid)|$($h.run)"
    }
}

# Free, Held, Expired or Orphaned (this machine, owner pid set and no longer running).
function Get-E2EPoolLeaseState($Lease, [datetime]$Now = [datetime]::UtcNow) {
    if (-not $Lease) { return "Free" }
    # On this machine the owner's process is checked first: while it runs, its project is Held even past expiry (a long
    # migration may still be writing to it); once it has exited, the lease is Orphaned whatever its expiry.
    $ownerPid = 0
    if ($Lease.Machine -eq [Environment]::MachineName -and [int]::TryParse("$($Lease.Pid)", [ref]$ownerPid)) {
        if (Get-Process -Id $ownerPid -ErrorAction SilentlyContinue) { return "Held" } else { return "Orphaned" }
    }
    if ($Lease.Expires -lt $Now) { return "Expired" }
    "Held"
}

# The lease of a project, with the store record behind it (Record: Slot, ObjectId, Text) so every later write is a
# compare-and-swap on exactly what was read. -Records reuses one read of the store for a whole listing.
# A record whose text does not parse is matched by nothing, so it cannot block a project; -ClearPool removes it.
function Get-E2EPoolLease([string]$ProjectId, [string]$Org, $Records) {
    if ($null -eq $Records) { $Records = @(Get-E2EPoolLeaseRecords $Org) }
    foreach ($r in $Records) {
        $lease = ConvertFrom-E2EPoolLease $r.Text
        if ($lease -and $lease.Project -eq $ProjectId) { return ($lease | Add-Member -NotePropertyName Record -NotePropertyValue $r -PassThru -Force) }
    }
    $null
}

# The re-read before every destructive step: stop if this run no longer holds the project.
function Assert-E2EPoolLeaseHeld([string]$ProjectId, [string]$Org) {
    $l = Get-E2EPoolLease $ProjectId $Org
    if (-not $l -or $l.Token -ne (Get-E2EPoolOwner).Token) { throw "Lease lost on project $ProjectId in ${Org}: it is now held by $(if ($l) { $l.Token } else { 'nobody' })." }
    $l
}

# A renewal replaces the lease only if it is still the commit this run read, so a takeover in between makes it fail.
# It is still renewed only while at least $RenewMarginMinutes are left, so a run never extends a lease that a
# takeover may already be acting on.
$script:RenewMarginMinutes = 15
function Set-E2EPoolLease([string]$ProjectId, [string]$Org, [switch]$Renew) {
    $l = Assert-E2EPoolLeaseHeld $ProjectId $Org
    if ($l.Expires -lt [datetime]::UtcNow.AddMinutes($script:RenewMarginMinutes)) { throw "Lease lost on project $ProjectId in ${Org}: it expires at $($l.Expires.ToString('o')), less than $($script:RenewMarginMinutes) minutes away, so it is not renewed and another run may take it." }
    $text = ConvertTo-E2EPoolLease -Slot $l.Slot -Claimed $l.Claimed -Expires ([datetime]::UtcNow.AddHours($script:LeaseHours)) -Item $l.Item -Project $ProjectId -Label $l.Label
    if (-not (Set-E2EPoolLeaseRecord -Org $Org -Slot $l.Record.Slot -ObjectId $l.Record.ObjectId -Text $text)) { throw "Lease lost on project $ProjectId in ${Org}: the renewal did not hold (another run took the project)." }
    Assert-E2EPoolLeaseHeld $ProjectId $Org | Out-Null
}

# Creating the slot's lease record is the claim; the store refuses a second one, so exactly one taker wins.
# Returns $true when this run won it.
function New-E2EPoolLease([string]$ProjectId, [int]$Slot, [string]$Org, [string]$Label = "") {
    $now = [datetime]::UtcNow
    $text = ConvertTo-E2EPoolLease -Slot $Slot -Claimed $now -Expires $now.AddHours($script:LeaseHours) -Item "$env:AMTE2E_POOL_ITEM" -Project $ProjectId -Label $Label
    # Azure DevOps unavailable is thrown by the store: the claim may have been applied, so the take stops here, keeping
    # only this slot's lease, instead of claiming one slot after another (#3351).
    if (-not (New-E2EPoolLeaseRecord -Org $Org -Slot $Slot -Text $text)) { return $false }
    $l = Get-E2EPoolLease $ProjectId $Org
    if (-not $l) { throw "Claimed project $ProjectId in $Org, but its lease does not read back; release it with tools/e2e/Remove-E2EObjects.ps1 -ClearPool if it stays leased." }
    $l.Token -eq (Get-E2EPoolOwner).Token
}

# Deletes the lease only if it is still exactly the one that was read (the store compares the commit).
# The re-read must also still be stale (Expired or Orphaned), unless -EvenIfLive (the operator's -ClearPool).
function Remove-E2EPoolStaleLease([string]$ProjectId, $Lease, [string]$Org, [switch]$EvenIfLive) {
    $now = Get-E2EPoolLease $ProjectId $Org
    if (-not $now -or $now.Record.ObjectId -ne $Lease.Record.ObjectId) { return $false }
    if (-not $EvenIfLive -and (Get-E2EPoolLeaseState $now) -notin "Expired", "Orphaned") { return $false }
    Remove-E2EPoolLeaseRecord -Org $Org -Slot $now.Record.Slot -ObjectId $now.Record.ObjectId
}

function Remove-E2EPoolLease([string]$ProjectId, [string]$Org) {
    $l = Get-E2EPoolLease $ProjectId $Org
    if ($l -and $l.Token -eq (Get-E2EPoolOwner).Token) { Remove-E2EPoolLeaseRecord -Org $Org -Slot $l.Record.Slot -ObjectId $l.Record.ObjectId | Out-Null }
}

# Lease teams left by harness versions before #3393, for -ClearPool and the one-off clean-up.
function Remove-E2EPoolLeaseTeam([string]$ProjectId, [string]$Org) {
    $r = Invoke-E2ERest "_apis/projects/$ProjectId/teams?`$top=500" -Org $Org
    foreach ($t in @($r.value) | Where-Object { $_.name -eq $script:LeaseTeam }) { Invoke-E2ERest "_apis/projects/$ProjectId/teams/$($t.id)" -Org $Org -Method DELETE | Out-Null; $t.name }
}

# ---------------------------------------------------------------- listing

function Get-E2EPoolSlot([string]$Name) { if ($Name -match "^$([regex]::Escape($script:PoolPrefix))(\d{2})$") { [int]$Matches[1] } else { 0 } }
function Format-E2EPoolName([int]$Slot) { "{0}{1:D2}" -f $script:PoolPrefix, $Slot }

function Test-E2EGuardedName([string]$Name) { try { Assert-E2EName $Name; $true } catch { $false } }

function Get-E2EGuardedProjects([string]$Org) {
    @(Get-E2EProjectList -Org $Org) | Where-Object { Test-E2EGuardedName $_.name }
}

# Pool projects with their lease and state. Free pool projects are found by name; leased ones carry the seed's name,
# so -All and -Owner read the lease of every guarded project. -Owner keeps those held by that run.
function Get-E2EPoolProject {
    param([Parameter(Mandatory)][string]$Org, [string]$Owner, [switch]$All)
    # The reserved project holds the lease store (#3393): it is never listed, so it is never taken or cleared.
    $projects = @(Get-E2EGuardedProjects $Org | Where-Object { $_.name -ne $script:LeaseStoreProject })
    if (-not $All -and -not $Owner) { $projects = @($projects | Where-Object { Get-E2EPoolSlot $_.name }) }
    $records = @(Get-E2EPoolLeaseRecords $Org)
    foreach ($p in $projects) {
        $lease = Get-E2EPoolLease $p.id $Org $records
        $slot = if ($lease -and $lease.Slot) { $lease.Slot } else { Get-E2EPoolSlot $p.name }
        if (-not $slot) { continue }
        if ($Owner -and (-not $lease -or $lease.Run -ne $Owner)) { continue }
        [pscustomobject]@{ Org = $Org; Id = $p.id; Name = $p.name; Slot = $slot; Lease = $lease; State = Get-E2EPoolLeaseState $lease; LastUpdate = $p.lastUpdateTime }
    }
}

# What a run stopped by an outage prints about the pool projects it keeps leased (#3369): one line per project, or,
# where they cannot be listed (Azure DevOps is down, after all), a line saying so. The -Prefix hint closes it either
# way. It never throws, so it cannot hide the outage line that follows it.
function Get-E2EPoolKeptReport([string[]]$Orgs, [string]$Owner, [string]$Item) {
    "Azure DevOps unavailable: pool projects kept leased:"
    foreach ($org in $Orgs) {
        try {
            $held = @(Get-E2EPoolProject -Org $org -Owner $Owner)
            if (-not $held.Count) { "  $org`: none" }
            foreach ($h in $held) { "  $org/$($h.Name) (pool slot $(Format-E2EPoolName $h.Slot))" }
        }
        catch { "  $org`: could not list them ($($_.Exception.Message))" }
    }
    "give them back later with tools/e2e/Remove-E2EObjects.ps1 -Prefix amte2e-$Item-"
}

# ---------------------------------------------------------------- clearing

function Get-E2EList([string]$Path, [string]$Org, [string]$HostName = "dev.azure.com", [string]$ApiVersion = "7.1") {
    @((Invoke-E2ERest $Path -Org $Org -Host_ $HostName -ApiVersion $ApiVersion).value) | Where-Object { $null -ne $_ }
}

function Get-E2EQueryItems([string]$ProjectId, [string]$Org) {
    foreach ($r in Get-E2EList "$ProjectId/_apis/wit/queries?`$depth=1" $Org) { foreach ($c in @($r.children)) { if ($c) { $c } } }
}

function Get-E2EChildNodes([string]$ProjectId, [string]$Group, [string]$Org) {
    $root = Invoke-E2ERest "$ProjectId/_apis/wit/classificationnodes/$Group`?`$depth=1" -Org $Org
    [pscustomobject]@{ Root = $root; Children = @($root.children | Where-Object { $_ }) }
}

function Get-E2EDashboards([string]$ProjectId, [string]$Org) {
    foreach ($t in Get-E2EList "_apis/projects/$ProjectId/teams?`$top=500" $Org) {
        foreach ($d in Get-E2EList "$ProjectId/$($t.id)/_apis/dashboard/dashboards" $Org -ApiVersion "7.1-preview.3") { $d | Add-Member -NotePropertyName TeamId -NotePropertyValue $t.id -PassThru -Force }
    }
}

function Get-E2EDashboardWidgets([string]$ProjectId, $Dashboard, [string]$Org) {
    @((Invoke-E2ERest "$ProjectId/$($Dashboard.TeamId)/_apis/dashboard/dashboards/$($Dashboard.id)" -Org $Org -ApiVersion "7.1-preview.3").widgets) | Where-Object { $null -ne $_ }
}

# Work items in the project, leftovers left out (FR-004b).
function Get-E2EProjectWorkItemIds([string]$ProjectId, [string]$Org) {
    @((Invoke-E2ERest "$ProjectId/_apis/wit/wiql?`$top=5000" -Org $Org -Method POST -Body @{ query = "SELECT [System.Id] FROM WorkItems WHERE [System.TeamProject] = @project AND $(Get-E2EPoolLeftoverFilter)" }).workItems | ForEach-Object id)
}

# Leftovers that are not as FR-004b allows: a leftover with a link or outside pool-leftovers, or any other item in it.
function Get-E2EPoolLeftoverProblems([string]$ProjectId, [string]$ProjectName, [string]$Org) {
    $area = "$ProjectName\$($script:LeftoverArea)"
    $ids = @((Invoke-E2ERest "$ProjectId/_apis/wit/wiql" -Org $Org -Method POST -Body @{ query = "SELECT [System.Id] FROM WorkItems WHERE [System.TeamProject] = @project AND NOT ($(Get-E2EPoolLeftoverFilter))" }).workItems | ForEach-Object id)
    foreach ($id in $ids) {
        $w = Invoke-E2ERest "_apis/wit/workitems/$id`?`$expand=relations" -Org $Org
        if ($w.fields.'System.AreaPath' -ne $area -or @($w.relations | Where-Object { $_ }).Count) { "leftover $id" }
    }
    if ((Get-E2EChildNodes $ProjectId Areas $Org).Children | Where-Object name -eq $script:LeftoverArea) {
        @((Invoke-E2ERest "$ProjectId/_apis/wit/wiql" -Org $Org -Method POST -Body @{ query = "SELECT [System.Id] FROM WorkItems WHERE [System.TeamProject] = @project AND [System.AreaPath] UNDER '$area' AND $(Get-E2EPoolLeftoverFilter)" }).workItems | ForEach-Object { "item $($_.id) in $($script:LeftoverArea)" })
    }
}

# A count per surface, read by REST and independent of Clear-E2EPoolProject's own list. -1 means it could not be read.
# A cleared project is 0 everywhere: one repo with no refs, the default team, the lease team and default dashboards
# are what a fresh project has, so they are not counted.
# -Why, when given, gets the reason behind a repo count of -1 (#3369): which repo could not be read and the error, so a
# deleted repo that Azure DevOps still lists reads as that, not as a bare -1.
function Get-E2EPoolInventory([string]$ProjectId, [string]$Org, [hashtable]$Why = @{}) {
    $p = Invoke-E2ERest "_apis/projects/$ProjectId" -Org $Org
    # -1 is "could not be read" for one surface; Azure DevOps being unavailable is not that, so it stops the check.
    $count = { param($s) try { @(& $s).Count } catch { if ($_.Exception -is [E2EUnavailableException]) { throw $_.Exception }; -1 } }
    # Azure DevOps gives its reason (TF401019 and the like) in the body's JSON message; the exception holds only the status.
    $reason = { param($er) $m = try { ($er.ErrorDetails.Message | ConvertFrom-Json).message } catch { $null }; if ($m) { $m } else { $er.Exception.Message } }
    $repos = try { @(Get-E2EList "$ProjectId/_apis/git/repositories" $Org) } catch { if ($_.Exception -is [E2EUnavailableException]) { throw $_.Exception }; $Why.reposNotOne = "the repo listing could not be read: $(& $reason $_)"; $null }
    $refs = -1
    if ($null -ne $repos -and $repos.Count -eq 1) {
        $r = $repos[0]
        $refs = try { @(Get-E2EList "$ProjectId/_apis/git/repositories/$($r.id)/refs" $Org).Count }
        catch { if ($_.Exception -is [E2EUnavailableException]) { throw $_.Exception }; $Why.repoRefs = "repo $($r.name) ($($r.id)) could not be read: $(& $reason $_)"; -1 }
    }
    elseif ($null -ne $repos) { $Why.repoRefs = "the listing holds $($repos.Count) repos$(if ($repos.Count) { ': ' + (($repos | ForEach-Object { "$($_.name) ($($_.id))" }) -join ', ') })" }
    [ordered]@{
        workItems          = & $count { Get-E2EProjectWorkItemIds $ProjectId $Org }
        recycleBin         = & $count { Get-E2EList "$ProjectId/_apis/wit/recyclebin" $Org }
        extraTeams         = & $count { Get-E2EList "_apis/projects/$ProjectId/teams?`$top=500" $Org | Where-Object { $_.id -ne $p.defaultTeam.id } }
        areaNodes          = & $count { (Get-E2EChildNodes $ProjectId Areas $Org).Children | Where-Object name -ne $script:LeftoverArea }
        leftoverProblems   = & $count { Get-E2EPoolLeftoverProblems $ProjectId $p.name $Org }
        iterationNodes     = & $count { (Get-E2EChildNodes $ProjectId Iterations $Org).Children }
        queries            = & $count { Get-E2EQueryItems $ProjectId $Org }
        tags               = & $count { Get-E2EList "$ProjectId/_apis/wit/tags" $Org }
        reposNotOne        = if ($null -eq $repos) { -1 } else { [Math]::Abs($repos.Count - 1) }
        repoRefs           = $refs
        repoRecycleBin     = & $count { Get-E2EList "$ProjectId/_apis/git/recycleBin/repositories" $Org }
        buildDefinitions   = & $count { Get-E2EList "$ProjectId/_apis/build/definitions" $Org }
        releaseDefinitions = & $count { Get-E2EList "$ProjectId/_apis/release/definitions" $Org -HostName "vsrm.dev.azure.com" }
        variableGroups     = & $count { Get-E2EList "$ProjectId/_apis/distributedtask/variablegroups" $Org }
        serviceEndpoints   = & $count { Get-E2EList "$ProjectId/_apis/serviceendpoint/endpoints" $Org }
        environments       = & $count { Get-E2EList "$ProjectId/_apis/distributedtask/environments" $Org }
        wikis              = & $count { Get-E2EList "$ProjectId/_apis/wiki/wikis" $Org }
        testPlans          = & $count { Get-E2EList "$ProjectId/_apis/testplan/plans" $Org }
        testRuns           = & $count { Get-E2EList "$ProjectId/_apis/test/runs" $Org }
        extraDashboards    = & $count { Get-E2EDashboards $ProjectId $Org | Where-Object { $_.name -notlike "*Overview" } }
        # A fresh project's Overview dashboards have no widgets.
        overviewWidgets    = & $count { foreach ($d in @(Get-E2EDashboards $ProjectId $Org | Where-Object { $_.name -like "*Overview" })) { Get-E2EDashboardWidgets $ProjectId $d $Org } }
    }
}

# Returns nothing when the project is cleared, otherwise one "surface=count" per difference.
function Test-E2EPoolClear([string]$ProjectId, [string]$Org) {
    $why = @{}
    $inv = Get-E2EPoolInventory $ProjectId $Org -Why $why
    foreach ($k in $inv.Keys) { if ($inv[$k] -ne 0) { "$k=$($inv[$k])$(if ($why[$k]) { " ($($why[$k]))" })" } }
}

# How long a clear waits for Azure DevOps to stop listing the repos it deleted (#3369). Measured lags were up to 6s,
# and the #3326 runs outlasted 60s; the wait polls by id and fails loudly past the bound, keeping the lease.
$script:RepoSettleSeconds = 300
$script:RepoSettlePollSeconds = 5
# The listing can show only the new repo once and then the deleted one again (seen live in #3369's proof run 10), so
# it counts as settled only after this many such reads in a row.
$script:RepoSettleReads = 3

# Waits until the project's repo listing is exactly the repo $NewId, $RepoSettleReads reads in a row. Throws naming
# every other repo still listed (the stale repos) and the seconds waited; an empty listing or one without the new repo
# is never taken as done.
function Wait-E2EPoolRepoSettled([string]$ProjectId, [string]$NewId, [string]$Org) {
    $tries = [Math]::Max(1, [int][Math]::Ceiling($script:RepoSettleSeconds / $script:RepoSettlePollSeconds))
    $good = 0
    for ($i = 0; ; $i++) {
        $listed = @(Get-E2EList "$ProjectId/_apis/git/repositories" $Org)
        if ($listed.Count -eq 1 -and $listed[0].id -eq $NewId) { $good++; if ($good -ge $script:RepoSettleReads) { return } } else { $good = 0 }
        if ($i -ge $tries) { break }
        Wait-E2E -Seconds $script:RepoSettlePollSeconds -Kind Other
    }
    $waited = $tries * $script:RepoSettlePollSeconds
    $stale = @($listed | Where-Object { $_.id -ne $NewId } | ForEach-Object { "$($_.name) ($($_.id))" })
    $what = if ($stale.Count) { "still lists the deleted, stale repo $($stale -join ', ')" }
        elseif ($listed.Count) { "did not list only the new repo $NewId for $script:RepoSettleReads reads in a row (it did $good times at the end)" }
        else { "lists no repo" }
    if ($stale.Count -and -not ($listed | Where-Object { $_.id -eq $NewId })) { $what += "; new repo $NewId is not listed" }
    elseif (-not $listed.Count) { $what += "; new repo $NewId is not listed" }
    throw "Azure DevOps $what in $Org project $ProjectId after ${waited}s; the clear stops and the lease is kept."
}

function Invoke-E2EStep([scriptblock]$Step, [string]$What, [System.Collections.Generic.List[string]]$Errors) {
    try { & $Step | Out-Null }
    catch {
        # Azure DevOps being unavailable is not one step's failure: stop the whole clear, keeping the lease.
        if ($_.Exception -is [E2EUnavailableException]) { throw $_.Exception }
        $msg = try { ($_.ErrorDetails.Message | ConvertFrom-Json).message } catch { $null }
        $Errors.Add("${What}: $(if ($msg) { $msg } else { $_.Exception.Message })")
    }
}

# Test Cases are refused by the work item delete (400); the test case endpoint deletes them permanently. Shared Steps
# and Shared Parameters have no delete in any REST API (only the web portal can delete them), so they are kept as
# leftovers (spec FR-004, Martin 2026-11-24 "Tolerate leftovers"): retitled, moved to the area pool-leftovers, every
# link removed. Every harness query leaves them out (Get-E2EPoolLeftoverFilter). Everything else is destroyed.
$script:LeftoverTypes = @("Shared Steps", "Shared Parameter")
$script:LeftoverTitle = "amte2e-pool leftover"
$script:LeftoverArea = "pool-leftovers"

# The WIQL clause that leaves leftovers out of a query.
function Get-E2EPoolLeftoverFilter { "NOT ([System.Title] = '$($script:LeftoverTitle)' AND [System.WorkItemType] IN ('$($script:LeftoverTypes -join "','")'))" }

function Set-E2EPoolLeftover([string]$ProjectId, [string]$ProjectName, [int]$Id, [string]$Org) {
    $areas = Get-E2EChildNodes $ProjectId Areas $Org
    if (-not ($areas.Children | Where-Object name -eq $script:LeftoverArea)) {
        Invoke-E2ERest "$ProjectId/_apis/wit/classificationnodes/Areas" -Org $Org -Method POST -Body @{ name = $script:LeftoverArea } | Out-Null
    }
    $full = Invoke-E2ERest "_apis/wit/workitems/$Id`?`$expand=relations" -Org $Org
    $area = "$ProjectName\$($script:LeftoverArea)"
    $rels = @($full.relations | Where-Object { $_ })
    if ($full.fields.'System.Title' -eq $script:LeftoverTitle -and $full.fields.'System.AreaPath' -eq $area -and -not $rels.Count) { return }
    $ops = @(@{ op = "add"; path = "/fields/System.Title"; value = $script:LeftoverTitle }, @{ op = "add"; path = "/fields/System.AreaPath"; value = $area })
    for ($i = $rels.Count - 1; $i -ge 0; $i--) { $ops += @{ op = "remove"; path = "/relations/$i" } }
    Invoke-E2ERest "_apis/wit/workitems/$Id`?bypassRules=true&suppressNotifications=true" -Org $Org -Method PATCH -Body (ConvertTo-Json @($ops) -Depth 10) -ContentType "application/json-patch+json" | Out-Null
}

function Remove-E2EPoolWorkItem([string]$ProjectId, [string]$ProjectName, $Item, [string]$Org) {
    $type = $Item.fields.'System.WorkItemType'
    if ($type -eq "Test Case") { Invoke-E2ERest "$ProjectId/_apis/test/testcases/$($Item.id)" -Org $Org -Method DELETE | Out-Null }
    elseif ($type -in $script:LeftoverTypes) { Set-E2EPoolLeftover $ProjectId $ProjectName $Item.id $Org }
    else { Invoke-E2ERest "_apis/wit/workitems/$($Item.id)?destroy=true" -Org $Org -Method DELETE | Out-Null }
}

# Clears what scenarios create (research R3), in an order where nothing still refers to what is removed.
function Clear-E2EPoolProject([string]$ProjectId, [string]$Org) {
    Assert-E2EPoolLeaseHeld $ProjectId $Org | Out-Null
    $p = Invoke-E2ERest "_apis/projects/$ProjectId" -Org $Org
    Assert-E2EName $p.name
    $e = [System.Collections.Generic.List[string]]::new()
    $pr = $ProjectId

    foreach ($x in Get-E2EList "$pr/_apis/testplan/plans" $Org) { Invoke-E2EStep { Invoke-E2ERest "$pr/_apis/testplan/plans/$($x.id)" -Org $Org -Method DELETE } "test plan $($x.id)" $e }
    foreach ($x in Get-E2EList "$pr/_apis/test/runs" $Org) { Invoke-E2EStep { Invoke-E2ERest "$pr/_apis/test/runs/$($x.id)" -Org $Org -Method DELETE } "test run $($x.id)" $e }

    # Work items: destroy=true deletes and purges in one call. The query returns at most 5,000 here, so loop.
    for ($round = 0; $round -lt 50; $round++) {
        $ids = @(Get-E2EProjectWorkItemIds $pr $Org)
        if (-not $ids.Count) { break }
        $before = $e.Count
        for ($i = 0; $i -lt $ids.Count; $i += 200) {
            $batch = $ids[$i..([Math]::Min($i + 199, $ids.Count - 1))]
            $read = "_apis/wit/workitems?ids=$($batch -join ',')&fields=System.Id,System.WorkItemType"
            $items = try { @((Invoke-E2ERest $read -Org $Org).value) } catch { if ($_.Exception -is [E2EUnavailableException]) { throw $_.Exception }; throw "Reading work items to clear failed ($read): $($_.ErrorDetails.Message)" }
            foreach ($wi in $items) {
                Invoke-E2EStep { Remove-E2EPoolWorkItem $pr $p.name $wi $Org } "$($wi.fields.'System.WorkItemType') $($wi.id)" $e
            }
        }
        if ($e.Count -gt $before) { break }
    }
    # A migration copies a leftover's title, so a copy is left out of the rounds above but is not yet where a
    # leftover belongs; make every leftover-titled item an allowed leftover (#3359).
    $leftovers = @((Invoke-E2ERest "$pr/_apis/wit/wiql" -Org $Org -Method POST -Body @{ query = "SELECT [System.Id] FROM WorkItems WHERE [System.TeamProject] = @project AND NOT ($(Get-E2EPoolLeftoverFilter))" }).workItems | ForEach-Object id)
    foreach ($id in $leftovers) { Invoke-E2EStep { Set-E2EPoolLeftover $pr $p.name $id $Org } "leftover $id" $e }
    foreach ($x in Get-E2EList "$pr/_apis/wit/recyclebin" $Org) { Invoke-E2EStep { Invoke-E2ERest "$pr/_apis/wit/recyclebin/$($x.id)" -Org $Org -Method DELETE } "recycled work item $($x.id)" $e }

    foreach ($x in Get-E2EList "$pr/_apis/release/definitions" $Org -HostName "vsrm.dev.azure.com") { Invoke-E2EStep { Invoke-E2ERest "$pr/_apis/release/definitions/$($x.id)?forceDelete=true" -Org $Org -Host_ "vsrm.dev.azure.com" -Method DELETE } "release definition $($x.name)" $e }
    foreach ($x in Get-E2EList "$pr/_apis/build/definitions" $Org) { Invoke-E2EStep { Invoke-E2ERest "$pr/_apis/build/definitions/$($x.id)" -Org $Org -Method DELETE } "build definition $($x.name)" $e }
    foreach ($x in Get-E2EList "$pr/_apis/distributedtask/variablegroups" $Org) { Invoke-E2EStep { Invoke-E2ERest "_apis/distributedtask/variablegroups/$($x.id)?projectIds=$pr" -Org $Org -Method DELETE } "variable group $($x.name)" $e }
    foreach ($x in Get-E2EList "$pr/_apis/serviceendpoint/endpoints" $Org) { Invoke-E2EStep { Invoke-E2ERest "_apis/serviceendpoint/endpoints/$($x.id)?projectIds=$pr" -Org $Org -Method DELETE } "service connection $($x.name)" $e }
    foreach ($x in Get-E2EList "$pr/_apis/distributedtask/environments" $Org) { Invoke-E2EStep { Invoke-E2ERest "$pr/_apis/distributedtask/environments/$($x.id)" -Org $Org -Method DELETE } "environment $($x.name)" $e }
    foreach ($x in Get-E2EList "$pr/_apis/wiki/wikis" $Org) { Invoke-E2EStep { Invoke-E2ERest "$pr/_apis/wiki/wikis/$($x.id)" -Org $Org -Method DELETE } "wiki $($x.name)" $e }
    foreach ($x in @(Get-E2EDashboards $pr $Org | Where-Object { $_.name -notlike "*Overview" })) { Invoke-E2EStep { Invoke-E2ERest "$pr/$($x.TeamId)/_apis/dashboard/dashboards/$($x.id)" -Org $Org -Method DELETE -ApiVersion "7.1-preview.3" } "dashboard $($x.name)" $e }
    # The Overview dashboards stay, as in a fresh project, but empty of widgets.
    foreach ($x in @(Get-E2EDashboards $pr $Org | Where-Object { $_.name -like "*Overview" })) {
        foreach ($w in @(Get-E2EDashboardWidgets $pr $x $Org)) { Invoke-E2EStep { Invoke-E2ERest "$pr/$($x.TeamId)/_apis/dashboard/dashboards/$($x.id)/widgets/$($w.id)" -Org $Org -Method DELETE -ApiVersion "7.1-preview.2" } "widget $($w.name) on $($x.name)" $e }
    }

    foreach ($x in @(Get-E2EQueryItems $pr $Org)) { Invoke-E2EStep { Invoke-E2ERest "$pr/_apis/wit/queries/$($x.id)" -Org $Org -Method DELETE } "query $($x.path)" $e }
    foreach ($x in @(Get-E2EList "_apis/projects/$pr/teams?`$top=500" $Org | Where-Object { $_.id -ne $p.defaultTeam.id })) {
        Invoke-E2EStep { Invoke-E2ERest "_apis/projects/$pr/teams/$($x.id)" -Org $Org -Method DELETE } "team $($x.name)" $e
    }
    foreach ($g in "Areas", "Iterations") {
        $n = Get-E2EChildNodes $pr $g $Org
        foreach ($x in @($n.Children | Where-Object { $g -ne "Areas" -or $_.name -ne $script:LeftoverArea })) { Invoke-E2EStep { Invoke-E2ERest "$pr/_apis/wit/classificationnodes/$g/$([Uri]::EscapeDataString($x.name))?`$reclassifyId=$($n.Root.id)" -Org $Org -Method DELETE } "$g node $($x.name)" $e }
    }
    foreach ($x in Get-E2EList "$pr/_apis/wit/tags" $Org) { Invoke-E2EStep { Invoke-E2ERest "$pr/_apis/wit/tags/$($x.id)" -Org $Org -Method DELETE } "tag $($x.name)" $e }

    # Repos: one new empty repo replaces them all (refs and pull requests go with the old ones). A project must keep a
    # repo, so the new one is made first; it takes the project's name in Rename-E2EPoolProject.
    $old = @(Get-E2EList "$pr/_apis/git/repositories" $Org)
    $keep = if ($old.Count -eq 1 -and -not $old[0].defaultBranch -and -not @(Get-E2EList "$pr/_apis/git/repositories/$($old[0].id)/refs" $Org).Count) { $old[0] }
    if (-not $keep) {
        $new = Invoke-E2ERest "$pr/_apis/git/repositories" -Org $Org -Method POST -Body @{ name = "amte2e-pool-new-$([Guid]::NewGuid().ToString('N').Substring(0, 6))"; project = @{ id = $pr } }
        if (-not $new.id) { throw "Creating the replacement repo in $Org/$($p.name) returned no repo id." }
        $before = $e.Count
        foreach ($x in $old) { Invoke-E2EStep { Invoke-E2ERest "$pr/_apis/git/repositories/$($x.id)" -Org $Org -Method DELETE } "repo $($x.name)" $e }
        # A deleted repo can stay in the listing for a while (#3369); wait, by id, until only the new one is there.
        if ($e.Count -eq $before) { Wait-E2EPoolRepoSettled $pr $new.id $Org }
    }
    # The project is never renamed (#3366), so the one repo takes the project's name here; seeds find it by that name.
    $repos = @(Get-E2EList "$pr/_apis/git/repositories" $Org)
    if ($repos.Count -eq 1 -and $repos[0].name -ne $p.name) {
        Invoke-E2EStep { Invoke-E2ERest "$pr/_apis/git/repositories/$($repos[0].id)" -Org $Org -Method PATCH -Body @{ name = $p.name } } "repo rename $($repos[0].name)" $e
    }
    foreach ($x in Get-E2EList "$pr/_apis/git/recycleBin/repositories" $Org) { Invoke-E2EStep { Invoke-E2ERest "$pr/_apis/git/recycleBin/repositories/$($x.id)" -Org $Org -Method DELETE } "recycled repo $($x.name)" $e }

    if ($e.Count) { throw "Could not clear $Org/$($p.name):`n  " + ($e -join "`n  ") }
    $left = @(Test-E2EPoolClear $pr $Org)
    if ($left.Count) { throw "Clearing $Org/$($p.name) left: $($left -join ', ')" }
}

# ---------------------------------------------------------------- process and name

function Get-E2EProjectProcessId([string]$ProjectId, [string]$Org) {
    (Invoke-E2ERest "_apis/projects/$ProjectId/properties?keys=System.ProcessTemplateType" -Org $Org -ApiVersion "7.1-preview.1").value.value
}

# Each attempt waits up to 2 minutes (40 polls of 3 s) for the switch.
$script:ProcessSwitchAttempts = 3
$script:ProcessSwitchPolls = 40

function Switch-E2EPoolProcess([string]$ProjectId, [string]$Process, [string]$Org) {
    $typeId = Get-E2EProcessId $Process $Org
    if (-not $typeId) { throw "Process '$Process' not found in $Org. Run tools/e2e/Initialize-E2EEnvironment.ps1 first." }
    if ((Get-E2EProjectProcessId $ProjectId $Org) -eq $typeId) { return }
    Assert-E2EPoolLeaseHeld $ProjectId $Org | Out-Null
    # The switch is a background job that can outlast one wait, so it is asked for again (#3359).
    $switched = $false
    for ($attempt = 1; -not $switched -and $attempt -le $script:ProcessSwitchAttempts; $attempt++) {
        # A repeat request can be refused because the earlier job still runs; that job may yet finish, so it is waited
        # on. Any other refusal (a permission error, say) is still reported at once.
        try { Invoke-E2ERest "$ProjectId/_apis/wit/projectprocessmigration" -Org $Org -Method POST -ApiVersion "7.1-preview.1" -Body @{ typeId = $typeId } | Out-Null }
        catch {
            $why = "$($_.ErrorDetails.Message) $($_.Exception.Message)"
            $busy = "$($_.Exception.Response.StatusCode)" -eq "Conflict" -or $why -match "in progress|already|pending|running"
            if ($attempt -eq 1 -or $_.Exception -is [E2EUnavailableException] -or -not $busy) { throw }
        }
        for ($i = 0; $i -le $script:ProcessSwitchPolls; $i++) {
            if ((Get-E2EProjectProcessId $ProjectId $Org) -eq $typeId) { $switched = $true; break }
            if ($i -lt $script:ProcessSwitchPolls) { Wait-E2E -Seconds 3 -Kind Process }
        }
    }
    if (-not $switched) {
        $name = try { (Invoke-E2ERest "_apis/projects/$ProjectId" -Org $Org).name } catch { $ProjectId }
        throw "Project $name in $Org did not switch to process '$Process' after $($script:ProcessSwitchAttempts) attempts; the lease is kept."
    }
    # The switch is confirmed by the work item types too: the project must offer every type the process defines.
    $want = @((Invoke-E2ERest "_apis/work/processes/$typeId/workitemtypes" -Org $Org).value | Where-Object { -not $_.isDisabled } | ForEach-Object name)
    for ($i = 0; ; $i++) {
        # This response has keys differing only in case, so it comes back as text; parse it case-sensitively.
        $r = Invoke-E2ERest "$ProjectId/_apis/wit/workitemtypes" -Org $Org
        if ($r -is [string]) { $r = $r | ConvertFrom-Json -AsHashtable }
        $have = @($r.value | ForEach-Object { $_.name })
        $missing = @($want | Where-Object { $_ -notin $have })
        if (-not $missing) { break }
        if ($i -ge 20) { throw "Project $ProjectId in $Org is on '$Process' but lacks its work item types: $($missing -join ', ')." }
        Wait-E2E -Seconds 3 -Kind Process
    }
}

# The project reports its new process, and offers its types, before Azure DevOps has moved every work item off the old
# process's type references. Until it has, deleting the old process breaks those items (VS402805) for whoever has the
# project next. So a project is given back or handed out only when every work item in it, leftovers included, reads
# with a type the target process defines; a read that answers VS402805 counts as not yet moved.
function Assert-E2EPoolOffProcess([string]$ProjectId, [string]$Process, [string]$Org, [int]$Tries = 20, [int]$WaitSeconds = 3) {
    $typeId = Get-E2EProcessId $Process $Org
    if (-not $typeId) { throw "Process '$Process' not found in $Org." }
    $want = @((Invoke-E2ERest "_apis/work/processes/$typeId/workitemtypes" -Org $Org).value | ForEach-Object name)
    # The process lists only the types it can customise. The system types every process shares (Shared Steps, Shared
    # Parameter, Code Review, Feedback) are in the project's hidden category, so they count as on the process too.
    $hidden = (Invoke-E2ERest "$ProjectId/_apis/wit/workitemtypecategories" -Org $Org).value |
        Where-Object referenceName -eq 'Microsoft.HiddenCategory'
    $want += @($hidden.workItemTypes | ForEach-Object name)
    $left = @()
    for ($i = 0; ; $i++) {
        try {
            # By project id (Get-E2EWiql takes only harness names), and with no leftover filter: leftovers count too.
            $ids = @((Invoke-E2ERest "$ProjectId/_apis/wit/wiql?`$top=20000" -Org $Org -Method POST -Body @{ query = "SELECT [System.Id] FROM WorkItems WHERE [System.TeamProject] = @project" }).workItems | ForEach-Object id)
            $types = @(for ($b = 0; $b -lt $ids.Count; $b += 200) {
                $chunk = $ids[$b..([Math]::Min($b + 199, $ids.Count - 1))] -join ","
                (Invoke-E2ERest "_apis/wit/workitems?ids=$chunk&fields=System.WorkItemType" -Org $Org).value | ForEach-Object { $_.fields.'System.WorkItemType' }
            })
            $left = @($types | Where-Object { $_ -notin $want } | Sort-Object -Unique)
        }
        catch {
            Assert-E2EAvailable $_
            if ("$($_.Exception.Message) $($_.ErrorDetails.Message)" -notmatch "VS402805") { throw }
            $left = @("a type Azure DevOps cannot find (VS402805)")
        }
        if (-not $left.Count) { return }
        if ($i -ge $Tries - 1) { throw "Project $ProjectId in $Org is on '$Process' but work items in it still have types from another process: $($left -join ', '). Its lease is kept." }
        Wait-E2E -Seconds $WaitSeconds -Kind Process
    }
}

function Rename-E2EPoolProject([string]$ProjectId, [string]$Name, [string]$Org) {
    Assert-E2EName $Name
    $p = Invoke-E2ERest "_apis/projects/$ProjectId" -Org $Org
    if ($p.name -ne $Name) {
        $clash = try { Invoke-E2ERest "_apis/projects/$([Uri]::EscapeDataString($Name))" -Org $Org } catch { Assert-E2EAvailable $_; $null }
        if ($clash) { throw "Cannot rename $Org/$($p.name) to '$Name': a project of that name exists." }
        Assert-E2EPoolLeaseHeld $ProjectId $Org | Out-Null
        Wait-E2EOperation (Invoke-E2ERest "_apis/projects/$ProjectId" -Org $Org -Method PATCH -Body @{ name = $Name }) | Out-Null
        for ($i = 0; ; $i++) {
            $q = try { Invoke-E2ERest "_apis/projects/$([Uri]::EscapeDataString($Name))" -Org $Org } catch { Assert-E2EAvailable $_; $null }
            if ($q -and $q.id -eq $ProjectId) { break }
            if ($i -ge 19) { throw "Project $ProjectId in $Org is not readable as '$Name' after the rename." }
            Wait-E2E -Seconds 3 -Kind Other
        }
    }
    # The single repo is named after the project, as in a fresh project.
    $repos = @(Get-E2EList "$ProjectId/_apis/git/repositories" $Org)
    if ($repos.Count -eq 1 -and $repos[0].name -ne $Name) { Invoke-E2ERest "$ProjectId/_apis/git/repositories/$($repos[0].id)" -Org $Org -Method PATCH -Body @{ name = $Name } | Out-Null }
}

# ---------------------------------------------------------------- take and release

function Format-E2EPoolLeases([object[]]$Pool) {
    $held = @($Pool | Where-Object Lease | ForEach-Object { "$($_.Name) (slot $(Format-E2EPoolName $_.Slot)) held by $($_.Lease.Token) until $($_.Lease.Expires.ToString('o'))" })
    if ($held.Count) { $held -join "; " } else { "none (the pool has no projects; run tools/e2e/Initialize-E2EPool.ps1)" }
}

# A pool project this run holds in $Org under label $Label (the name it was asked for), or $null.
function Get-E2EPoolHeld([string]$Label, [string]$Org) {
    Get-E2EPoolProject -Org $Org -Owner (Get-E2EPoolOwner).Run | Where-Object { $_.Lease.Label -eq $Label } | Select-Object -First 1
}

# Takes a pool project for label $Name on process $Process and returns it under its own name, amte2e-pool-NN. A pool
# project is never renamed (#3366): the tool's work item store can trail a rename by many minutes, and the pool exists
# only for the org's project limit. The label, the run and the item are recorded in the lease. Asked again for a label
# it holds, the run gets the same project, switched to $Process. Creates no project.
function Request-E2EPoolProject {
    param([Parameter(Mandatory)][string]$Name, [string]$Process = $script:BaseProcess, [Parameter(Mandatory)][string]$Org)
    # The whole take (clearing and labelling included) is one pool-take wait, less any process switch or outage inside
    # it, which are recorded as those (#3391).
    Measure-E2EWait -Kind Pool -ScriptBlock { Request-E2EPoolProjectTimed $Name $Process $Org }
}

function Request-E2EPoolProjectTimed([string]$Name, [string]$Process, [string]$Org) {
    Assert-E2EName $Name
    $me = (Get-E2EPoolOwner).Token
    $mine = Get-E2EPoolHeld $Name $Org
    if (-not $mine -and (Get-E2EPoolSlot $Name)) {
        # A pool name given directly: only a project this run already holds.
        $mine = Get-E2EPoolProject -Org $Org -Owner (Get-E2EPoolOwner).Run | Where-Object Name -eq $Name | Select-Object -First 1
        if (-not $mine) { throw "Pool project $Org/$Name is not held by this run ($me). It is not a project this run can take." }
    }
    if ($mine) {
        Switch-E2EPoolProcess $mine.Id $Process $Org
        Set-E2EPoolLease $mine.Id $Org -Renew
        return (Invoke-E2ERest "_apis/projects/$($mine.Id)" -Org $Org) | Add-Member -NotePropertyName PoolSlot -NotePropertyValue $mine.Slot -PassThru -Force
    }

    # A label is held by one lease per run (#3472): before claiming, free other runs' dead leases under this label, in
    # either org, so a leftover can no longer make the label ambiguous. Only the lease goes; the slot is cleared by
    # whichever take gets it next, as every take clears first.
    Remove-E2EPoolLabelStaleLease -Label $Name

    # Only pool-named projects are taken: free ones first, then stale leases. A crashed run's project that still has an
    # old-style scenario name (from before #3366) is left to clean-up, which renames it back; renaming it here, just
    # before use, would bring the lag back.
    $all = @(Get-E2EPoolProject -Org $Org -All)
    $pool = @($all | Where-Object { Get-E2EPoolSlot $_.Name })
    # Oldest change first: a project renamed recently (a run on an older harness, a give-back of a project from before
    # #3366, or Initialize-E2EPool.ps1) can still be missing from the tool's work item store under its pool name, so it
    # is taken last. This orders the slots; it adds no wait.
    $oldest = { if ($_.LastUpdate) { [datetime]$_.LastUpdate } else { [datetime]::MinValue } }
    $candidates = @($pool | Where-Object State -eq "Free" | Sort-Object $oldest) + @($pool | Where-Object State -in "Expired", "Orphaned" | Sort-Object $oldest)
    $errors = @()
    foreach ($c in $candidates) {
        if ($c.State -ne "Free" -and -not (Remove-E2EPoolStaleLease $c.Id $c.Lease $Org)) { continue }
        if (-not (New-E2EPoolLease $c.Id $c.Slot $Org -Label $Name)) { continue }
        try {
            Clear-E2EPoolProject $c.Id $Org
            Switch-E2EPoolProcess $c.Id $Process $Org
            Assert-E2EPoolOffProcess $c.Id $Process $Org
            Set-E2EPoolLease $c.Id $Org -Renew
            return (Invoke-E2ERest "_apis/projects/$($c.Id)" -Org $Org) | Add-Member -NotePropertyName PoolSlot -NotePropertyValue $c.Slot -PassThru -Force
        }
        catch {
            # The lease is freed (the next take clears the project first) and the next slot is tried, at most three, so a
            # broken slot cannot block the pool and a fault common to every slot cannot hold the whole pool.
            $err = "$(Format-E2EPoolName $c.Slot): $($_.Exception.Message)"
            # Azure DevOps stayed unavailable: the next slot would fail the same way, so stop, keeping the lease.
            if ($_.Exception -is [E2EUnavailableException]) { throw $_.Exception }
            try { Remove-E2EPoolLease $c.Id $Org; $err += " (lease freed)" }
            catch {
                # An outage during this recovery stops the take too: the slot keeps its lease and no other is tried.
                if ($_.Exception -is [E2EUnavailableException]) { throw $_.Exception }
                $err += " (lease kept until it expires: $($_.Exception.Message))"
            }
            $errors += $err
            if ($errors.Count -ge 3) { break }
        }
    }
    $why = if ($errors) { " Slots that failed: $($errors -join '; ')." } else { "" }
    throw "No free pool project in $Org.$why Leases: $(Format-E2EPoolLeases $all)"
}

# Removes every lease labelled $Label, in either test org, that is not this run's and reads Expired or Orphaned
# (#3472). Held leases are never touched, so a concurrent run keeps its project. A removal that loses its race or
# fails is reported and skipped; Azure DevOps unavailable stops the take, as everywhere else.
function Remove-E2EPoolLabelStaleLease {
    param([Parameter(Mandatory)][string]$Label, [string[]]$Org = @("nkdagility-adomt-source", "nkdagility-adomt-target"))
    $me = (Get-E2EPoolOwner).Run
    foreach ($o in $Org) {
        foreach ($p in @(Get-E2EPoolProject -Org $o -All | Where-Object { $_.Lease -and $_.Lease.Label -eq $Label -and $_.Lease.Run -ne $me -and $_.State -in "Expired", "Orphaned" })) {
            $who = "$o/$($p.Name) ($($p.State), run $($p.Lease.Run), pid $($p.Lease.Pid))"
            try {
                if (Remove-E2EPoolStaleLease $p.Id $p.Lease $o) { Write-Host "Freed the dead lease on ${who}: it held label '$Label'." }
                else { Write-Host "Did not free the lease on ${who}: it changed since it was read." }
            }
            catch {
                if ($_.Exception -is [E2EUnavailableException]) { throw $_.Exception }
                Write-Host "Could not free the lease on ${who}: $($_.Exception.Message)"
            }
        }
    }
}

# The pool project held under each of $Labels, in either test org (the seed chose the org): label -> @{ Org; Name }.
# Run-scoped when -Run is given. One scan per org, so a scenario's roles cost two scans in all.
# Without -Run (#3472), for each label: this run's lease if it holds one; otherwise the label's only lease, whatever
# its state (a seed run as its own process); otherwise refused, naming every holder. A tie is never broken by
# liveness: a seed's lease reads Orphaned as soon as its process exits, so the live one may well be another run's.
function Resolve-E2EPoolName {
    param([Parameter(Mandatory)][string[]]$Labels, [string]$Run, [string[]]$Org = @("nkdagility-adomt-source", "nkdagility-adomt-target"))
    $held = [ordered]@{}
    foreach ($o in $Org) {
        foreach ($p in @(Get-E2EPoolProject -Org $o -All | Where-Object { $_.Lease -and $_.Lease.Label -in $Labels -and (-not $Run -or $_.Lease.Run -eq $Run) })) {
            if (-not $held.Contains($p.Lease.Label)) { $held[$p.Lease.Label] = [System.Collections.Generic.List[object]]::new() }
            $held[$p.Lease.Label].Add([pscustomobject]@{ Org = $o; Name = $p.Name; State = $p.State; Run = $p.Lease.Run; Pid = $p.Lease.Pid })
        }
    }
    $me = (Get-E2EPoolOwner).Run
    $found = [ordered]@{}
    foreach ($label in $held.Keys) {
        $all = @($held[$label])
        $pick = if ($all.Count -eq 1) { $all } elseif (-not $Run) { @($all | Where-Object Run -eq $me) } else { $all }
        if ($pick.Count -ne 1) {
            $list = ($all | ForEach-Object { "$($_.Org)/$($_.Name) ($($_.State), run $($_.Run), pid $($_.Pid))" }) -join " and "
            throw "Label '$label' is held twice: $list. Run with AMTE2E_POOL_OWNER set to the seed's '<pid>:<run>', or give back the dead one with tools/e2e/Remove-E2EObjects.ps1 -Prefix $label."
        }
        $found[$label] = [pscustomobject]@{ Org = $pick[0].Org; Name = $pick[0].Name }
    }
    $found
}

# Gives a pool project back: clear, back to amte2e-agile, lease deleted last. Never deletes or renames it; only a
# crashed run's project from before #3366, still under an old-style scenario name, is renamed back to amte2e-pool-NN.
# $Name is the pool name, a label this run holds, or such an old name.
# A failure keeps the lease, so a half-cleared project is never offered; it is cleared on the next take after expiry.
function Reset-E2EPoolProject {
    # -Force takes over another run's lease; with -StaleOnly only an Expired or Orphaned one (ordinary clean-up), so a
    # run that has just claimed or renewed the project keeps it. -Force alone is the operator's -ClearPool.
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$Org, [switch]$Force, [switch]$StaleOnly)
    Assert-E2EName $Name
    $p = Get-E2EProjectOrNull $Name $Org
    if (-not $p) { $h = Get-E2EPoolHeld $Name $Org; if ($h) { $p = Invoke-E2ERest "_apis/projects/$($h.Id)" -Org $Org } }
    if (-not $p) { return "absent" }
    $l = Get-E2EPoolLease $p.id $Org
    if (-not $l) {
        if (Get-E2EPoolSlot $p.name) { return "free" }
        throw "Project $Org/$Name is not a leased pool project, so it is not released (and never deleted)."
    }
    if ($l.Token -ne (Get-E2EPoolOwner).Token) {
        if (-not $Force) { throw "Project $Org/$Name is held by $($l.Token), not by this run." }
        # Operator override (Remove-E2EObjects -ClearPool): take the lease over as this run, then release as usual.
        $slot = if ($l.Slot) { $l.Slot } else { Get-E2EPoolSlot $p.name }
        if (-not $slot) { throw "Project $Org/$Name has a lease with no slot; release it by hand." }
        if ($StaleOnly -and (Get-E2EPoolLeaseState $l) -notin "Expired", "Orphaned") { throw "Project $Org/$Name is held by a live run ($($l.Token)) until $($l.Expires.ToString('o')); kept." }
        if (-not (Remove-E2EPoolStaleLease $p.id $l $Org -EvenIfLive:(-not $StaleOnly)) -or -not (New-E2EPoolLease $p.id $slot $Org)) { throw "Could not take over the lease on $Org/$Name." }
        $l = Get-E2EPoolLease $p.id $Org
    }
    Clear-E2EPoolProject $p.id $Org
    Switch-E2EPoolProcess $p.id $script:BaseProcess $Org
    Assert-E2EPoolOffProcess $p.id $script:BaseProcess $Org
    if ($p.name -ne (Format-E2EPoolName $l.Slot)) { Rename-E2EPoolProject $p.id (Format-E2EPoolName $l.Slot) $Org }
    Remove-E2EPoolLease $p.id $Org
    Format-E2EPoolName $l.Slot
}

# Releases every pool project held by run $Owner, or every leased one with -All. Reports each; never stops early.
# Keeps, per <org>/<project>, the last NOT RELEASED line Clear-E2EPool printed; a later "released" line for the same
# project removes it, since the project stays leased by the run and the next give-back retries it.
function Update-E2EPoolReleaseState([System.Collections.IDictionary]$NotReleased, [string]$Line) {
    if ($Line -match '^NOT RELEASED (\S+?):') { $NotReleased[$Matches[1]] = $Line }
    elseif ($Line -match '^released (\S+) -> ') { $NotReleased.Remove($Matches[1]) }
}

function Clear-E2EPool {
    param([Parameter(Mandatory)][string]$Org, [string]$Owner, [switch]$All, [switch]$WhatIf)
    if (-not $Owner -and -not $All) { throw "Give -Owner <run> or -All." }
    $held = @(if ($All) { Get-E2EPoolProject -Org $Org -All | Where-Object Lease } else { Get-E2EPoolProject -Org $Org -Owner $Owner })
    foreach ($h in $held) {
        if ($WhatIf) { "would release $Org/$($h.Name) -> $(Format-E2EPoolName $h.Slot) (held by $($h.Lease.Token))"; continue }
        # Only a reset that ends on a pool name is a release; "absent" or "free" means there was nothing of this run's to give back.
        try {
            $slot = Reset-E2EPoolProject -Name $h.Name -Org $Org -Force:$All
            if (Get-E2EPoolSlot "$slot") { "released $Org/$($h.Name) -> $slot (cleared)" } else { "NOT RELEASED $Org/$($h.Name): the project was $slot when it was reset" }
        }
        catch { Assert-E2EAvailable $_; "NOT RELEASED $Org/$($h.Name): $($_.Exception.Message)" }
    }
}

