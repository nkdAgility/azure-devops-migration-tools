#Requires -Version 7
<#
.SYNOPSIS
    The pool's lease store on Git refs (#3393). Dot-sourced by E2EPool.ps1, whose pool logic calls only these four
    functions, so another store (an Azure Blob lease, for example) can replace this file without changing that logic.

.DESCRIPTION
    Leases used to be a team in each pool project, but every team change changes the org's project-tree metadata, which
    each migration's work item store then downloads again (#3393: 186 GB of cache in 90 minutes). A branch update is
    not project metadata.

    Each test org keeps one repo, amte2e-pool-leases, in the pool project amte2e-pool-01, which is reserved for it and
    never taken. Each pool slot has at most one branch, lease/<NN>; its tip commit carries the lease text in lease.txt.
    Every write is a compare-and-swap on that branch, which the service enforces:
      - create: oldObjectId 0000..., refused if the branch exists, so exactly one taker wins;
      - replace: oldObjectId = the commit read, refused if anyone wrote since;
      - delete: oldObjectId = the commit read, refused likewise.

    Store contract (all take -Org):
      Get-E2EPoolLeaseRecords        -> @{ Slot; ObjectId; Text } for every lease branch
      New-E2EPoolLeaseRecord   -Slot -Text             -> $true when created, $false when the slot already has one
      Set-E2EPoolLeaseRecord   -Slot -ObjectId -Text   -> $true when replaced, $false when it changed since the read
      Remove-E2EPoolLeaseRecord -Slot -ObjectId        -> $true when deleted, $false when it changed since the read
    A store failure that is not a lost race (Azure DevOps unavailable) is thrown, never reported as $false.
#>
$script:LeaseStoreProject = "amte2e-pool-01"
$script:LeaseStoreRepo = "amte2e-pool-leases"
$script:LeaseStoreRepoIds = @{}
$script:ZeroId = "0000000000000000000000000000000000000000"

function Get-E2EPoolLeaseBranch([int]$Slot) { "refs/heads/lease/{0:D2}" -f $Slot }

# The repo id for an org, cached for the session. Missing repo: a clear message naming the one-off set-up step.
function Get-E2EPoolLeaseRepo([string]$Org) {
    if ($script:LeaseStoreRepoIds[$Org]) { return $script:LeaseStoreRepoIds[$Org] }
    $repo = $null
    try { $repo = Invoke-E2ERest "$($script:LeaseStoreProject)/_apis/git/repositories/$($script:LeaseStoreRepo)" -Org $Org }
    catch {
        Assert-E2EAvailable $_
        throw "The pool's lease repo $($script:LeaseStoreProject)/$($script:LeaseStoreRepo) is missing in $Org; create it once with tools/e2e/Initialize-E2EPool.ps1."
    }
    $script:LeaseStoreRepoIds[$Org] = $repo.id
    $repo.id
}

# Creates the lease repo in the reserved project if it is missing. Initialize-E2EPool.ps1 calls it; nothing else creates it.
function Initialize-E2EPoolLeaseStore([string]$Org) {
    try { Get-E2EPoolLeaseRepo $Org | Out-Null; return "lease repo present in $Org" }
    catch { Assert-E2EAvailable $_ }
    $project = Invoke-E2ERest "_apis/projects/$($script:LeaseStoreProject)" -Org $Org
    Invoke-E2ERest "_apis/git/repositories" -Org $Org -Method POST -Body @{ name = $script:LeaseStoreRepo; project = @{ id = $project.id } } | Out-Null
    "created lease repo $($script:LeaseStoreProject)/$($script:LeaseStoreRepo) in $Org"
}

# The service refuses a compare-and-swap that lost with 409 (push) or with success=false (ref update); anything else is real.
function Test-E2EPoolLeaseConflict($ErrorRecord) {
    Assert-E2EAvailable $ErrorRecord
    $status = if ($ErrorRecord.Exception.Response) { [int]$ErrorRecord.Exception.Response.StatusCode } else { 0 }
    if ($status -eq 409 -or "$($ErrorRecord.ErrorDetails.Message)$($ErrorRecord.Exception.Message)" -match "TF401028|TF401035|TF400999|already exists|has been updated") { return $true }
    throw $ErrorRecord
}

function Get-E2EPoolLeaseRecords([string]$Org) {
    $repo = Get-E2EPoolLeaseRepo $Org
    $refs = @((Invoke-E2ERest "_apis/git/repositories/$repo/refs?filter=heads/lease/" -Org $Org).value) | Where-Object { $_ }
    foreach ($r in $refs) {
        $slot = 0
        if ($r.name -notmatch '^refs/heads/lease/(\d{2})$' -or -not [int]::TryParse($Matches[1], [ref]$slot)) { continue }
        # The commit message is the lease text (a JSON reply; the harness reads a plain-text reply as an outage).
        $text = try { (Invoke-E2ERest "_apis/git/repositories/$repo/commits/$($r.objectId)" -Org $Org).comment } catch { Assert-E2EAvailable $_; "" }
        [pscustomobject]@{ Slot = $slot; ObjectId = $r.objectId; Text = "$text".Trim() }
    }
}

function Send-E2EPoolLeasePush([string]$Org, [int]$Slot, [string]$OldObjectId, [string]$Text, [string]$ChangeType) {
    $repo = Get-E2EPoolLeaseRepo $Org
    $body = @{
        refUpdates = @(@{ name = (Get-E2EPoolLeaseBranch $Slot); oldObjectId = $OldObjectId })
        commits    = @(@{ comment = $Text; changes = @(@{ changeType = $ChangeType; item = @{ path = "/lease.txt" }; newContent = @{ content = $Text; contentType = "rawtext" } }) })
    }
    try { Invoke-E2ERest "_apis/git/repositories/$repo/pushes" -Org $Org -Method POST -Body $body | Out-Null; $true }
    catch { if (Test-E2EPoolLeaseConflict $_) { $false } }
}

function New-E2EPoolLeaseRecord([string]$Org, [int]$Slot, [string]$Text) { Send-E2EPoolLeasePush $Org $Slot $script:ZeroId $Text "add" }

function Set-E2EPoolLeaseRecord([string]$Org, [int]$Slot, [string]$ObjectId, [string]$Text) { Send-E2EPoolLeasePush $Org $Slot $ObjectId $Text "edit" }

function Remove-E2EPoolLeaseRecord([string]$Org, [int]$Slot, [string]$ObjectId) {
    $repo = Get-E2EPoolLeaseRepo $Org
    try {
        $r = Invoke-E2ERest "_apis/git/repositories/$repo/refs" -Org $Org -Method POST -Body (ConvertTo-Json -InputObject @(@{ name = (Get-E2EPoolLeaseBranch $Slot); oldObjectId = $ObjectId; newObjectId = $script:ZeroId }) -Compress)
        [bool](@($r.value)[0].success)
    }
    catch { if (Test-E2EPoolLeaseConflict $_) { $false } }
}
