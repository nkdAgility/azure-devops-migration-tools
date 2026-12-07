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
    # 499b84ac-... is the Azure DevOps resource id. az hands back its cached token, which may have only minutes left, so
    # its expiry is kept and Assert-E2EToken fetches a new one before it runs out. An expired token gets Azure DevOps's
    # sign-in page (HTML), which would otherwise read as an outage and stop a long proof (#3362: pairs 16 and 17).
    $raw = az account get-access-token --resource 499b84ac-1321-427f-aa17-267ca6975798 --query "{t:accessToken,e:expires_on}" -o json 2>$null
    $tok = $null; $exp = $null
    try { $j = ($raw -join "`n") | ConvertFrom-Json; $tok = $j.t; if ($j.e) { $exp = [DateTimeOffset]::FromUnixTimeSeconds([long]$j.e).UtcDateTime } } catch {}
    if (-not $tok) { throw "No Entra token. Run 'az login' as an identity with access to the test organisations, or set AMT_TEST_PAT." }
    $script:Headers = @{ Authorization = "Bearer $tok" }
    # No expiry read: refresh every 30 minutes, well inside any token's life.
    $script:TokenExpires = if ($exp) { $exp } else { [datetime]::UtcNow.AddMinutes(35) }
}

# Signs in if needed, and fetches a new Entra token when the one held has less than 5 minutes left. A PAT never expires
# here, and headers set without an expiry (the tests) are kept as they are.
$script:TokenExpires = $null
function Assert-E2EToken {
    if (-not $script:Headers) { Initialize-E2E; return }
    if ($script:TokenExpires -and [datetime]::UtcNow -gt $script:TokenExpires.AddMinutes(-5)) { Initialize-E2E }
}

# Each scenario's run gets its own token (#3362): proof.ps1 calls this at the start of every scenario, so nothing in a
# scenario uses a token fetched for an earlier one. az gives no way to force a new token: `--resource` and every
# `--scope` spelling return its cached one until about 5 minutes before it expires, and then a new one. So the token is
# fetched again here, and Assert-E2EToken renews it inside those last 5 minutes, before every request; no run outlives
# its token, however long it takes. The seed, the migration and the assert are separate processes and fetch their own.
function Reset-E2EToken {
    $script:Headers = $null; $script:TokenExpires = $null
    Initialize-E2E
    [pscustomobject]@{ Expires = $script:TokenExpires }
}

# The Authorization header value for a request a script sends itself (git, a web page), from this process's own token.
function Get-E2EAuthHeader { Assert-E2EToken; $script:Headers.Authorization }

# True when an endpoint URL is an Azure DevOps Services organisation, the only kind the pool holds projects in.
# A collection allowed through -AllowedOrganisation elsewhere (an on-premises server) is run as named (#3434).
function Test-E2EAzureDevOpsUrl([string]$Url) {
    $uri = $null
    if (-not [Uri]::TryCreate($Url, [UriKind]::Absolute, [ref]$uri)) { return $false }
    $uri.Host -eq 'dev.azure.com' -or $uri.Host.EndsWith('.visualstudio.com')
}
function Set-E2EOrg([string]$Org) {    if ($script:AllowedOrgs -notcontains $Org) { throw "Organisation '$Org' is not a test organisation." }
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
    Assert-E2EToken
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
    # Set at the start of the first request that failed for an outage; the retry is recorded as one wait (#3391).
    $outage = 0L
    try {
    while ($true) {
        $why = $null
        # A retry can wait minutes, so the token is checked again before each try.
        Assert-E2EToken; $params.Headers = $script:Headers
        $sent = [Diagnostics.Stopwatch]::GetTimestamp()
        try { $r = Invoke-RestMethod @params }
        catch {
            $noResponse = -not $_.Exception.Response -and $_.Exception -is [System.Net.Http.HttpRequestException]
            if ($noResponse -and -not $outage) { $outage = $sent }
            if ($noResponse -and $reads -and $dropped -lt 2) { $dropped++; Wait-E2E -Seconds (2 * $dropped) -Kind None; continue }
            # A dropped connection is Azure DevOps being unavailable, not a refusal: the run stops, keeping its leases.
            if ($noResponse -and -not $reads) { throw [E2EUnavailableException]::new("$call returned no response (the connection was dropped); it is not sent again, as it may have been applied. Every lease is kept.") }
            if ($noResponse) { throw [E2EUnavailableException]::new("$call returned no response (the connection was dropped) after $($dropped + 1) tries; Azure DevOps is unavailable. Every lease is kept.") }
            $status = if ($_.Exception.Response) { [int]$_.Exception.Response.StatusCode } else { 0 }
            if ($status -notin $script:BusyStatuses) { throw }
            if (-not $outage) { $outage = $sent }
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
            if (-not $outage) { $outage = $sent }
            if (-not $reads) { throw [E2EUnavailableException]::new("$call returned $what; it is not sent again, as it may have been applied. Every lease is kept.") }
            $why = $what
        }
        $busy++
        if ($busy -gt $script:BusyWaits.Count) { throw [E2EUnavailableException]::new("$call returned $why after $busy tries; Azure DevOps is unavailable. Every lease is kept.") }
        Wait-E2E -Seconds $script:BusyWaits[$busy - 1] -Kind None
    }
    }
    finally { Complete-E2EOutage $outage }
}

# Azure DevOps is busy or showing a page instead of an answer: wait and read again (6 tries, about 3¾ minutes in
# all), so a proof rides out a short outage (#3362). After that the run stops with the one line, keeping every lease.
$script:BusyWaits = @(15, 30, 60, 60, 60)
$script:BusyStatuses = @(429, 503)

# Thrown when Azure DevOps keeps answering with HTML or busy statuses. Its message is the one line a proof shows.
class E2EUnavailableException : System.Exception { E2EUnavailableException([string]$m) : base($m) {} }

# Called first in a catch that turns a failure into an answer ($null, $false, "NOT RELEASED"): Azure DevOps being
# unavailable is never such an answer, so it is passed on and the caller stops, keeping its leases.
function Assert-E2EAvailable($ErrorRecord) { if ($ErrorRecord.Exception -is [E2EUnavailableException]) { throw $ErrorRecord.Exception } }

# Every harness wait goes through Wait-E2E or Measure-E2EWait (#3391), so a proof can say how much of a scenario was
# waiting. Each appends one JSON line {scenario, phase, kind, seconds} to AMTE2E_WAITS_LOG when proof.ps1 has set it;
# AMTE2E_TIMING_SCENARIO and AMTE2E_TIMING_PHASE say whose wait it is. Nothing is printed, and a failed write is
# ignored: timing never changes what a run does. A span (a pool take) counts only what is not already recorded inside
# it, so an outage during a pool take is counted once, as outage. The stack holds, per open span, the seconds of the
# waits recorded inside it.
$script:WaitSpans = [System.Collections.Generic.List[double]]::new()
function Add-E2EWaitRecord([string]$Kind, [double]$Seconds, [double]$Elapsed = $Seconds) {
    if ($script:WaitSpans.Count) { $script:WaitSpans[$script:WaitSpans.Count - 1] += $Elapsed }
    if (-not $env:AMTE2E_WAITS_LOG) { return }
    try {
        $line = [ordered]@{ scenario = "$env:AMTE2E_TIMING_SCENARIO"; phase = "$env:AMTE2E_TIMING_PHASE"; kind = $Kind.ToLowerInvariant(); seconds = [Math]::Round([Math]::Max(0.0, $Seconds), 3) } | ConvertTo-Json -Compress
        [IO.File]::AppendAllText($env:AMTE2E_WAITS_LOG, "$line`n")
    }
    catch { }
}

# Sleeps and records the wait. -Kind None is for a sleep inside a span already recorded as one wait (an outage retry).
function Wait-E2E {
    param([Parameter(Mandatory)][double]$Seconds, [ValidateSet("Outage", "Process", "Other", "None")][string]$Kind = "Other")
    $sw = [Diagnostics.Stopwatch]::StartNew()
    Start-Sleep -Seconds $Seconds
    $sw.Stop()
    if ($Kind -ne "None") { Add-E2EWaitRecord $Kind $sw.Elapsed.TotalSeconds }
}

# Runs $ScriptBlock and records its time as one wait of $Kind, less the waits recorded inside it.
function Measure-E2EWait {
    param([Parameter(Mandatory)][ValidateSet("Pool", "Outage")][string]$Kind, [Parameter(Mandatory)][scriptblock]$ScriptBlock)
    $script:WaitSpans.Add(0)
    $sw = [Diagnostics.Stopwatch]::StartNew()
    try { & $ScriptBlock }
    finally {
        $sw.Stop()
        $inner = $script:WaitSpans[$script:WaitSpans.Count - 1]
        $script:WaitSpans.RemoveAt($script:WaitSpans.Count - 1)
        Add-E2EWaitRecord $Kind ($sw.Elapsed.TotalSeconds - $inner) $sw.Elapsed.TotalSeconds
    }
}

# An outage retry is one wait, from the start of its first failed request to the answer or the stop.
function Complete-E2EOutage([long]$Since) {
    # GetTimestamp/Frequency rather than GetElapsedTime, which needs .NET 7 (the module also loads in Windows PowerShell).
    if ($Since) { Add-E2EWaitRecord "Outage" (([Diagnostics.Stopwatch]::GetTimestamp() - $Since) / [double][Diagnostics.Stopwatch]::Frequency) }
}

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
        Wait-E2E -Seconds 3 -Kind Other
        $s = Invoke-E2EOperationPoll $op.url
    } while ($s.status -in "notSet", "queued", "inProgress")
    if ($s.status -ne "succeeded") { throw "Operation failed: $($s.status) $($s.resultMessage)" }
    $s
}

# One read of an operation's status, with the same waits as Invoke-E2ERest for an HTML page or a busy status.
# Wait-E2EOperation has already checked that the url is in a test organisation.
function Invoke-E2EOperationPoll([string]$Url) {
    $outage = 0L
    try {
    for ($try = 1; ; $try++) {
        $why = $null
        Assert-E2EToken
        $sent = [Diagnostics.Stopwatch]::GetTimestamp()
        try { $r = Invoke-RestMethod -Uri $Url -Headers $script:Headers; if (Test-E2EReadableReply $r -Read) { return $r }; $why = "HTML instead of JSON" }
        catch {
            $status = if ($_.Exception.Response) { [int]$_.Exception.Response.StatusCode } else { 0 }
            if ($status -notin $script:BusyStatuses) { throw }
            $why = "HTTP $status"
        }
        if (-not $outage) { $outage = $sent }
        # The same form as Invoke-E2ERest's line ("<method> <path> in <org> returned ..."), so a proof shows it alike.
        if ($try -ge $script:BusyWaits.Count + 1) {
            $u = [Uri]$Url
            throw [E2EUnavailableException]::new("GET $($u.AbsolutePath.TrimStart('/').Split('/', 2)[1]) in $($u.Segments[1].TrimEnd('/')) returned $why after $try tries; Azure DevOps is unavailable. Every lease is kept.")
        }
        Wait-E2E -Seconds $script:BusyWaits[$try - 1] -Kind None
    }
    }
    finally { Complete-E2EOutage $outage }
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

# With -Id the process whose users were just checked is deleted (#3389), never whichever one a fresh lookup of the name
# finds: another run could have made a process of that name since.
function Remove-E2EProcess([string]$Name, [string]$Org = $script:DefaultOrg, [string]$Id) {
    Assert-E2EName $Name
    if ($Id) {
        # The id must still be the process of that name: a mismatched pair never deletes an unrelated process.
        $proc = Invoke-E2ERest "_apis/work/processes/$Id" -Org $Org
        if ($proc.name -ne $Name) { throw "Process $Id in $Org is now named '$($proc.name)', not '$Name'; it is not deleted." }
        $id = $Id
    } else { $id = Get-E2EProcessId $Name $Org }
    if ($id) { Invoke-E2ERest "_apis/work/processes/$id" -Org $Org -Method DELETE | Out-Null }
}

# Projects come from the scratch project pool (E2EPool.ps1, #3342): deleted projects count toward the org's
# 1,000-project limit for about 28 days, so the harness never creates or deletes one. New-E2EProject takes a free
# pool project for label $Name, clears it and puts it on $Process, and returns it under its own name, amte2e-pool-NN:
# it is never renamed (#3366), so callers use the returned .name. Remove-E2EProject gives it back.
. (Join-Path $PSScriptRoot "E2EPool.ps1")

function New-E2EProject {
    param([Parameter(Mandatory)][string]$Name, [string]$Process = "amte2e-agile", [string]$Org = $script:DefaultOrg)
    # The pool's projects all derive from Agile; plain "Agile" (the old default) means the shared amte2e-agile.
    if ($Process -eq "Agile") { $Process = "amte2e-agile" }
    $p = Request-E2EPoolProject -Name $Name -Process $Process -Org $Org
    # The same checks as before #3366, on the project's own name: it answers by name, and WIQL accepts it.
    for ($i = 0; ; $i++) {
        try { Invoke-E2ERest "$($p.name)/_apis/wit/classificationnodes" -Org $Org | Out-Null; break }
        catch { Assert-E2EAvailable $_; if ($i -ge 19) { throw }; Wait-E2E -Seconds 3 -Kind Other }
    }
    Wait-E2EProjectInHierarchy $p.name $Org
    $p
}

# A WIQL query naming the project must be accepted ("not found in hierarchy" until then), as before #3366.
function Wait-E2EProjectInHierarchy([string]$Name, [string]$Org, [int]$Tries = 40, [int]$WaitSeconds = 3) {
    for ($i = 1; ; $i++) {
        try {
            Invoke-E2ERest "_apis/wit/wiql?`$top=1" -Org $Org -Method POST -Body @{ query = "SELECT [System.Id] FROM WorkItems WHERE [System.TeamProject] = '$($Name.Replace("'", "''"))'" } | Out-Null
            return
        }
        catch {
            Assert-E2EAvailable $_
            if ($i -ge $Tries) { throw "Project $Org/$Name answers by its name, but the work item store still did not know it after $($Tries * $WaitSeconds) seconds, so a migration would not find it." }
            Wait-E2E -Seconds $WaitSeconds -Kind Other
        }
    }
}

function Remove-E2EProject([string]$Name, [string]$Org = $script:DefaultOrg) {
    Reset-E2EPoolProject -Name $Name -Org $Org | Out-Null
}

# The one exception to the pool (#3342 FR-014): linkscope needs a work item that cannot be read, which only a deleted
# project gives (destroying the item removes its links too). Its 'gone' project is created and deleted here, in the
# source org only, which has room; each one counts toward that org's limit for about 28 days. No other scenario uses it.
$script:DisposableOrg = "nkdagility-adomt-source"
function Assert-E2EDisposable([string]$Name, [string]$Org, [switch]$Removing) {
    # Two projects are made and deleted each run, nothing else (#3342): linkscope's '*-gone' in the source org, and
    # wicore-fresh's '*-fresh' target in the target org (a migration into a brand-new project).
    $allowed = @{ 'nkdagility-adomt-source' = '-gone$'; 'nkdagility-adomt-target' = '-fresh$' }
    if (-not $allowed.ContainsKey($Org)) { throw "Refusing a disposable project in '$Org': only the test orgs may have one." }
    if ($Name -notmatch $allowed[$Org]) { throw "Refusing disposable project '$Name' in '$Org': only names matching '$($allowed[$Org])' are disposable there." }
    # A killed run's -fresh project is removed by a later proof's sweep, which runs without the flag (#3389, D-1 (a)):
    # only for a removal, and only once its run is at least 36 hours old, so no running proof's project qualifies.
    $leftover = $Removing -and $Org -eq 'nkdagility-adomt-target' -and ($age = Get-E2EDatedRunAge $Name -Least) -and $age.TotalHours -ge 36
    if ($Org -eq 'nkdagility-adomt-target' -and $env:AMTE2E_FRESH_PROJECTS -ne '1' -and -not $leftover) { throw "Refusing a new project in '$Org': set AMTE2E_FRESH_PROJECTS=1 to allow wicore-fresh's project." }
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
        catch { if ($i -ge 19) { throw }; Wait-E2E -Seconds 3 -Kind Other }
    }
}

# With -Id, exactly that project is deleted, and only while it still has the name $Name (the guard checks the name);
# without it, the project named $Name. Returns $true when it deleted one, $false when there was none.
function Remove-E2EDisposableProject([string]$Name, [string]$Org = $script:DefaultOrg, [string]$Id) {
    Assert-E2EDisposable $Name $Org -Removing
    $p = Get-E2EProjectOrNull $(if ($Id) { $Id } else { $Name }) $Org
    if (-not $p) { return $false }
    if ($p.name -ne $Name) { throw "Project $Id in $Org is now named '$($p.name)', not '$Name'; it is not deleted." }
    Wait-E2EOperation (Invoke-E2ERest "_apis/projects/$($p.id)" -Org $Org -Method DELETE) | Out-Null
    $true
}

# Every project of the org, page by page (#3389 FR-006): one $top=500 read hid every project past the 500th, so a
# full org's leftovers were never seen. -StateFilter deleted reads the recycle bin. A short page is the last one.
$script:PageSize = 500
function Get-E2EProjectList([string]$Org = $script:DefaultOrg, [string]$StateFilter) {
    $filter = if ($StateFilter) { "stateFilter=$StateFilter&" } else { "" }
    for ($skip = 0; ; $skip += $script:PageSize) {
        $page = @((Invoke-E2ERest "_apis/projects?$filter`$top=$($script:PageSize)&`$skip=$skip" -Org $Org).value | Where-Object { $null -ne $_ })
        $page
        if ($page.Count -lt $script:PageSize) { break }
    }
}

# -Prefix selects one issue's scratch objects (for example "amt3242-"); it must itself pass Assert-E2EName.
# A project being deleted can be listed for a moment without a name, so a nameless entry is skipped.
# The processes listing has no paging: Azure DevOps returns every process in one reply.
function Get-E2EProjects([string]$Org = $script:DefaultOrg, [string]$Prefix = $script:Prefix) { Assert-E2EName $Prefix; Get-E2EProjectList -Org $Org | Where-Object { $_.name -and $_.name.StartsWith($Prefix) } }
function Get-E2EProcesses([string]$Org = $script:DefaultOrg, [string]$Prefix = $script:Prefix) { Assert-E2EName $Prefix; (Invoke-E2ERest "_apis/work/processes" -Org $Org).value | Where-Object { $_.name.StartsWith($Prefix) } }

# How long ago a dated run started (#3389), or $null when the name carries no run date. proof.ps1's run ids start with
# MMddHHmm (local time) and Test-E2EPool.ps1's add a counter, so amte2e-<item>-p<MMddHHmm>... dates its run; the match
# is anchored, so amte2e-3389b-... and amte2e-pool-NN never match. The year is not in the id, so the latest year that
# puts the date no more than 26 hours ahead is taken: next year (1 Jan read on 31 Dec by a machine behind), else this
# year (a date up to 26 hours ahead is another machine's time zone: a negative age), else last year.
# The date is the creating machine's local time, and machines' clocks differ by up to 26 hours (UTC-12 to UTC+14), so
# -Least gives the least the run can really have aged: 26 hours less. Deciding to delete uses -Least, so a live run on
# a machine in any time zone is never read as old (#3389).
$script:DatedRun = '^amte2e-(?<item>\d+)-p(?<run>\d{8})'
$script:ClockSpread = [timespan]::FromHours(26)
function Get-E2EDatedRunAge([string]$Name, [datetime]$Now = (Get-Date), [switch]$Least) {
    if ($Name -notmatch $script:DatedRun) { return $null }
    $run = $Matches.run
    foreach ($year in ($Now.Year + 1), $Now.Year, ($Now.Year - 1)) {
        $at = [datetime]::MinValue
        # 29 February does not exist in every year, so each year is parsed on its own.
        if (-not [datetime]::TryParseExact("$year$run", 'yyyyMMddHHmm', [Globalization.CultureInfo]::InvariantCulture, 'None', [ref]$at)) { continue }
        if ($at -le $Now + $script:ClockSpread) { return $(if ($Least) { $Now - $at - $script:ClockSpread } else { $Now - $at }) }
    }
    $null
}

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
    Assert-E2EToken
    $sep = if ($u.Query) { "&" } else { "?" }
    $response = Invoke-WebRequest -Uri "$($u.GetLeftPart([UriPartial]::Query))$sep`api-version=7.1" -Headers $script:Headers
    [byte[]]$response.RawContentStream.ToArray()
}

Export-ModuleMember -Function *-E2E*, Initialize-E2E, Assert-E2EName, Get-E2EPoolInventory
