<#
.SYNOPSIS
    REST helpers for seeding and cleaning up end-to-end scenarios in the test organisations.

.DESCRIPTION
    Signs in like Invoke-MigrationE2E.ps1: Microsoft Entra ID through 'az login' by default, or AMT_TEST_PAT if set.
    The token is held in memory only, never printed, and only sent to the allowed test organisations.
    Only projects and processes whose names start with "amte2e-" or "amt<issue>-" can be created or deleted through this module.
#>
$script:AllowedOrgs = @("nkdagility-adomt-source", "nkdagility-adomt-target", "nkdagility-preview")
$script:Prefix = "amte2e-"
$script:Headers = $null
$script:DefaultOrg = "nkdagility-adomt-source"

function Initialize-E2E {
    if ($env:AMT_TEST_PAT) {
        $b64 = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes(":$($env:AMT_TEST_PAT)"))
        $script:Headers = @{ Authorization = "Basic $b64" }
        return
    }
    # 499b84ac-... is the Azure DevOps resource id.
    $tok = az account get-access-token --resource 499b84ac-1321-427f-aa17-267ca6975798 --query accessToken -o tsv 2>$null
    if (-not $tok) { throw "No Entra token. Run 'az login' as an identity with access to the test organisations, or set AMT_TEST_PAT." }
    $script:Headers = @{ Authorization = "Bearer $tok" }
}

function Set-E2EOrg([string]$Org) {
    if ($script:AllowedOrgs -notcontains $Org) { throw "Organisation '$Org' is not a test organisation." }
    $script:DefaultOrg = $Org
}

# Workers fixing an issue use their own amt<issue>-* scratch objects so they never collide with amte2e-* or each other.
function Assert-E2EName([string]$Name) {
    if (-not ($Name.StartsWith($script:Prefix) -or $Name -match '^amt\d+-')) { throw "Refusing to touch '$Name': only '$($script:Prefix)*' or 'amt<issue>-*' objects are allowed." }
}

function Invoke-E2ERest {
    param(
        [Parameter(Mandatory)][string]$Path,
        [string]$Method = "GET",
        $Body,
        [string]$ContentType = "application/json",
        [string]$Org = $script:DefaultOrg,
        # Only Azure DevOps hosts: the request carries the credential.
        [ValidateSet("dev.azure.com", "vsrm.dev.azure.com", "vsaex.dev.azure.com", "vssps.dev.azure.com")][string]$Host_ = "dev.azure.com",
        [string]$ApiVersion = "7.1"
    )
    if ($script:AllowedOrgs -notcontains $Org) { throw "Organisation '$Org' is not a test organisation." }
    if (-not $script:Headers) { Initialize-E2E }
    $sep = if ($Path.Contains("?")) { "&" } else { "?" }
    $uri = "https://$Host_/$Org/$($Path.TrimStart('/'))$sep" + "api-version=$ApiVersion"
    $params = @{ Uri = $uri; Method = $Method; Headers = $script:Headers; ContentType = $ContentType }
    if ($null -ne $Body) {
        # Assigned directly: returning a byte[] through an if-expression would unroll it and send it as text.
        if ($Body -is [string] -or $Body -is [byte[]]) { $params.Body = $Body } else { $params.Body = $Body | ConvertTo-Json -Depth 20 }
    }
    # A request that never got a response (a dropped connection) is retried only when it reads: a write may have been
    # applied without its response arriving, and sending it again can do it twice (a positional relation removal, or
    # the pool's lease team, whose creation is the claim).
    # Dropped connections and busy replies are counted apart, so one never uses up the other's tries.
    $call = "$Method $Path in $Org"
    # A WIQL query is sent as a POST but only reads, so it is retried like a GET; every other POST is a write.
    $reads = $Method -eq "GET" -or ($Method -eq "POST" -and $Path -match "(^|/)_apis/wit/wiql(\?|$)")
    $dropped = 0; $busy = 0
    while ($true) {
        $why = $null
        try { $r = Invoke-RestMethod @params }
        catch {
            $noResponse = -not $_.Exception.Response -and $_.Exception -is [System.Net.Http.HttpRequestException]
            if ($noResponse -and $reads -and $dropped -lt 2) { $dropped++; Start-Sleep -Seconds (2 * $dropped); continue }
            $status = if ($_.Exception.Response) { [int]$_.Exception.Response.StatusCode } else { 0 }
            if ($status -notin $script:BusyStatuses) { throw }
            # A busy write is not sent again either, but it is still Azure DevOps being unavailable, not a refusal.
            if (-not $reads) { throw [E2EUnavailableException]::new("$call returned HTTP $status; it is not sent again, as it may have been applied. Every lease is kept.") }
            $why = "HTTP $status"
        }
        if (-not $why) {
            # Only a DELETE may answer with nothing; every other call answers with JSON (a WIQL query is a POST, and an
            # empty answer to it would read as "no work items").
            if (Test-E2EReadableReply $r -Read:($Method -ne "DELETE")) { return $r }
            # A throttle or sign-in page comes back as 200 with HTML. It is never read as an empty answer (an empty
            # teams list would read as "no lease"). A write is not sent again: it may already have been applied.
            $what = if ($null -eq $r -or ($r -is [string] -and -not $r.Trim())) { "an empty reply" } else { "HTML instead of JSON" }
            if (-not $reads) { throw [E2EUnavailableException]::new("$call returned $what; it is not sent again, as it may have been applied. Every lease is kept.") }
            $why = $what
        }
        $busy++
        if ($busy -gt $script:BusyWaits.Count) { throw [E2EUnavailableException]::new("$call returned $why after $busy tries; Azure DevOps is unavailable. Every lease is kept.") }
        Start-Sleep -Seconds $script:BusyWaits[$busy - 1]
    }
}

# Azure DevOps is busy or showing a page instead of an answer: wait and read again (4 tries in all).
$script:BusyWaits = @(5, 15, 30)
$script:BusyStatuses = @(429, 503)

# Thrown when Azure DevOps keeps answering with HTML or busy statuses. Its message is the one line a proof shows.
class E2EUnavailableException : System.Exception { E2EUnavailableException([string]$m) : base($m) {} }

# Called first in a catch that turns a failure into an answer ($null, $false, "NOT RELEASED"): Azure DevOps being
# unavailable is never such an answer, so it is passed on and the caller stops, keeping its leases.
function Assert-E2EAvailable($ErrorRecord) { if ($ErrorRecord.Exception -is [E2EUnavailableException]) { throw $ErrorRecord.Exception } }

# Invoke-RestMethod returns parsed JSON as objects, and returns text when it cannot parse the body. Text that is
# JSON (an endpoint whose keys differ only in case) is readable; its callers parse it. Anything else is not.
# An empty body is fine for a write (a DELETE has none) but not for a read (-Read): every read answers with JSON.
function Test-E2EReadableReply($Reply, [switch]$Read) {
    if ($null -eq $Reply) { return -not $Read }
    # An HTML page that is well-formed XML comes back parsed as XML, not as text; it is still not an answer.
    if ($Reply -is [System.Xml.XmlNode]) { return $false }
    if ($Reply -isnot [string]) { return $true }
    $t = $Reply.Trim()
    if (-not $t) { return -not $Read }
    if ($t[0] -notin '{', '[') { return $false }
    try { $null = $t | ConvertFrom-Json -AsHashtable; $true } catch { $false }
}

# A project by name or id, or $null only when the service says it does not exist; any other failure is thrown, so
# an unreadable project is never mistaken for an absent one.
function Get-E2EProjectOrNull([string]$NameOrId, [string]$Org = $script:DefaultOrg) {
    try { Invoke-E2ERest "_apis/projects/$([Uri]::EscapeDataString($NameOrId))" -Org $Org }
    catch { if ($_.Exception.Response -and [int]$_.Exception.Response.StatusCode -eq 404) { $null } else { throw } }
}

function Wait-E2EOperation($op, [int]$TimeoutSeconds = 600) {
    if (-not $op.url) { return $op }
    # The operation url comes from the server response; only send the credential back to an allowed organisation.
    $u = [Uri]$op.url
    if ($u.Scheme -ne "https" -or $u.Host -ne "dev.azure.com" -or $script:AllowedOrgs -notcontains $u.Segments[1].TrimEnd('/')) { throw "Refusing to poll operation url outside the test organisations: $($op.url)" }
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    do {
        if ((Get-Date) -gt $deadline) { throw "Operation $($op.id) did not finish within $TimeoutSeconds seconds." }
        Start-Sleep -Seconds 3
        $s = Invoke-E2EOperationPoll $op.url
    } while ($s.status -in "notSet", "queued", "inProgress")
    if ($s.status -ne "succeeded") { throw "Operation failed: $($s.status) $($s.resultMessage)" }
    $s
}

# One read of an operation's status, with the same waits as Invoke-E2ERest for an HTML page or a busy status.
# Wait-E2EOperation has already checked that the url is in a test organisation.
function Invoke-E2EOperationPoll([string]$Url) {
    for ($try = 1; ; $try++) {
        $why = $null
        try { $r = Invoke-RestMethod -Uri $Url -Headers $script:Headers; if (Test-E2EReadableReply $r -Read) { return $r }; $why = "HTML instead of JSON" }
        catch {
            $status = if ($_.Exception.Response) { [int]$_.Exception.Response.StatusCode } else { 0 }
            if ($status -notin $script:BusyStatuses) { throw }
            $why = "HTTP $status"
        }
        # The same form as Invoke-E2ERest's line ("<method> <path> in <org> returned ..."), so a proof shows it alike.
        if ($try -ge $script:BusyWaits.Count + 1) {
            $u = [Uri]$Url
            throw [E2EUnavailableException]::new("GET $($u.AbsolutePath.TrimStart('/').Split('/', 2)[1]) in $($u.Segments[1].TrimEnd('/')) returned $why after $try tries; Azure DevOps is unavailable. Every lease is kept.")
        }
        Start-Sleep -Seconds $script:BusyWaits[$try - 1]
    }
}

function Get-E2EProcessId([string]$Name, [string]$Org = $script:DefaultOrg) {
    (Invoke-E2ERest "_apis/work/processes" -Org $Org).value | Where-Object name -eq $Name | Select-Object -ExpandProperty typeId -First 1
}

function New-E2EProcess {
    param([Parameter(Mandatory)][string]$Name, [string]$Parent = "Agile", [string]$Org = $script:DefaultOrg)
    Assert-E2EName $Name
    $existing = Get-E2EProcessId $Name $Org
    if ($existing) { return $existing }
    $parentId = Get-E2EProcessId $Parent $Org
    if (-not $parentId) { throw "Parent process '$Parent' not found in $Org." }
    # No referenceName: a deleted process keeps its reference name reserved, so let the service generate a unique one.
    (Invoke-E2ERest "_apis/work/processes" -Org $Org -Method POST -Body @{ name = $Name; parentProcessTypeId = $parentId }).typeId
}

function Remove-E2EProcess([string]$Name, [string]$Org = $script:DefaultOrg) {
    Assert-E2EName $Name
    $id = Get-E2EProcessId $Name $Org
    if ($id) { Invoke-E2ERest "_apis/work/processes/$id" -Org $Org -Method DELETE | Out-Null }
}

# Projects come from the scratch project pool (E2EPool.ps1, #3342): deleted projects count toward the org's
# 1,000-project limit for about 28 days, so the harness never creates or deletes one. New-E2EProject takes a free
# pool project, clears it, puts it on $Process and renames it $Name; Remove-E2EProject gives it back.
. (Join-Path $PSScriptRoot "E2EPool.ps1")

function New-E2EProject {
    param([Parameter(Mandatory)][string]$Name, [string]$Process = "amte2e-agile", [string]$Org = $script:DefaultOrg)
    # The pool's projects all derive from Agile; plain "Agile" (the old default) means the shared amte2e-agile.
    if ($Process -eq "Agile") { $Process = "amte2e-agile" }
    $p = Request-E2EPoolProject -Name $Name -Process $Process -Org $Org
    # Classification nodes can lag a rename; wait until the project answers by its new name.
    for ($i = 0; ; $i++) {
        try { Invoke-E2ERest "$Name/_apis/wit/classificationnodes" -Org $Org | Out-Null; break }
        catch { Assert-E2EAvailable $_; if ($i -ge 19) { throw }; Start-Sleep -Seconds 3 }
    }
    Wait-E2EProjectInHierarchy $Name $Org
    $p
}

# The migration tool finds its project by name in the work item store (TfsWorkItemMigrationClient: Store.Projects),
# which can still list the old name for a while after REST answers to the new one (#3351: "The configured project
# does not exist in the collection"). First a WIQL query naming the project must be accepted ("not found in hierarchy"
# until then). WIQL alone is not enough (#3366): the object model's project list can trail it by more than six
# minutes, so the wait then asks the tool's own store, through StoreProbe, until it lists the name.
function Wait-E2EProjectInHierarchy([string]$Name, [string]$Org, [int]$Tries = 40, [int]$WaitSeconds = 3, [int]$StoreTimeoutSeconds = 900, [int]$StoreWaitSeconds = 15) {
    for ($i = 1; ; $i++) {
        try {
            Invoke-E2ERest "_apis/wit/wiql?`$top=1" -Org $Org -Method POST -Body @{ query = "SELECT [System.Id] FROM WorkItems WHERE [System.TeamProject] = '$($Name.Replace("'", "''"))'" } | Out-Null
            break
        }
        catch {
            Assert-E2EAvailable $_
            if ($i -ge $Tries) { throw "Project $Org/$Name answers by its new name, but the work item store still did not know it after $($Tries * $WaitSeconds) seconds, so a migration would not find it." }
            Start-Sleep -Seconds $WaitSeconds
        }
    }
    Wait-E2EProjectInStore $Name $Org $StoreTimeoutSeconds $StoreWaitSeconds
}

# Waits until the migration tool's work item store lists $Name, each try a fresh StoreProbe process (so a stale
# in-process cache never answers). A probe error (exit 2) is retried like "not listed"; the last answer is reported.
function Wait-E2EProjectInStore([string]$Name, [string]$Org, [int]$TimeoutSeconds = 900, [int]$WaitSeconds = 15) {
    Write-Host "Waiting for the work item store in $Org to list $Name (up to $TimeoutSeconds seconds)."
    $start = Get-Date
    for ($i = 1; ; $i++) {
        $r = Invoke-E2EStoreProbe $Name $Org
        if ($r.ExitCode -eq 0) { Write-Host "The work item store in $Org lists $Name (try $i, $([int]((Get-Date) - $start).TotalSeconds) s)."; return }
        if (((Get-Date) - $start).TotalSeconds -ge $TimeoutSeconds) {
            throw "Project $Org/$Name answers to WIQL, but the work item store still did not list it after $TimeoutSeconds seconds, so a migration would not find it. Last probe (exit $($r.ExitCode)): $($r.Output)"
        }
        Start-Sleep -Seconds $WaitSeconds
    }
}

# Builds StoreProbe once per machine into a short temp path, again only when its source changes (long paths break the
# TFS assemblies' loading). Returns the exe's path.
function Get-E2EStoreProbePath {
    $src = Join-Path $PSScriptRoot "StoreProbe"
    $hash = (Get-ChildItem $src -File -Include *.cs, *.csproj -Recurse | Sort-Object Name | ForEach-Object { (Get-FileHash $_.FullName).Hash }) -join ""
    $key = [BitConverter]::ToString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($hash))).Replace("-", "").Substring(0, 12)
    $out = Join-Path ([IO.Path]::GetTempPath()) "amt-storeprobe\$key"
    $exe = Join-Path $out "StoreProbe.exe"
    if (-not (Test-Path $exe)) {
        $log = dotnet build (Join-Path $src "StoreProbe.csproj") -c Release -o $out 2>&1
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path $exe)) { throw "StoreProbe did not build: $($log | Select-Object -Last 5 | Out-String)" }
    }
    $exe
}

# One StoreProbe run: { ExitCode; Output }. The credential goes through the environment, never the command line,
# and is removed again; the probe never prints it.
function Invoke-E2EStoreProbe([string]$Name, [string]$Org) {
    if ($script:AllowedOrgs -notcontains $Org) { throw "Organisation '$Org' is not a test organisation." }
    $exe = Get-E2EStoreProbePath
    $hadToken = Test-Path env:AMT_STOREPROBE_TOKEN
    try {
        if (-not $env:AMT_TEST_PAT) {
            $tok = az account get-access-token --resource 499b84ac-1321-427f-aa17-267ca6975798 --query accessToken -o tsv 2>$null
            if (-not $tok) { throw "No Entra token. Run 'az login' as an identity with access to the test organisations, or set AMT_TEST_PAT." }
            $env:AMT_STOREPROBE_TOKEN = $tok
        }
        $out = & $exe "https://dev.azure.com/$Org" $Name 2>&1
        [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = (($out | Out-String).Trim()) }
    }
    finally { if (-not $hadToken) { Remove-Item env:AMT_STOREPROBE_TOKEN -ErrorAction SilentlyContinue } }
}

function Remove-E2EProject([string]$Name, [string]$Org = $script:DefaultOrg) {
    Reset-E2EPoolProject -Name $Name -Org $Org | Out-Null
}

# The one exception to the pool (#3342 FR-014): linkscope needs a work item that cannot be read, which only a deleted
# project gives (destroying the item removes its links too). Its 'gone' project is created and deleted here, in the
# source org only, which has room; each one counts toward that org's limit for about 28 days. No other scenario uses it.
$script:DisposableOrg = "nkdagility-adomt-source"
function Assert-E2EDisposable([string]$Name, [string]$Org) {
    # Two projects are made and deleted each run, nothing else (#3342): linkscope's '*-gone' in the source org, and
    # wicore-fresh's '*-fresh' target in the target org (a migration into a brand-new project).
    $allowed = @{ 'nkdagility-adomt-source' = '-gone$'; 'nkdagility-adomt-target' = '-fresh$' }
    if (-not $allowed.ContainsKey($Org)) { throw "Refusing a disposable project in '$Org': only the test orgs may have one." }
    if ($Name -notmatch $allowed[$Org]) { throw "Refusing disposable project '$Name' in '$Org': only names matching '$($allowed[$Org])' are disposable there." }
    if ($Org -eq 'nkdagility-adomt-target' -and $env:AMTE2E_FRESH_PROJECTS -ne '1') { throw "Refusing a new project in '$Org': set AMTE2E_FRESH_PROJECTS=1 to allow wicore-fresh's project." }
    Assert-E2EName $Name
}

function New-E2EDisposableProject {
    param([Parameter(Mandatory)][string]$Name, [string]$Process = "amte2e-agile", [string]$Org = $script:DefaultOrg)
    Assert-E2EDisposable $Name $Org
    $p = Get-E2EProjectOrNull $Name $Org
    # A target-org '-fresh' project must be new: one left by an earlier attempt already holds migrated data.
    if ($p -and $Org -eq 'nkdagility-adomt-target') { throw "Project $Org/$Name already exists, so it is not a brand-new target. Delete it with Remove-E2EDisposableProject -Name $Name -Org $Org (with AMTE2E_FRESH_PROJECTS=1), or use a new run id." }
    if ($p) { return $p }
    $processId = Get-E2EProcessId $Process $Org
    if (-not $processId) { throw "Process '$Process' not found in $Org. Run tools/e2e/Initialize-E2EEnvironment.ps1 first." }
    Wait-E2EOperation (Invoke-E2ERest "_apis/projects" -Org $Org -Method POST -Body @{
        name = $Name; description = "AMT e2e linkscope project, deleted by its seed"
        capabilities = @{ versioncontrol = @{ sourceControlType = "Git" }; processTemplate = @{ templateTypeId = $processId } }
    }) | Out-Null
    for ($i = 0; ; $i++) {
        try {
            $p = Invoke-E2ERest "_apis/projects/$Name" -Org $Org; Invoke-E2ERest "$Name/_apis/wit/classificationnodes" -Org $Org | Out-Null
            # The proof's record of what this invocation made (AMTE2E_CREATED_LOG): it deletes these, and nothing else.
            if ($env:AMTE2E_CREATED_LOG) { "$Org|$($p.id)|$Name" | Add-Content -Path $env:AMTE2E_CREATED_LOG }
            return $p
        }
        catch { if ($i -ge 19) { throw }; Start-Sleep -Seconds 3 }
    }
}

# With -Id, exactly that project is deleted, and only while it still has the name $Name (the guard checks the name);
# without it, the project named $Name. Returns $true when it deleted one, $false when there was none.
function Remove-E2EDisposableProject([string]$Name, [string]$Org = $script:DefaultOrg, [string]$Id) {
    Assert-E2EDisposable $Name $Org
    $p = Get-E2EProjectOrNull $(if ($Id) { $Id } else { $Name }) $Org
    if (-not $p) { return $false }
    if ($p.name -ne $Name) { throw "Project $Id in $Org is now named '$($p.name)', not '$Name'; it is not deleted." }
    Wait-E2EOperation (Invoke-E2ERest "_apis/projects/$($p.id)" -Org $Org -Method DELETE) | Out-Null
    $true
}

# -Prefix selects one issue's scratch objects (for example "amt3242-"); it must itself pass Assert-E2EName.
# A project being deleted can be listed for a moment without a name, so a nameless entry is skipped.
function Get-E2EProjects([string]$Org = $script:DefaultOrg, [string]$Prefix = $script:Prefix) { Assert-E2EName $Prefix; (Invoke-E2ERest "_apis/projects?`$top=500" -Org $Org).value | Where-Object { $_.name -and $_.name.StartsWith($Prefix) } }
function Get-E2EProcesses([string]$Org = $script:DefaultOrg, [string]$Prefix = $script:Prefix) { Assert-E2EName $Prefix; (Invoke-E2ERest "_apis/work/processes" -Org $Org).value | Where-Object { $_.name.StartsWith($Prefix) } }

# Which Custom.amte2e* fields a cleanup may delete. Every field a scenario creates is named amte2e<issue>..., so an issue's
# prefix (amt<issue>- or amte2e-<issue>-) owns exactly the fields carrying that number, and not those of a longer number
# that starts with it. -All owns every e2e field. Any other prefix owns no fields ($null). A prefix that every scratch
# project name starts with would make a scoped cleanup a full one, so it is refused.
function Get-E2EFieldFilter([string]$Prefix, [switch]$All) {
    if ($All) {
        if ($Prefix) { throw "Use -All or -Prefix, not both." }
        return '^Custom\.amte2e'
    }
    if (-not $Prefix -or $script:Prefix.StartsWith($Prefix)) { throw "Refusing prefix '$Prefix': it matches every e2e object. Use -All for a full clean." }
    if ($Prefix -match '^amt(\d+)-$' -or $Prefix -match '^amte2e-(\d+)-$') { return "^Custom\.amte2e$($Matches[1])(?!\d)" }
    $null
}

# Creates or updates a work item. $Fields is an ordered hashtable of reference name -> value.
# Extra JSON-patch operations (relations, etc.) can be passed in $Ops.
function Set-E2EWorkItem {
    param([string]$Project, [string]$Type, [int]$Id, [System.Collections.IDictionary]$Fields = @{}, [object[]]$Ops = @(), [switch]$BypassRules, [string]$Org = $script:DefaultOrg)
    if ($Id) {
        # Updates go to the organisation-wide endpoint, so check the item belongs to a scratch project first.
        $existing = Invoke-E2ERest "_apis/wit/workitems/$Id`?fields=System.TeamProject" -Org $Org
        Assert-E2EName $existing.fields.'System.TeamProject'
    } else { Assert-E2EName $Project }
    $patch =@(foreach ($k in $Fields.Keys) { @{ op = "add"; path = "/fields/$k"; value = $Fields[$k] } }) + $Ops
    $q = if ($BypassRules) { "?bypassRules=true&suppressNotifications=true" } else { "?suppressNotifications=true" }
    $path = if ($Id) { "_apis/wit/workitems/$Id$q" } else { "$Project/_apis/wit/workitems/`$$([Uri]::EscapeDataString($Type))$q" }
    $method = if ($Id) { "PATCH" } else { "POST" }
    Invoke-E2ERest $path -Org $Org -Method $method -Body (ConvertTo-Json @($patch) -Depth 20) -ContentType "application/json-patch+json"
}

function Get-E2EWiql([string]$Project, [string]$Wiql, [string]$Org = $script:DefaultOrg) {
    Assert-E2EName $Project
    (Invoke-E2ERest "$Project/_apis/wit/wiql" -Org $Org -Method POST -Body @{ query = $Wiql }).workItems
}

function Get-E2EAllWorkItems([string]$Project, [string]$Org = $script:DefaultOrg) {
    # Pool leftovers (Shared Steps and Shared Parameters no API can delete, #3342) are never part of a scenario.
    $ids = Get-E2EWiql $Project "SELECT [System.Id] FROM WorkItems WHERE [System.TeamProject] = '$Project' AND $(Get-E2EPoolLeftoverFilter) ORDER BY [System.Id]" $Org | ForEach-Object id
    if (-not $ids) { return @() }
    # The work items list API takes at most 200 ids per request.
    $ids = @($ids)
    for ($i = 0; $i -lt $ids.Count; $i += 200) {
        $batch = $ids[$i..([Math]::Min($i + 199, $ids.Count - 1))]
        (Invoke-E2ERest "_apis/wit/workitems?ids=$($batch -join ',')&`$expand=relations" -Org $Org).value
    }
}

function Get-E2ERevisions([int]$Id, [string]$Org = $script:DefaultOrg) { (Invoke-E2ERest "_apis/wit/workitems/$Id/revisions?`$expand=relations" -Org $Org).value }

function New-E2EAttachment([string]$FileName, [byte[]]$Bytes, [string]$Org = $script:DefaultOrg) {
    Invoke-E2ERest "_apis/wit/attachments?fileName=$([Uri]::EscapeDataString($FileName))" -Org $Org -Method POST -Body $Bytes -ContentType "application/octet-stream"
}

# Invoke-RestMethod decodes a binary response as text, so attachment bytes are read with Invoke-WebRequest.
# Takes the attachment url as it appears in a work item, so the project segment (when present) is part of the request.
function Get-E2EAttachmentBytes([string]$Url) {
    $u = [Uri]$Url
    $org = $u.AbsolutePath.Trim('/').Split('/')[0]
    if ($u.Scheme -ne "https" -or $u.Host -ne "dev.azure.com" -or $script:AllowedOrgs -notcontains $org -or $u.AbsolutePath -notmatch '/_apis/wit/attachments/[0-9a-fA-F-]{36}$') { throw "Not an attachment url in a test organisation: $Url" }
    if (-not $script:Headers) { Initialize-E2E }
    $sep = if ($u.Query) { "&" } else { "?" }
    $response = Invoke-WebRequest -Uri "$($u.GetLeftPart([UriPartial]::Query))$sep`api-version=7.1" -Headers $script:Headers
    [byte[]]$response.RawContentStream.ToArray()
}

Export-ModuleMember -Function *-E2E*, Initialize-E2E, Assert-E2EName, Get-E2EPoolInventory
