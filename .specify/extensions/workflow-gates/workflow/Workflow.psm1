# The engineering Definition of Workflow, run as code.
# Board adapters, policy checks, the policy-checked state move, and the manager (pulls, auto-advance, watchdog, attention).
Set-StrictMode -Version Latest

$script:MoveMarker = 'nkda-move'
$script:StoreRoot = $null  # set by Get-WorkflowConfig; unset, board state is read from the current folder's checkout

# ---------------------------------------------------------------- configuration

# The WIP count of a state: a parent and its items share one slot, so an item that has a parent is not counted (#176).
function Get-WipCount {
    param([object[]]$Items, [string]$State)
    @($Items | Where-Object { $_.state -eq $State -and -not ($_ -is [System.Collections.IDictionary] -and $_.Contains('parent') -and $_['parent']) }).Count
}
function Get-WorkflowConfig {
    param([string]$Root = '.')
    $script:StoreRoot = $Root
    $repoCfg = Join-Path $Root '.specify/memory/workflow.json'
    $path = if (Test-Path $repoCfg) { $repoCfg } else { Join-Path $PSScriptRoot 'workflow.default.json' }
    $cfg = Get-Content $path -Raw | ConvertFrom-Json -AsHashtable
    $cfg['order'] = $cfg.orderAfterMerge  # Validating always follows merge and release: an outcome is read after release.
    $bad = @(Get-WorkflowConfigProblem $cfg)
    if ($bad.Count) { throw "$path is not a valid workflow: $($bad -join '; ')" }
    $cfg
}

# The four categories are the core; the states are the repo's own. Every category has at least one state,
# Completed and Removed exactly one each, and every state names one of the four.
$script:Categories = 'Proposed', 'In Progress', 'Completed', 'Removed'
function Get-WorkflowConfigProblem($Config) {
    $states = @($Config.states)
    foreach ($s in $states) { if ("$($s['category'])" -notin $script:Categories) { "state '$($s.name)' has no category of the four (it says '$($s['category'])')" } }
    foreach ($c in $script:Categories) {
        $n = @($states | Where-Object { $_['category'] -eq $c }).Count
        if ($n -eq 0) { "no state is in the $c category" }
        elseif ($c -in 'Completed', 'Removed' -and $n -gt 1) { "the $c category has $n states; it must have exactly one" }
    }
    if (-not @($Config.order).Count) { 'the state order is empty' }
    foreach ($o in @($Config.order)) { if ($o -notin $states.name) { "the order names '$o', which is not a state" } }
    # operatorOnly: commands only the operator runs. Each entry has a name and at least one match glob.
    if ($Config -is [hashtable] -and $Config.ContainsKey('operatorOnly')) {
        foreach ($e in @($Config.operatorOnly)) {
            if (-not ($e -is [hashtable]) -or -not "$($e['name'])") { "an operatorOnly entry has no name" }
            elseif (-not @($e['match'] | Where-Object { "$_" }).Count) { "the operatorOnly entry '$($e['name'])' has no match" }
            # allowWhenApproved (optional, true or false): a `specify workflow resume` it matches is allowed once board
            # state holds the approval for the gate the run is paused at.
            elseif ($e.ContainsKey('allowWhenApproved') -and $e['allowWhenApproved'] -isnot [bool]) { "the operatorOnly entry '$($e['name'])' has an allowWhenApproved that is not true or false" }
        }
    }
    # buildCommands (optional): the repo's own build, test and end-to-end commands the guard treats as a build run,
    # each a regular expression, as a list of strings. Default: none.
    if ($Config -is [hashtable] -and $Config.ContainsKey('buildCommands')) {
        $bc = $Config['buildCommands']
        if ($null -eq $bc -or $bc -is [string] -or -not ($bc -is [System.Collections.IEnumerable])) { 'buildCommands is not a list of strings' }
        else { foreach ($b in @($bc)) { if ($b -isnot [string] -or -not $b.Trim()) { 'buildCommands has an entry that is not a non-empty string' } } }
    }
}
# The repo's own build-command patterns (buildCommands in its workflow.json); none by default.
function Get-BuildCommands($Config) { if ($Config -is [hashtable] -and $Config.ContainsKey('buildCommands') -and $Config['buildCommands']) { @($Config['buildCommands'] | Where-Object { $_ -is [string] -and $_.Trim() }) } else { @() } }
# The operatorOnly entry a command matches (case-insensitive wildcards, on the whole command or any part of a chain), or $null.
function Get-OperatorOnlyMatch($Config, [string]$Command) {
    if (-not ($Config -is [hashtable]) -or -not $Config.ContainsKey('operatorOnly') -or -not "$Command".Trim()) { return $null }
    $parts = @($Command) + @($Command -split '[|;&\r\n]+' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    foreach ($e in @($Config.operatorOnly)) {
        foreach ($g in @($e['match'])) { if ($parts | Where-Object { $_ -like "$g" }) { return $e } }
    }
    $null
}
function Get-CategoryState($Config, [string]$Category) { @($Config.states | Where-Object { $_['category'] -eq $Category } | ForEach-Object { $_.name }) | Select-Object -First 1 }
function Get-EntryState($Config) { @($Config.order)[0] }
function Test-StateFlag($Config, [string]$State, [string]$Flag) { $d = $Config.states | Where-Object { $_.name -eq $State } | Select-Object -First 1; [bool]($d -and $d.ContainsKey($Flag) -and $d[$Flag]) }
function Test-IsFinished($Config, [string]$State) { $d = $Config.states | Where-Object { $_.name -eq $State } | Select-Object -First 1; [bool]($d -and $d['category'] -in 'Completed', 'Removed') }

# The position of a state in an order, whatever the case of its name (a board's "building" is the order's "Building"); -1 if absent.
function Get-StateIndex($Order, [string]$State) { $o = @($Order); for ($k = 0; $k -lt $o.Count; $k++) { if ("$($o[$k])" -ieq $State) { return $k } }; -1 }

function Test-IsParent($Item) { $Item.ContainsKey('children') -and @($Item.children).Count -gt 0 }

function Get-ItemOrder($Config, $Item) {
    # An item of a parent skips the states in childSkips: the parent's one spec covers it. The states it keeps before Building
    # (Refined, Specified) it inherits when the parent reaches them (Move-WorkItem). A parent goes from Building to Closed once all its items are finished.
    # A type may skip states (typeSkips in workflow.json). By default none does: a Bug is validated on the released work too.
    $skip = if ($Config.ContainsKey('typeSkips') -and $Item.type -and $Config.typeSkips.ContainsKey("$($Item.type)")) { @($Config.typeSkips["$($Item.type)"]) } else { @() }
    if ($Item -is [System.Collections.IDictionary] -and $Item.Contains('parent') -and $Item['parent'] -and $Config.ContainsKey('childSkips')) { @($Config.order | Where-Object { $_ -notin @($Config.childSkips) -and $_ -notin $skip }) }
    elseif ((Test-IsParent $Item) -and $Config.ContainsKey('parentOrder')) { $Config.parentOrder }
    else { @($Config.order | Where-Object { $_ -notin $skip }) }
}
function Test-InReviewOrPast($Config, $Item) {
    # A state the item's route skips (a Bug in Validating) is placed by the full order.
    $order = @(Get-ItemOrder $Config $Item)
    if ((Get-StateIndex $order 'In review') -lt 0 -or (Get-StateIndex $order "$($Item.state)") -lt 0) { $order = @($Config.order) }
    $ri = Get-StateIndex $order 'In review'
    $ri -ge 0 -and (Get-StateIndex $order "$($Item.state)") -ge $ri
}
function Test-ReadyByItems($Config, $Item) {
    # A parent whose route has no In review: its work package is ready by its items, never by its own move.
    (Test-IsParent $Item) -and (Get-StateIndex @(Get-ItemOrder $Config $Item) 'In review') -lt 0
}
function Get-ParentPackageProblems($Config, $Adapter, $Parent, [string]$Body) {
    # The items of the work package are the parent's items the pull request names ('Refs #n'): each is in In review or
    # past it.
    $named = @([regex]::Matches($Body, '(?i)\brefs?\s+#(\d+)\b') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)
    $mine = @(@($Parent.children) | ForEach-Object { "$_" } | Where-Object { $_ -in $named })
    if (-not $mine.Count) { return @("the pull request names none of #$($Parent.id)'s items: add 'Refs #n' for each item in this work package") }
    @(foreach ($n in $mine) {
        $it = & $Adapter.GetItem $n
        if (-not $it) { "#$n could not be read" }
        elseif (-not (Test-InReviewOrPast $Config $it)) { "#$n is in $($it.state), not In review or past it" }
    })
}
function Get-EvidenceItem($Item, $Adapter, [string]$Root = '.') {
    # An item of a parent has no spec of its own: unless it has its own record, its evidence is its parent's.
    if (-not ($Item -is [System.Collections.IDictionary] -and $Item.Contains('parent') -and $Item['parent'])) { return $Item }
    if (Test-Path (Get-ItemRecordPath (Get-ItemRoot $Item $Root) $Item.id)) { return $Item }
    $p = & $Adapter.GetItem $Item['parent']
    if ($p) { $p } else { $Item }
}

# A parent has one spec, covering every item under it, and the operator approves it once: its items never have specs of
# their own. Why this spec may not be written or shown for the item, or $null: the item has a parent, or it is a parent
# and an unfinished item under it is not named (#n) in the spec's text.
function Get-OneSpecProblem($Config, $Adapter, $Id, [string]$SpecText) {
    $item = & $Adapter.GetItem $Id
    if (-not ($item -is [System.Collections.IDictionary])) { return $null }
    if ($item.Contains('parent') -and $item['parent']) { return "#$Id is part of #$($item['parent']), whose one spec covers every item under it: put this in #$($item['parent'])'s spec" }
    if (-not $PSBoundParameters.ContainsKey('SpecText') -or -not (Test-IsParent $item)) { return $null }
    $missing = @(foreach ($c in @($item.children)) { if ($SpecText -notmatch "#$c\b") { $k = & $Adapter.GetItem $c; if (-not $k -or -not (Test-IsFinished $Config "$($k.state)")) { "#$c" } } })
    if ($missing.Count) { "#$Id's spec covers every item under it, and it does not name $($missing -join ', ')" } else { $null }
}
# Whether the item is a parent or an item of one: its small spec changes are shown to the operator once, after the last package.
function Test-InBatch($Adapter, $Id) {
    $i = & $Adapter.GetItem $Id
    $i -is [System.Collections.IDictionary] -and (($i.Contains('parent') -and [bool]$i['parent']) -or (Test-IsParent $i))
}
# Whether the app last said Auto-fix is on for this pull request, in this checkout's chats: the answer of its own Auto-fix
# or pull request status tool, or the event it sends while it watches one. $null when no transcript is here.
function Test-AutoFixOn([string]$Root = '.', [string]$Repo, [int]$Number) {
    $dirs = if ($env:NKDA_TRANSCRIPT_DIR) { @($env:NKDA_TRANSCRIPT_DIR) } else {
        $top = git -C $Root rev-parse --show-toplevel 2>$null
        $mangled = ([IO.Path]::GetFullPath($(if ($top) { $top } else { $Root }))) -replace '[:\\/.]', '-'
        @(Get-ChildItem $HOME -Directory -Force -Filter '.*' -ErrorAction SilentlyContinue | ForEach-Object { Join-Path $_.FullName "projects/$mangled" })
    }
    $files = @($dirs | Where-Object { Test-Path $_ } | ForEach-Object { Get-ChildItem $_ -Filter *.jsonl -File })
    if (-not $files.Count) { return $null }
    $on = $false; $at = ''
    $name = [regex]::Escape("$Repo#$Number") + '\b'
    foreach ($f in $files) {
        $ids = [Collections.Generic.HashSet[string]]::new()
        foreach ($l in [IO.File]::ReadLines($f.FullName)) {
            $isCall = $l.Contains('mcp__ccd_pr__'); $isEvent = $l.Contains('<ci-monitor-event>')
            if (-not $isCall -and -not $isEvent -and -not ($ids.Count -and $l.Contains('tool_result'))) { continue }
            try { $e = $l | ConvertFrom-Json -Depth 99 -DateKind String } catch { continue }
            $when = if ($e.PSObject.Properties['timestamp']) { "$($e.timestamp)" } else { '' }
            $c = if ($e.PSObject.Properties['message'] -and $e.message) { $e.message.content } else { $null }
            $says = $null
            if ($e.type -eq 'assistant') { foreach ($b in @($c)) { if ($b.type -eq 'tool_use' -and "$($b.name)" -match '^mcp__ccd_pr__(set_monitor|get_status)$') { [void]$ids.Add("$($b.id)") } }; continue }
            if ($e.type -ne 'user') { continue }
            foreach ($b in @($c)) {
                $t = $null
                if ($b -is [string]) { $t = $b } elseif ($b.type -eq 'text') { $t = "$($b.text)" }
                if ($null -ne $t) { if ($t -match "^\s*(?:<system-reminder>(?s:.*?)</system-reminder>\s*)*<ci-monitor-event>[^\n]*is watching $([regex]::Escape($Repo)) PR #$Number\b") { $says = $true }; continue }
                if ($b.type -ne 'tool_result' -or -not $ids.Remove("$($b.tool_use_id)")) { continue }
                $r = if ($b.content -is [string]) { $b.content } else { (@($b.content) | ForEach-Object { "$($_.text)" }) -join "`n" }
                if ($r -match "Auto-fix is (now )?(?<s>on|off) for $name") { $says = $Matches['s'] -eq 'on' }
                else {
                    $j = try { $r | ConvertFrom-Json -ErrorAction Stop } catch { $null }
                    if ($j -and $j.PSObject.Properties['pr'] -and $j.pr -and "$($j.pr.repo)#$($j.pr.number)" -eq "$Repo#$Number" -and $j.PSObject.Properties['monitor']) { $says = [bool]$j.monitor.auto_fix }
                }
            }
            if ($null -ne $says -and [string]::CompareOrdinal($when, $at) -ge 0) { $on = $says; $at = $when }
        }
    }
    $on
}

function Get-StateDef($Config, [string]$Name) {
    $s = $Config.states | Where-Object { $_.name -eq $Name } | Select-Object -First 1
    if (-not $s) { throw "Unknown state '$Name'." }
    $s
}

# ---------------------------------------------------------------- board adapters
# An adapter is a hashtable of scriptblocks:
#   GetItems() -> items;  GetItem(id) -> item;  SetState(item, state);  AddComment(item, text);  GetPrState(item) -> 'MERGED' | 'OPEN' | 'CLOSED' | $null
# An item: id, title, type, state, tags (array), createdAt, comments (array of @{at; body}), body, pr

function New-FileBoardAdapter {
    param([Parameter(Mandatory)][string]$Path)
    $load = { (Get-Content $Path -Raw | ConvertFrom-Json -AsHashtable) }.GetNewClosure()
    $save = { param($b) $b | ConvertTo-Json -Depth 10 | Set-Content $Path -Encoding utf8 }.GetNewClosure()
    @{
        Name       = 'file'
        GetItems   = { (& $load).items }.GetNewClosure()
        GetItem    = { param($id) (& $load).items | Where-Object { "$($_.id)" -eq "$id" } | Select-Object -First 1 }.GetNewClosure()
        SetState   = { param($item, $state) $b = & $load; ($b.items | Where-Object { "$($_.id)" -eq "$($item.id)" }).state = $state; & $save $b }.GetNewClosure()
        AddComment = { param($item, $text) $b = & $load; $i = $b.items | Where-Object { "$($_.id)" -eq "$($item.id)" }; if (-not $i.comments) { $i.comments = @() }; $i.comments = @($i.comments) + @(@{ at = (Get-Date).ToUniversalTime().ToString('o'); body = $text }); & $save $b }.GetNewClosure()
        GetPrState = { param($item) if ($item.pr) { $item.pr.state } else { $null } }.GetNewClosure()
        SetTag     = { param($item, $tag, [bool]$on) $b = & $load; $i = $b.items | Where-Object { "$($_.id)" -eq "$($item.id)" }; $t = @($i.tags | Where-Object { $_ -ne $tag }); if ($on) { $t += $tag }; $i.tags = $t; & $save $b }.GetNewClosure()
    }
}

function New-GitHubBoardAdapter {
    # State is the issue's built-in Status (state labels are hard denied). StatusNames maps a workflow state to the
    # Status option that holds it; a state not listed uses its own name. An issue whose Status names no workflow
    # state is read as Proposed, with that Status kept as oldStatus for adoption.
    param([string]$Repo, [hashtable]$StatusNames = @{}, [string[]]$States = @(), [string]$StateField, [hashtable]$CategoryStatus = @{}, [hashtable]$StateCategory = @{},
        [string]$EntryState = 'Proposed', [string]$DoneState = 'Closed', [string]$RemovedState = 'Removed')
    $nwo = if ($Repo) { $Repo } else { (gh repo view --json nameWithOwner | ConvertFrom-Json).nameWithOwner }
    $owner, $name = $nwo -split '/'
    $r = @('-R', $nwo)
    $toStatus = { param($state) if ($StatusNames.ContainsKey($state)) { $StatusNames[$state] } else { $state } }.GetNewClosure()
    $fromStatus = { param($status) foreach ($s in $States) { if ((& $toStatus $s) -eq $status) { return $s } }; $null }.GetNewClosure()
    $statusOf = {
        param([int[]]$numbers)
        $map = @{}
        foreach ($chunk in ($numbers | ForEach-Object -Begin { $b = @() } -Process { $b += $_; if ($b.Count -eq 50) { , $b; $b = @() } } -End { if ($b) { , $b } })) {
            $fields = ($chunk | ForEach-Object { "i$($_): issue(number:$_){number status{name} issueFieldValues(first:30){nodes{... on IssueFieldSingleSelectValue{name field{... on IssueFieldSingleSelect{name}}}}}}" }) -join ' '
            $raw = gh api graphql -f query="{repository(owner:`"$owner`",name:`"$name`"){$fields}}" 2>&1
            # A failed read (rate limit, bad token) must stop the caller, never stand in for Proposed (#201).
            if ($LASTEXITCODE -ne 0) { throw "board read failed: $(@($raw) -join ' ')" }
            $res = $raw | ConvertFrom-Json
            if (-not $res.data -or -not $res.data.repository) { throw "board read failed: $(@($res.errors | ForEach-Object { $_.message }) -join '; ')" }
            foreach ($p in $res.data.repository.PSObject.Properties) { if ($p.Value) {
                $fv = if ($StateField) { @($p.Value.issueFieldValues.nodes | Where-Object { $_.field -and $_.field.name -eq $StateField } | ForEach-Object { $_.name }) | Select-Object -First 1 } else { $null }
                $map[[int]$p.Value.number] = @{ status = $p.Value.status.name; field = $fv } } }
        }
        $map
    }.GetNewClosure()
    $toItem = {
        param($i, $st)
        $status = if ($st) { $st.status } else { $null }
        $state = if ($StateField) { if ($st -and $st.field -in $States) { $st.field } else { $null } } else { & $fromStatus $status }
        @{
            id        = $i.number
            title     = $i.title
            type      = if ($i.PSObject.Properties['issueType'] -and $i.issueType) { $i.issueType.name } else { $null }
            state     = if ($state) { $state } elseif ($i.state -eq 'CLOSED') { $DoneState } else { $EntryState }
            oldStatus = if ($state) { $null } else { $status }
            status    = $status
            stateSet  = [bool]$state -or $i.state -eq 'CLOSED'
            tags      = @($i.labels | ForEach-Object { $_.name })
            createdAt = $i.createdAt
            body      = $i.body
            comments  = @($i.comments | ForEach-Object { @{ at = $_.createdAt; body = $_.body; author = $_.author.login } })
            pr        = $null
        }
    }.GetNewClosure()
    $fields = 'number,title,labels,body,createdAt,comments,state,issueType'
    # The open items are read once and kept for a minute: a pass or a status report asks for them many times, and each
    # read lists every open issue (#185). Any state change through SetState drops the copy.
    $cache = @{ at = $null; items = $null; parentsWarning = $null }
    @{
        Name       = 'github'
        # The warning the last read of the items gave about parents, or $null (status.ps1 prints it with its wip line).
        ParentsWarning = { $cache.parentsWarning }.GetNewClosure()
        GetItems   = {
            if ($cache.items -and $cache.at -and ((Get-Date) - $cache.at).TotalSeconds -lt 60) { return $cache.items }
            $list = @(gh issue list @r --state open --limit 5000 --json $fields | ConvertFrom-Json)
            if ($LASTEXITCODE -ne 0) { throw 'gh issue list failed' }
            if ($list.Count -ge 5000) { throw 'more than 5000 open issues; the inventory would be incomplete' }
            $st = if ($list) { & $statusOf @($list | ForEach-Object { [int]$_.number }) } else { @{} }
            $items = @($list | ForEach-Object { & $toItem $_ $st[[int]$_.number] })
            # Each item's parent, so the WIP count treats a parent and its items as one slot (an item of a parent
            # counted on its own filled Building and stopped a WP moving in). A failed read leaves parents unset and says so on stderr.
            $par = @{}; $after = $null; $cache.parentsWarning = $null
            do {
                $cur = if ($after) { ", after:`"$after`"" } else { '' }
                $raw = gh api graphql -f query="{repository(owner:`"$owner`",name:`"$name`"){issues(states:OPEN,first:100$cur){pageInfo{hasNextPage endCursor} nodes{number parent{number}}}}}" 2>&1
                $why = if ($LASTEXITCODE -ne 0 -or -not $raw) { if ($raw) { "$(@($raw) -join ' ')".Trim() } else { 'no answer from gh' } } else { $null }
                $pg = $null
                if (-not $why) { try { $res = "$(@($raw) -join "`n")" | ConvertFrom-Json; $pg = $res.data.repository.issues; if (-not $pg) { $why = "$(@($res.errors | ForEach-Object { $_.message }) -join '; ')" } } catch { $why = "unreadable answer: $_" } }
                if ($why) { $cache.parentsWarning = "parents could not be read: $why; WIP counts every item"; [Console]::Error.WriteLine($cache.parentsWarning); $par = @{}; break }
                foreach ($n in @($pg.nodes)) { if ($n.parent) { $par[[int]$n.number] = [int]$n.parent.number } }
                $after = if ($pg.pageInfo.hasNextPage) { $pg.pageInfo.endCursor } else { $null }
            } while ($after)
            foreach ($it in $items) { if ($par.ContainsKey([int]$it.id)) { $it.parent = $par[[int]$it.id] } }
            $cache.items = $items; $cache.at = Get-Date
            $items
        }.GetNewClosure()
        GetItem    = {
            param($id)
            $i = gh issue view $id @r --json $fields | ConvertFrom-Json
            # No issue by that number (a pull request, or none at all): there is no item.
            if ($LASTEXITCODE -ne 0 -or -not $i) { return $null }
            $it = & $toItem $i (& $statusOf @([int]$id))[[int]$id]
            $it.children = @(gh api "repos/$nwo/issues/$id/sub_issues" --jq '.[].number' 2>$null | Where-Object { $_ })
            $par = gh api "repos/$nwo/issues/$id/parent" --jq '.number' 2>$null; if ($LASTEXITCODE -eq 0 -and $par) { $it.parent = [int]$par }
            $it
        }.GetNewClosure()
        # The state and the parent of many items in one read, by number: a read of each takes 2 seconds. A number with no
        # item has no entry. A failed read throws.
        GetStates  = {
            param([string[]]$ids)
            $out = @{}; $want = @($ids | Where-Object { $_ -match '^\d+$' -and [int]$_ -gt 0 } | Select-Object -Unique)
            for ($at = 0; $at -lt $want.Count; $at += 50) {
                $q = ($want[$at..([Math]::Min($at + 50, $want.Count) - 1)] | ForEach-Object { "i$($_): issueOrPullRequest(number:$_){... on Issue{number title state parent{number} status{name} issueFieldValues(first:30){nodes{... on IssueFieldSingleSelectValue{name field{... on IssueFieldSingleSelect{name}}}}}}}" }) -join ' '
                # One number with no item makes gh fail, with the others still in its answer.
                $raw = gh api graphql -f query="{repository(owner:`"$owner`",name:`"$name`"){$q}}" 2>$null
                $res = try { (@($raw) -join "`n") | ConvertFrom-Json } catch { $null }
                $data = if ($res -and $res.PSObject.Properties['data'] -and $res.data) { $res.data.repository }
                if (-not $data) { throw 'board read failed: the states of the items could not be read' }
                if ($res.PSObject.Properties['errors'] -and @($res.errors | Where-Object { "$($_.type)" -ne 'NOT_FOUND' }).Count) { throw "board read failed: $(@($res.errors | ForEach-Object { $_.message }) -join '; ')" }
                foreach ($p in $data.PSObject.Properties) {
                    $i = $p.Value; if (-not $i -or -not $i.PSObject.Properties['number']) { continue }
                    $fv = if ($StateField) { @($i.issueFieldValues.nodes | Where-Object { $_.PSObject.Properties['field'] -and $_.field -and $_.field.name -eq $StateField } | ForEach-Object { $_.name }) | Select-Object -First 1 }
                    $s = if ($StateField) { if ($fv -in $States) { $fv } } elseif ($i.status) { & $fromStatus $i.status.name }
                    $out["$($i.number)"] = @{ id = $i.number; state = $(if ($s) { $s } elseif ($i.state -eq 'CLOSED') { $DoneState } else { $EntryState }); parent = $(if ($i.parent) { [int]$i.parent.number }) }
                }
            }
            $out
        }.GetNewClosure()
        # The built-in Status a state is shown as: the state's category, unless the state is listed by name.
        StatusFor  = { param($state) if (-not $StateField) { & $toStatus $state } elseif ($CategoryStatus.ContainsKey($state)) { $CategoryStatus[$state] } else { $CategoryStatus[$StateCategory[$state]] } }.GetNewClosure()
        SetState   = {
            param($item, $state)
            $cache.items = $null
            # With a state field, the built-in Status shows the state's category (a state listed by name overrides it).
            $want = if (-not $StateField) { & $toStatus $state } elseif ($CategoryStatus.ContainsKey($state)) { $CategoryStatus[$state] } else { $CategoryStatus[$StateCategory[$state]] }
            $q = gh api graphql -f query="{repository(owner:`"$owner`",name:`"$name`"){issue(number:$($item.id)){id} planningStatuses(first:50){nodes{id name}} issueFields(first:30){nodes{... on IssueFieldSingleSelect{id name options{id name}}}}}}" | ConvertFrom-Json
            if ($StateField) {
                $f = @($q.data.repository.issueFields.nodes | Where-Object { $_.name -eq $StateField }) | Select-Object -First 1
                if (-not $f) { throw "the repo has no issue field named '$StateField'" }
                $oid = @($f.options | Where-Object { $_.name -eq $state } | ForEach-Object { $_.id }) | Select-Object -First 1
                if (-not $oid) { throw "'$StateField' has no option named '$state'" }
                $fr = gh api graphql -f query="mutation{setIssueFieldValue(input:{issueId:`"$($q.data.repository.issue.id)`",issueFields:[{fieldId:`"$($f.id)`",singleSelectOptionId:`"$oid`"}]}){clientMutationId}}"
                if ($LASTEXITCODE -ne 0 -or "$fr" -match '"errors"') { throw "setting $StateField failed: $fr" }
            }
            $sid = @($q.data.repository.planningStatuses.nodes | Where-Object { $_.name -eq $want } | ForEach-Object { $_.id }) | Select-Object -First 1
            if (-not $sid) { throw "the repo has no Status named '$want'; add it in the repo's settings" }
            $res = gh api graphql -f query="mutation{setIssueStatus(input:{issueId:`"$($q.data.repository.issue.id)`",statusId:`"$sid`"}){clientMutationId}}"
            if ($LASTEXITCODE -ne 0 -or "$res" -match '"errors"') { throw "setting Status failed: $res" }
            if ($state -eq $DoneState) { gh issue close $item.id @r --reason completed | Out-Null; if ($LASTEXITCODE -ne 0) { throw "closing #$($item.id) failed" } }
            if ($state -eq $RemovedState) { gh issue close $item.id @r --reason 'not planned' | Out-Null; if ($LASTEXITCODE -ne 0) { throw "closing #$($item.id) failed" } }
        }.GetNewClosure()
        GetStatuses = { (gh api graphql -f query="{repository(owner:`"$owner`",name:`"$name`"){planningStatuses(first:50){nodes{name}}}}" | ConvertFrom-Json).data.repository.planningStatuses.nodes.name }.GetNewClosure()
        ToStatus   = $toStatus
        AddComment = { param($item, $text) gh issue comment $item.id @r --body $text | Out-Null; if ($LASTEXITCODE -ne 0) { throw "commenting on #$($item.id) failed" } }.GetNewClosure()
        SetTag     = { param($item, $tag, [bool]$on) gh label create $tag @r --force | Out-Null; if ($on) { gh issue edit $item.id @r --add-label $tag | Out-Null } else { gh issue edit $item.id @r --remove-label $tag | Out-Null } }.GetNewClosure()
        GetPrState = {
            # The item's own pull requests: those whose description links it (Closes/Fixes/Resolves/Refs #id), never one
            # that only mentions it. An open one on the item's own branch (topic/<id>-...) means its work is not merged
            # yet; otherwise one merged is enough.
            param($item)
            $prs = @(gh pr list @r --state all --search "$($item.id) in:body" --json number,state,body,headRefName --limit 50 | ConvertFrom-Json |
                Where-Object { "$($_.body)" -match "(?i)\b(close[sd]?|fix(e[sd])?|resolve[sd]?|refs?)\s+#$($item.id)\b" })
            if (-not $prs) { return $null }
            if ($prs | Where-Object { $_.state -eq 'OPEN' -and $_.headRefName -like "topic/$($item.id)-*" }) { return 'OPEN' }
            if ($prs | Where-Object { $_.state -eq 'MERGED' }) { return 'MERGED' }
            if ($prs | Where-Object { $_.state -eq 'OPEN' }) { return 'OPEN' }
            'CLOSED'
        }.GetNewClosure()
        GetPr      = {
            # The open pull request on the item's own branch (topic/<id>-...), with whether it is a draft and its
            # description; $null when there is none. A failed read throws, so a check never takes it for no PR.
            param($item)
            $raw = gh pr list @r --state open --json number,state,isDraft,body,headRefName --limit 100 2>$null
            if ($LASTEXITCODE -ne 0) { throw "could not read the pull requests for #$($item.id)" }
            $pr = @($raw | ConvertFrom-Json | Where-Object { $_.headRefName -like "topic/$($item.id)-*" }) | Select-Object -First 1
            if ($pr) { @{ number = $pr.number; state = $pr.state; isDraft = [bool]$pr.isDraft; body = "$($pr.body)" } } else { $null }
        }.GetNewClosure()
    }
}
function Get-BoardAdapter {
    param($Config, [string]$Root = '.')
    $ad = Get-RawBoardAdapter $Config $Root
    # itemTypes in workflow.json maps the repo's own item types to the workflow's three (Bug, Product Backlog Item,
    # Feedback), for example { "Feature": "Product Backlog Item" }: every script then reads the mapped type.
    $map = if ($Config -is [System.Collections.IDictionary] -and $Config.ContainsKey('itemTypes') -and $Config.itemTypes) { $Config.itemTypes } else { $null }
    if ($map -and $map.Count) {
        $getItems = $ad.GetItems; $getItem = $ad.GetItem
        $conv = { param($i) if ($i -and $i.type -and $map.ContainsKey("$($i.type)")) { $i.type = "$($map["$($i.type)"])" }; $i }.GetNewClosure()
        $ad.GetItems = { @(& $getItems) | ForEach-Object { & $conv $_ } }.GetNewClosure()
        $ad.GetItem = { param($id) & $conv (& $getItem $id) }.GetNewClosure()
    }
    $ad
}
function Get-RawBoardAdapter($Config, [string]$Root = '.') {
    switch ($Config.board.adapter) {
        'file'   { New-FileBoardAdapter -Path (Join-Path $Root $Config.board.path) }
        'github' {
            $b = $Config.board
            $sn = if ($b.ContainsKey('statusNames') -and $b.statusNames) { $b.statusNames } else { @{} }
            $cs = if ($b.ContainsKey('categoryStatus') -and $b.categoryStatus) { $b.categoryStatus } else { @{} }
            $sc = @{}; foreach ($s in $Config.states) { $sc[$s.name] = $s.category }
            New-GitHubBoardAdapter -Repo $b['repo'] -StatusNames $sn -States @($Config.states | ForEach-Object { $_.name }) -StateField $b['stateField'] -CategoryStatus $cs -StateCategory $sc `
                -EntryState (Get-EntryState $Config) -DoneState (Get-CategoryState $Config 'Completed') -RemovedState (Get-CategoryState $Config 'Removed')
        }
        default  { throw "Unknown board adapter '$($Config.board.adapter)'." }
    }
}

# ---------------------------------------------------------------- evidence and checks

function Get-ItemFolder([string]$Root = '.', $Id) {
    # The item's folder: specs/<issue>-<name>/ (Spec Kit's feature-folder layout, numbered by the issue). $null if none yet.
    Get-ChildItem (Join-Path $Root 'specs') -Directory -Filter "$Id-*" -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty FullName
}

function Get-ItemRecordPath([string]$Root = '.', $Id) {
    # The item's record: specs/<issue>-<name>/item.md. An older record at .specify/wkr/<issue>.md is still read.
    $folder = Get-ItemFolder $Root $Id
    if ($folder) { return (Join-Path $folder 'item.md') }
    $legacy = Join-Path $Root ".specify/wkr/$Id.md"
    if (Test-Path $legacy) { return $legacy }
    Join-Path $Root "specs/$Id/item.md"
}

# ---------------------------------------------------------------- item documents: files or issue artifacts
# A repo chooses where an item's documents are kept, with "itemDocs" in its workflow.json:
#   "files" (the default): specs/<issue>-<name>/ is committed on the branch and removed before the PR is ready;
#   "artifacts": specs/<issue>-<name>/ is a local working copy, not in git, and each file in it is published as a
#                Markdown artifact on the item's issue, which is the record the checks read.

function Get-ItemDocsMode([string]$Root = '.') {
    $p = Join-Path $Root '.specify/memory/workflow.json'
    if (-not (Test-Path $p)) { return 'files' }
    $c = Get-Content $p -Raw | ConvertFrom-Json
    if ($c.PSObject.Properties['itemDocs'] -and "$($c.itemDocs)" -eq 'artifacts') { 'artifacts' } else { 'files' }
}

function Get-ItemDocsRepoArgs([string]$Root = '.') {
    $p = Join-Path $Root '.specify/memory/workflow.json'
    if (Test-Path $p) { $c = Get-Content $p -Raw | ConvertFrom-Json -AsHashtable; if ($c['board'] -and $c.board['repo']) { return @('-R', $c.board.repo) } }
    @()
}

function Get-ArtifactName([string]$Rel) {
    # An artifact name for a file in the item's folder: its path inside the folder, "/" as "_"; only letters, digits,
    # spaces, ".", "-" and "_" are kept (GitHub refuses brackets, "!" and "?").
    (($Rel.Replace('\', '/') -replace '/', '_') -replace '[^\w .-]', '-')
}

# Control characters other than tab and newline are dropped: an issue stores them as caret text (BEL as ^G), so a file
# holding one would never match its artifact (#393).
function ConvertTo-DocText([string]$Text) { (("$Text" -replace "`r`n", "`n") -replace '[\x00-\x08\x0B-\x1F\x7F]', '').TrimEnd("`n") }

function Get-ItemArtifacts([string]$Root = '.', $Id) {
    $r = Get-ItemDocsRepoArgs $Root
    Push-Location $Root
    try {
        $j = gh issue artifact list $Id @r --limit 1000 --json number,name 2>$null
        if ($LASTEXITCODE -ne 0) { throw "could not list the artifacts on #$Id" }
        @($j | ConvertFrom-Json)
    } finally { Pop-Location }
}

function Get-ItemArtifactText([string]$Root = '.', $Id, [string]$Rel, [int]$Version) {
    # The current text of the artifact for <Rel>, or of one of its versions; $null when there is no such artifact.
    $name = Get-ArtifactName $Rel
    $a = @(Get-ItemArtifacts $Root $Id | Where-Object { $_.name -eq $name }) | Select-Object -First 1
    if (-not $a) { return $null }
    $r = Get-ItemDocsRepoArgs $Root
    $v = if ($Version) { @('--version', "$Version") } else { @() }
    Push-Location $Root
    try { $b = gh issue artifact view $Id $a.number @r @v --json body 2>$null; if ($LASTEXITCODE -ne 0) { throw "could not read artifact $name on #$Id" }; ($b | ConvertFrom-Json).body }
    finally { Pop-Location }
}

function Get-ItemArtifactVersions([string]$Root = '.', $Id, [string]$Rel) {
    # Every version's text of the artifact for <Rel>, oldest first.
    $name = Get-ArtifactName $Rel
    $a = @(Get-ItemArtifacts $Root $Id | Where-Object { $_.name -eq $name }) | Select-Object -First 1
    if (-not $a) { return @() }
    $r = Get-ItemDocsRepoArgs $Root
    Push-Location $Root
    try {
        $j = gh issue artifact view $Id $a.number @r --json versions 2>$null
        if ($LASTEXITCODE -ne 0) { throw "could not read the versions of artifact $name on #$Id" }
        @(($j | ConvertFrom-Json).versions | Sort-Object { [int]$_.version } | ForEach-Object { "$($_.body)" })
    } finally { Pop-Location }
}

function Get-ItemDocFiles([string]$Root = '.', $Id) {
    $folder = Get-ItemFolder $Root $Id
    if (-not $folder) { return @() }
    @(Get-ChildItem $folder -File -Recurse | ForEach-Object { @{ rel = [IO.Path]::GetRelativePath($folder, $_.FullName).Replace('\', '/'); path = $_.FullName } })
}

function Get-PersonalDataProblems([string]$Root = '.', $Files) {
    # The lines of these files that hold a user's home path (as a path, or as an agent's encoded project folder name),
    # the git user's full name, an email address, or a link the repo keeps private (privateLinks in workflow.json, a list
    # of patterns). An issue may be public, and an artifact keeps every version. Names the file, the line
    # and the kind, never the text itself. Placeholders and build-agent accounts are nobody's home path.
    $skip = '(?!<|%|\$|\{|\*|\.|(?:name|user|username|you|me|public|default|runner|runneradmin|vsts|vscode|node|app|site|root)(?![\w.-]))'
    $windows = "(?i)\b[a-z]:[\\/]+Users[\\/]+$skip[^\\/\s]"
    $unix = "(?<![\w.~-])(?:/mnt)?(?:/[a-z])?/(?:Users|home)/$skip[^/\s]+/"
    $encoded = "\b[A-Za-z]--Users-$skip\w"
    $name = "$(git -C $Root config user.name 2>$null)".Trim()
    $full = if ($name -match '\S\s+\S') { '(?i)(?<!\w)' + ((@($name -split '\s+') | ForEach-Object { [regex]::Escape($_) }) -join '\s+') + '(?!\w)' } else { $null }
    # Example domains, no-reply addresses and the git@ of a remote are nobody's address.
    $email = '(?i)(?<![\w.+/-])(?!git@|no-?reply@)[\w.+-]+@(?!(?:[\w-]+\.)*(?:example|test|invalid|localhost)(?:\.(?:com|org|net))?(?![\w.-]*\w)|users\.noreply\.)(?:[\w-]+\.)+[a-z]{2,}(?![\w-])'
    $cfgP = Join-Path $Root '.specify/memory/workflow.json'
    $links = @(if (Test-Path $cfgP) { $j = Get-Content $cfgP -Raw | ConvertFrom-Json; if ($j.PSObject.Properties['privateLinks']) { $j.privateLinks | Where-Object { "$_".Trim() } } })
    @(foreach ($f in @($Files)) {
        $n = 0
        foreach ($l in [IO.File]::ReadAllLines($f.path)) {
            $n++
            # An embedded picture's data is not text, and by chance holds what looks like a link. An SVG is text, so it stays.
            $l = $l -replace '(?i)data:image/(?:png|jpe?g|gif|webp);base64,[a-z0-9+/]+={0,2}', 'data:image'
            if ($l -match $email) { "$($f.rel) line $n (an email address)" }
            if (@($links | Where-Object { $l -match $_ }).Count) { "$($f.rel) line $n (a private link)" }
            if ($l -match $windows -or $l -cmatch $unix -or $l -cmatch $encoded) { "$($f.rel) line $n (a user's home path)" }
            if ($full -and $l -match $full) { "$($f.rel) line $n (the git user's full name)" }
        }
    })
}

# The text of each document as this worktree last took it from the issue or published it, by artifact name. It tells a
# local change from a copy that is out of date. Kept in the worktree's own git folder, so it is never committed.
function Get-DocBasePath([string]$Root, $Id) {
    $git = "$(git -C $Root rev-parse --absolute-git-dir 2>$null)".Trim()
    Join-Path $(if ($git) { $git } else { Join-Path $Root '.specify/items' }) "item-docs-$Id.json"
}
function Read-DocBases([string]$Root, $Id) {
    $p = Get-DocBasePath $Root $Id
    if (Test-Path $p) { Get-Content $p -Raw | ConvertFrom-Json -AsHashtable } else { @{} }
}
function Write-DocBases([string]$Root, $Id, $Bases) {
    $p = Get-DocBasePath $Root $Id
    New-Item -ItemType Directory -Force (Split-Path $p) | Out-Null
    $tmp = "$p.$PID.tmp"
    [IO.File]::WriteAllText($tmp, (ConvertTo-Json $Bases -Compress)); Move-Item $tmp $p -Force
}
function Test-HoldsIssueChange([string]$Base, [string]$Issue, [string]$Local) {
    # Whether the local copy already holds what changed on the issue since the base: each line added there, none removed there.
    $b, $i, $l = foreach ($t in $Base, $Issue, $Local) { , [Collections.Generic.HashSet[string]]::new([string[]]@($t -split "`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ })) }
    -not @($i | Where-Object { -not $b.Contains($_) -and -not $l.Contains($_) }).Count -and -not @($b | Where-Object { -not $i.Contains($_) -and $l.Contains($_) }).Count
}

function Publish-ItemDocs([string]$Root = '.', $Id) {
    # In "artifacts" mode, publishes each file of the item's folder as an artifact on its issue: created when new,
    # edited only when its text changed (so the version history holds real changes only). Returns what it changed.
    # In "files" mode only the retrospective note, retro.md, is published: it is always kept on the issue.
    # A copy that is out of date is never sent: when only the issue's copy changed, the local one is updated from it, and
    # when both changed it is refused.
    $Root = (Resolve-Path $Root).Path
    $retroOnly = (Get-ItemDocsMode $Root) -ne 'artifacts'
    if ($retroOnly -and -not @(Get-ItemDocFiles $Root $Id | Where-Object { $_.rel -eq 'retro.md' })) { return @() }
    # Checked before anything is sent: nothing is published while one of the files holds personal data.
    $personal = @(Get-PersonalDataProblems $Root @(Get-ItemDocFiles $Root $Id | Where-Object { -not $retroOnly -or $_.rel -eq 'retro.md' }))
    if ($personal.Count) { throw "nothing was published: remove the personal data from $($personal -join '; ')" }
    $r = Get-ItemDocsRepoArgs $Root
    # One publish per item at a time, across every worktree of the repo: two at once on a new issue each create a set.
    $common = "$(git -C $Root rev-parse --path-format=absolute --git-common-dir 2>$null)".Trim()
    $lockPath = Join-Path $(if ($common) { $common } else { [IO.Path]::GetTempPath() }) "publish-item-docs-$Id.lock"
    $lock = $null
    foreach ($i in 1..120) { try { $lock = [IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None'); break } catch { Start-Sleep -Milliseconds 500 } }
    if (-not $lock) { throw "another publish of #$Id is still running ($lockPath); try again when it ends" }
    $existing = @(Get-ItemArtifacts $Root $Id)
    $dups = @($existing | Group-Object name | Where-Object Count -gt 1 | ForEach-Object { "$($_.Name) ($((@($_.Group.number) | Sort-Object { [int]$_ }) -join ', '))" })
    $done = @(); $clash = @(); $bases = Read-DocBases $Root $Id
    Push-Location $Root
    try {
        foreach ($f in @(Get-ItemDocFiles $Root $Id | Where-Object { -not $retroOnly -or $_.rel -eq 'retro.md' })) {
            $name = Get-ArtifactName $f.rel
            $text = ConvertTo-DocText ([IO.File]::ReadAllText($f.path))
            $a = @($existing | Where-Object { $_.name -eq $name }) | Select-Object -First 1
            $tmp = [IO.Path]::GetTempFileName(); [IO.File]::WriteAllText($tmp, $text + "`n")
            try {
                if ($a) {
                    $j = gh issue artifact view $Id $a.number @r --json body 2>$null
                    if ($LASTEXITCODE -ne 0) { throw "could not read artifact $name on #$Id" }
                    $cur = ConvertTo-DocText ($j | ConvertFrom-Json).body
                    if ($cur -ceq $text) { $bases[$name] = $text; continue }
                    $known = $bases.ContainsKey($name)
                    # With nothing remembered (a copy from before this was kept), one that matches an older version is out of date.
                    $old = if ($known) { $bases[$name] -ceq $text } else { @(Get-ItemArtifactVersions $Root $Id $f.rel | Where-Object { (ConvertTo-DocText $_) -ceq $text }).Count -gt 0 }
                    if ($old) {
                        [IO.File]::WriteAllText($f.path, $cur + "`n"); $bases[$name] = $cur
                        Write-Warning "#$Id's $($f.rel) was changed on the issue, so the local copy was updated from it."
                        continue
                    }
                    if ($known -and $bases[$name] -cne $cur -and -not (Test-HoldsIssueChange $bases[$name] $cur $text)) { $clash += $f.rel; continue }
                    gh issue artifact edit $Id $a.number @r -F $tmp 2>&1 | Out-Null
                    if ($LASTEXITCODE -ne 0) { throw "could not update artifact $name on #$Id" }
                    $done += "updated $name"; $bases[$name] = $text
                } else {
                    gh issue artifact create $Id @r -F $tmp --name $name 2>&1 | Out-Null
                    if ($LASTEXITCODE -ne 0) { throw "could not create artifact $name on #$Id" }
                    $done += "created $name"; $bases[$name] = $text
                }
            } finally { Remove-Item $tmp -ErrorAction SilentlyContinue }
        }
    } finally { Pop-Location; try { Write-DocBases $Root $Id $bases } finally { $lock.Dispose() } }
    if ($clash.Count) { throw (@($clash | ForEach-Object { "#$Id's $_ was changed on the issue since this copy was taken, and here too. It was not published. Read the issue's version, put your change into it, then publish again." }) -join ' ') }
    if ($dups.Count) { throw "#$Id has duplicate artifacts: $($dups -join '; '). Only the first of each was updated; delete the later ones, then publish again." }
    $done
}

function Get-ItemDocsDrift([string]$Root = '.', $Id) {
    # In "artifacts" mode, the files of the item's folder whose artifact is missing or holds other text.
    if ((Get-ItemDocsMode $Root) -ne 'artifacts') { return @() }
    $existing = @(Get-ItemArtifacts $Root $Id)
    $r = Get-ItemDocsRepoArgs $Root
    Push-Location $Root
    try {
        @(foreach ($f in @(Get-ItemDocFiles $Root $Id)) {
            $a = @($existing | Where-Object { $_.name -eq (Get-ArtifactName $f.rel) }) | Select-Object -First 1
            if (-not $a) { $f.rel; continue }
            $cur = (gh issue artifact view $Id $a.number @r --json body 2>$null | ConvertFrom-Json).body
            if ((ConvertTo-DocText $cur) -ne (ConvertTo-DocText ([IO.File]::ReadAllText($f.path)))) { $f.rel }
        })
    } finally { Pop-Location }
}

function Restore-ItemDocs([string]$Root = '.', $Id, [string]$Title) {
    # In "artifacts" mode, writes each artifact on the item's issue into the local working copy (a new worktree has
    # none, since the folder is never in git). A local file changed here is left alone and reported, never overwritten.
    # Returns @{ restored; kept }.
    $res = @{ restored = @(); kept = @() }
    if ((Get-ItemDocsMode $Root) -ne 'artifacts') { return $res }
    $arts = @(Get-ItemArtifacts $Root $Id)
    if (-not $arts.Count) { return $res }
    $folder = New-ItemFolder $Root $Id $Title
    $placeholder = "# #$Id $Title"
    $bases = Read-DocBases $Root $Id; $local = @(Get-ItemDocFiles $Root $Id)
    foreach ($a in $arts) {
        $text = ConvertTo-DocText (Get-ItemArtifactText $Root $Id $a.name)
        # A file in a subfolder is that artifact's copy: never written a second time under the artifact's name.
        $path = @($local | Where-Object { (Get-ArtifactName $_.rel) -eq $a.name } | ForEach-Object { $_.path }) | Select-Object -First 1
        if (-not $path) { $path = Join-Path $folder $a.name }
        if (Test-Path $path) {
            $cur = ConvertTo-DocText ([IO.File]::ReadAllText($path))
            if ($cur -ceq $text) { $bases[$a.name] = $text; continue }
            # The record New-ItemFolder just wrote is a placeholder, not work: the issue's copy replaces it.
            if ($cur -ne $placeholder -and -not ($bases.ContainsKey($a.name) -and $bases[$a.name] -ceq $cur)) { $res.kept += $a.name; continue }
        }
        [IO.File]::WriteAllText($path, $text + "`n")
        $res.restored += $a.name; $bases[$a.name] = $text
    }
    Write-DocBases $Root $Id $bases
    $res
}

function New-ItemFolder([string]$Root = '.', $Id, [string]$Title) {
    # Creates specs/<issue>-<name>/ with item.md, the name taken from the issue's title. Returns the folder.
    $existing = Get-ItemFolder $Root $Id
    if ($existing) { return $existing }
    $name = ($Title.ToLowerInvariant() -replace '[^a-z0-9]+', '-').Trim('-')
    if ($name.Length -gt 40) { $name = $name.Substring(0, 40).Trim('-') }
    if (-not $name) { $name = 'item' }
    $folder = Join-Path $Root "specs/$Id-$name"
    New-Item -ItemType Directory -Force $folder | Out-Null
    $legacy = Join-Path $Root ".specify/wkr/$Id.md"
    $record = Join-Path $folder 'item.md'
    if (Test-Path $legacy) { Move-Item $legacy $record } elseif (-not (Test-Path $record)) { "# #$Id $Title`n" | Set-Content $record -Encoding utf8 }
    $folder
}

function Get-ItemRoot($Item, [string]$Root = '.') {
    # Where the item's own record lives: its worker's worktree once one is recorded, else the given root.
    if (-not (Get-Variable -Scope Script -Name StoreRoot -ValueOnly -ErrorAction SilentlyContinue)) { $script:StoreRoot = $Root }
    $id = if ($Item -is [System.Collections.IDictionary]) { $Item['id'] } elseif ($Item -and $Item.PSObject.Properties['id']) { $Item.id } else { $null }
    if (-not $id) { return $Root }
    $wt = Get-StoredWorktree $id
    if ($wt -and (Test-Path (Get-ItemRecordPath $wt $Item.id))) { $wt } else { $Root }
}

function Get-ItemEvidence {
    param($Item, [string]$Root = '.')
    $parts = @("$($Item.body)") + @($Item.comments | ForEach-Object { "$($_.body)" })
    $iroot = Get-ItemRoot $Item $Root
    $wkr = Get-ItemRecordPath $iroot $Item.id
    if (Test-Path $wkr) { $parts += Get-Content $wkr -Raw }
    # In "artifacts" mode, with no working copy here (the worker's worktree is gone, say), the record is read from the issue.
    elseif ((Get-ItemDocsMode $iroot) -eq 'artifacts') { $t = Get-ItemArtifactText $iroot $Item.id 'item.md'; if ($t) { $parts += $t } }
    ($parts -join "`n`n") -replace "`r`n", "`n"
}

function Get-FrontMatter([string]$Text) {
    # The item record's front matter: the first block between a line "---" and the next line "---", as a map of
    # field -> value (scalars) or field -> list (a field followed by "- item" lines). $null when there is no closed block.
    $lines = $Text -replace "`r`n", "`n" -split "`n"
    $open = [array]::IndexOf(@($lines | ForEach-Object { $_.Trim() }), '---')
    if ($open -lt 0) { return $null }
    $fm = [ordered]@{}; $key = $null
    for ($i = $open + 1; $i -lt $lines.Count; $i++) {
        $l = $lines[$i]
        if ($l.Trim() -eq '---') { return $fm }
        if ($l -match '^(?<k>[A-Za-z][\w-]*):[ \t]*(?<v>.*)$') { $key = $Matches['k']; $fm[$key] = if ($Matches['v'].Trim()) { $Matches['v'].Trim().Trim('"', "'") } else { @() }; continue }
        if ($key -and $l -match '^\s*-\s*(?<v>.+?)\s*$') { $v = ($Matches['v'] -replace '\s+#.*$', '').Trim().Trim('"', "'"); if ($v) { $fm[$key] = @(@($fm[$key]) + $v) } }
    }
    $null
}

# A worker chat's prefix: the type of the item the worker was created for (the operator, 2026-12-04).
function Get-WorkerPrefix([string]$Type) {
    switch ("$Type") { 'Bug' { 'BUG' } 'Product Backlog Item' { 'PBI' } 'Feedback' { 'FBK' } default { 'WKR' } }
}

# The route each item type is run down. A run on another route does work the item's gates later refuse.
function Get-RouteMismatch([string]$Route, [string]$Type) {
    $routes = @{ 'Bug' = 'bugfix'; 'Product Backlog Item' = 'speckit'; 'Feedback' = 'assess' }
    if (-not $routes.ContainsKey("$Type")) { return $null }
    $want = $routes["$Type"]
    if ($Route -ieq $want) { return $null }
    "a $Type is run down the $want route, not $Route. Start the $want workflow for it instead."
}

# The open pull requests of another branch that are for this item (their description links it, or their branch is the
# item's topic/<id>-...): one item has one PR. A work package's own PR (topic/<id>-wp<n>-...) is the item's too.
function Get-OtherItemPrs([object[]]$Pulls, $Id, [string]$Head) {
    @($Pulls | Where-Object {
        $_ -and "$($_.head.ref)" -ne $Head -and "$($_.head.ref)" -notmatch "^topic/$Id-wp\d+-" -and
        ("$($_.head.ref)" -match "^topic/$Id(-|$)" -or "$($_.body)" -match "(?i)\b(close[sd]?|fix(e[sd])?|resolve[sd]?|refs?)\s*:?\s+#$Id\b")
    })
}

# Open items whose titles share most of a new title's key words: a likely duplicate (the operator: duplicates are never
# tolerated). Key words are those of three letters or more that are not common words.
function Get-TitleWords([string]$Title) {
    $stop = 'the', 'and', 'for', 'not', 'are', 'but', 'with', 'from', 'that', 'this', 'into', 'when', 'its', 'has', 'have', 'was', 'were', 'any', 'all', 'one', 'can', 'out', 'new', 'item', 'items'
    @([regex]::Matches("$Title".ToLowerInvariant(), '[a-z0-9]{3,}') | ForEach-Object { $_.Value } | Where-Object { $_ -notin $stop } | Select-Object -Unique)
}
function Get-DuplicateCandidates([object[]]$Items, [string]$Title, [double]$Threshold = 0.6) {
    # Wrapped: a title with one key word comes back as a plain string, which has no Count under strict mode (Hub, 2026-12-07).
    $mine = @(Get-TitleWords $Title)
    if (-not $mine.Count) { return @() }
    @(foreach ($i in $Items) {
        if (-not $i) { continue }
        $theirs = @(Get-TitleWords "$($i.title)")
        if (-not $theirs.Count) { continue }
        $shared = @($mine | Where-Object { $_ -in $theirs }).Count
        # Shared words over the shorter title's words, so a short title inside a longer one still matches.
        if ($shared -ge 2 -and $shared / [Math]::Min($mine.Count, $theirs.Count) -ge $Threshold) { $i }
    })
}

# The work an item still holds that is not on main, read from git and GitHub, never from a session's account of it:
# a pushed topic/<id> branch with commits not on origin/main, an open pull request for the item, and in its worktree
# uncommitted changes or commits not pushed. Returns one line per thing found; none means nothing is outstanding.
# An archive or a hand-back is refused while anything is outstanding (the operator, 2026-12-07, nkda-speckit #178).
# -Finished: the item is Closed or Removed, and the workflow's own files left in its worktree do not hold it.
function Get-ItemOutstandingWork([string]$Root = '.', $Id, [object[]]$Pulls, [string]$Worktree, [switch]$Finished) {
    $found = [Collections.Generic.List[string]]::new()
    git -C $Root fetch -q origin main 2>$null
    if ($LASTEXITCODE -ne 0) { $found.Add('could not fetch origin/main to compare against'); return @($found) }
    $heads = @(git -C $Root ls-remote --heads origin "refs/heads/topic/$Id" "refs/heads/topic/$Id-*" 2>$null | ForEach-Object { ($_ -split '\s+')[1] -replace '^refs/heads/', '' } | Where-Object { $_ })
    foreach ($h in $heads) {
        git -C $Root fetch -q origin "+refs/heads/${h}:refs/remotes/origin/$h" 2>$null
        $n = git -C $Root rev-list --count "origin/main..origin/$h" 2>$null
        if ($LASTEXITCODE -ne 0) { $found.Add("branch $h could not be compared with main") }
        elseif ([int]$n -gt 0) { $found.Add("branch $h has $n commit(s) not on main") }
    }
    if ($null -eq $Pulls) {
        Push-Location $Root
        try { $Pulls = @(gh api -X GET 'repos/{owner}/{repo}/pulls' -f state=open -f per_page=100 2>$null | ConvertFrom-Json) } finally { Pop-Location }
        if ($LASTEXITCODE -ne 0) { $found.Add('could not list the open pull requests'); return @($found) }
    }
    foreach ($p in @($Pulls | Where-Object { $_ -and ("$($_.head.ref)" -match "^topic/$Id(-|$)" -or "$($_.body)" -match "(?i)\b(close[sd]?|fix(e[sd])?|resolve[sd]?|refs?)\s*:?\s+#$Id\b") })) {
        $found.Add("pull request #$($p.number) ($($p.head.ref)) is open")
    }
    if ($Worktree -and (Test-Path $Worktree) -and $Finished) { foreach ($c in @(Get-WorktreeCode $Worktree)) { $found.Add("worktree $Worktree $c") } }
    elseif ($Worktree -and (Test-Path $Worktree)) {
        # The skills the sync generates (untracked .<agent>/skills/speckit-*) and the session's own .specify/items/worker.json,
        # which a hook writes on every turn, are not the item's work.
        if (@(git -C $Worktree status --porcelain --untracked-files=all 2>$null | Where-Object { $_ -notmatch '^\?\? "?(\.[^/]+/skills/speckit-|\.specify/items/worker\.json)' })) { $found.Add("worktree $Worktree has uncommitted changes") }
        # Compared with main, not the topic branch: a squash-merged item's commits are not on main by id, but every file
        # they changed is already as main has it, so nothing is outstanding.
        $n = git -C $Worktree rev-list --count 'origin/main..HEAD' 2>$null
        if ($LASTEXITCODE -eq 0 -and [int]$n -gt 0) {
            $mb = git -C $Worktree merge-base origin/main HEAD 2>$null
            $files = @(git -C $Worktree diff --name-only $mb HEAD 2>$null | Where-Object { $_ })
            $differs = $files.Count -and (git -C $Worktree diff --name-only HEAD origin/main -- $files 2>$null)
            if ($differs) { $found.Add("worktree $Worktree has $n commit(s) not on origin/main") }
        }
    }
    @($found)
}

# Whether the operator typed these words in a session of this checkout: a user turn of its transcripts (in the agent's
# dot folder under the home directory, projects/<checkout path, mangled>/), written in the last $Days days. Text the
# agent or another session put in the turn (a cross-session message, a task notice, a system reminder, a tool result)
# is not his. $null when no transcript is found at all. NKDA_TRANSCRIPT_DIR names the folder directly (tests) (#182).
# -Latest: the words must be the whole of the operator's latest turn, as a clicked button is. A short fixed answer
# ("Accept as written") is then tied to the gate just shown, not to any earlier "yes".
# A fixed answer, or -Latest, is read only in the chat running the script: several chats can share a checkout, and a bare
# "Approved" in one says nothing about another. When that chat's transcript is not here, every chat of the checkout counts.
function Test-OperatorSaid([string]$Root = '.', [string]$Words, [int]$Days = 3, [switch]$Latest, $Since, [switch]$First) {
    # -Since: only what they said after that time counts; a turn with no time is then not counted.
    # -First, with -Latest and -Since: the words may also be the whole of their first turn after that time.
    # A question card marks the first button "(Recommended)": that is the card's mark, not part of the answer.
    $mark = '(?im)\s*\(recommended\)\s*$'
    $want = ("$Words" -replace $mark, '' -replace '\s+', ' ').Trim().ToLowerInvariant()
    if (-not $want) { return $false }
    $dirs = if ($env:NKDA_TRANSCRIPT_DIR) { @($env:NKDA_TRANSCRIPT_DIR) } else {
        $top = git -C $Root rev-parse --show-toplevel 2>$null
        $mangled = ([IO.Path]::GetFullPath($(if ($top) { $top } else { $Root }))) -replace '[:\\/.]', '-'
        @(Get-ChildItem $HOME -Directory -Force -Filter '.*' -ErrorAction SilentlyContinue | ForEach-Object { Join-Path $_.FullName "projects/$mangled" })
    }
    $files = @($dirs | Where-Object { Test-Path $_ } | ForEach-Object { Get-ChildItem $_ -Filter *.jsonl -File } | Where-Object { $_.LastWriteTime -gt (Get-Date).AddDays(-$Days) })
    if (-not $files) { return $null }
    if ($Latest -or (Test-IsFixedApprovalPhrase $Words)) {
        $ids = @(Get-ChildItem env: | Where-Object { $_.Name -like '*_CODE_SESSION_ID' -and $_.Value } | ForEach-Object Value)
        $own = @($files | Where-Object { $_.BaseName -in $ids })
        if ($own.Count) { $files = $own }
    }
    $last = $null; $lastAt = [datetime]::MinValue; $one = $null; $oneAt = [datetime]::MaxValue
    foreach ($f in $files) {
        foreach ($l in [IO.File]::ReadLines($f.FullName)) {
            if ($l -notmatch '"type"\s*:\s*"(user|queued_command)"') { continue }
            try { $e = $l | ConvertFrom-Json } catch { continue }
            # What the operator types while an agent is working is kept as a queued prompt, not as a turn of its own.
            $q = if ($e.type -eq 'attachment' -and $e.PSObject.Properties['attachment'] -and $e.attachment -and "$($e.attachment.type)" -eq 'queued_command') { $e.attachment } else { $null }
            if ($q) {
                $by = if ($q.PSObject.Properties['origin'] -and $q.origin) { if ($q.origin -is [string]) { $q.origin } else { "$($q.origin.kind)" } } else { 'human' }
                if ($by -ne 'human' -or ($q.PSObject.Properties['commandMode'] -and "$($q.commandMode)" -ne 'prompt') -or -not $q.PSObject.Properties['prompt']) { continue }
            }
            elseif ($e.type -ne 'user' -or -not $e.PSObject.Properties['message'] -or -not $e.message -or ($e.PSObject.Properties['isMeta'] -and $e.isMeta)) { continue }
            # The summary of a shortened chat is the agent's own text, whatever it says the operator said.
            if ($e.PSObject.Properties['isCompactSummary'] -and $e.isCompactSummary) { continue }
            if ($Since) {
                $when = if ($e.PSObject.Properties['timestamp']) { $e.timestamp } else { $null }
                if (-not $when -or ([datetime]$when).ToUniversalTime() -le ([datetime]$Since).ToUniversalTime()) { continue }
            }
            $c = if ($q) { $q.prompt } else { $e.message.content }
            $text = if ($c -is [string]) { $c } else { (@($c) | Where-Object { $_.type -eq 'text' } | ForEach-Object text) -join "`n" }
            # An answer the operator picked in a question card: the app records it in toolUseResult.answers, which an
            # agent cannot write (the tool result text around it is the agent's own question, and is not read).
            $tur = if ($e.PSObject.Properties['toolUseResult']) { $e.toolUseResult } else { $null }
            if ($tur -and $tur -isnot [string] -and $tur.PSObject.Properties['answers'] -and $tur.answers) {
                $text = (@($tur.answers.PSObject.Properties | ForEach-Object { "$($_.Value)" -replace $mark, '' })) -join "`n"
            }
            $text = $text -replace '(?s)<(system-reminder|cross-session-message|agent-message|task-notification|command-[a-z-]+|local-command-[a-z-]+)\b.*?</\1>', ' '
            # A hook's feedback arrives as a user turn but is not the operator's.
            if ($text -match '^\s*(Stop|PreToolUse|PostToolUse|UserPromptSubmit|SubagentStop) hook feedback:') { continue }
            $norm = ($text -replace '\s+', ' ').Trim().ToLowerInvariant()
            if ($Latest) {
                if (-not $norm) { continue }
                $at = if ($e.PSObject.Properties['timestamp'] -and $e.timestamp) { ([datetime]$e.timestamp).ToUniversalTime() } else { [datetime]::MinValue }
                if ($null -eq $last -or $at -ge $lastAt) { $last = $norm; $lastAt = $at }
                # What the app or another session sends is not a reply.
                if ($at -lt $oneAt -and $norm -notmatch '^(<(ci-monitor|side-sessions|local-command|bash-)|\[request interrupted|another \S+ session sent a message)') { $one = $norm; $oneAt = $at }
                continue
            }
            if ($norm.Contains($want)) { return $true }
        }
    }
    if ($Latest) { return (($null -ne $last -and $last -eq $want) -or ($First -and $Since -and $one -eq $want)) }
    $false
}

# What this checkout's chats have running in the background now (background_runs.py), one line each; $null when that cannot
# be told: no transcript here, or no Python. A workflow step writes a transcript of its own beside the worker's, so every
# one written to in the last day is read, not only the newest.
function Get-BackgroundRuns([string]$Root = '.') {
    $dirs = if ($env:NKDA_TRANSCRIPT_DIR) { @($env:NKDA_TRANSCRIPT_DIR) } else {
        $top = git -C $Root rev-parse --show-toplevel 2>$null
        $mangled = ([IO.Path]::GetFullPath($(if ($top) { $top } else { $Root }))) -replace '[:\\/.]', '-'
        @(Get-ChildItem $HOME -Directory -Force -Filter '.*' -ErrorAction SilentlyContinue | ForEach-Object { Join-Path $_.FullName "projects/$mangled" })
    }
    $all = @($dirs | Where-Object { Test-Path $_ } | ForEach-Object { Get-ChildItem $_ -Filter *.jsonl -File } | Sort-Object LastWriteTime)
    if (-not $all.Count) { return $null }
    $files = @($all | Where-Object { $_.LastWriteTime -gt (Get-Date).AddDays(-1) }); if (-not $files.Count) { $files = @($all[-1]) }
    try { $o = @(foreach ($f in $files) { python3 -I (Join-Path $PSScriptRoot '../scripts/background_runs.py') $f.FullName 2>$null; if ($LASTEXITCODE -ne 0) { return $null } }) } catch { return $null }
    , @($o | Where-Object { "$_".Trim() })
}
# Whether two items are one piece of work: the same item, a parent and its sub-issue, or two sub-issues of one parent.
function Test-SameWork($Adapter, $Id, $Other) {
    if ("$Id" -eq "$Other") { return $true }
    $parent = { param($i) if ($i -is [System.Collections.IDictionary] -and $i.Contains('parent') -and $i['parent']) { "$($i['parent'])" } else { '' } }
    $a = & $parent (& $Adapter.GetItem $Id); if ($a -eq "$Other") { return $true }
    $b = & $parent (& $Adapter.GetItem $Other)
    $b -eq "$Id" -or ($a -and $a -eq $b)
}
# Why this wait is one item waiting for another, or $null. Each item is separate; only an item's own parent and sub-issues
# are part of it. A wait on something else says so too when its reason is another open item's merge or finish. A full
# state (slot) names the items that fill it, which is no dependency.
function Get-OtherItemWait($Config, $Adapter, $Id, [string]$On, [string]$What) {
    $no = 'each item is separate and never waits for another'
    if ($On -match '^item\s*#?(\d+)$') {
        $m = $Matches[1]; $same = try { Test-SameWork $Adapter $Id $m } catch { $false }
        if ($same) { return $null }
        return "$no (#$m). Carry on from main"
    }
    if ($On -eq 'slot') { return $null }
    $done = 'merge[sd]?|merging|land(s|ed)?|finish(es|ed)?|close[sd]?|ship(s|ped)?|built'
    $named = @([regex]::Matches($What, "(?i)#(?<n>\d+)(?:'s)?\s+(?:(?:to|has|have|is|be|been|gets?|first|pull|request|PR|work|code)\s+)*(?:$done)\b|\b(?:after|until|once|behind|waits?\s+(?:for|on)|waiting\s+(?:for|on)|depends?\s+on|blocked\s+by)\s+(?:item\s+)?#(?<n>\d+)\b") | ForEach-Object { $_.Groups['n'].Value } | Select-Object -Unique)
    foreach ($m in $named) {
        $open = try { $o = & $Adapter.GetItem $m; $o -and -not (Test-IsFinished $Config $o.state) -and -not (Test-SameWork $Adapter $Id $m) } catch { $false }
        if ($open) { return "$no (#$m). Carry on from main" }
    }
    $null
}
# The commits git lists for these arguments that belong to another item, one "#<item>: <commit> <subject>" each. A commit
# names its item in its "Refs #<n>" line (commit-work.ps1); one that names none is judged by the topic branch it is on.
# Work on the local main is not judged here (open-pr.ps1 refuses it).
function Get-OtherItemCommits([string]$Root, $Id, [string[]]$Range, $Adapter) {
    $same = @{}
    foreach ($c in ((@(git -C $Root log --no-merges '--format=%H%x1f%s%x1f%b%x1e' @Range 2>$null) -join "`n") -split [char]0x1e | Where-Object { "$_".Trim() })) {
        $h, $subject, $body = $c.Trim() -split [char]0x1f
        $ids = @([regex]::Matches("$body", '(?m)^Refs #(\d+)\s*$') | ForEach-Object { $_.Groups[1].Value })
        if (-not $ids.Count) {
            $on = @(git -C $Root for-each-ref --contains $h '--format=%(refname)' refs/heads/main refs/heads/topic refs/remotes/origin/topic 2>$null)
            if ($on -contains 'refs/heads/main') { continue }
            $ids = @($on | ForEach-Object { if ($_ -match '/topic/(\d+)(-|$)') { $Matches[1] } } | Select-Object -Unique)
        }
        if (-not $ids.Count -or "$Id" -in $ids) { continue }
        $other = $ids[0]
        if (-not $same.ContainsKey($other)) { $same[$other] = try { [bool](Test-SameWork $Adapter $Id $other) } catch { $false } }
        if (-not $same[$other]) { "#${other}: $($h.Substring(0, 8)) $subject" }
    }
}
# Why this git or gh command would bring another item's unmerged work into this item's branch, or push it, or $null.
function Get-OtherItemWork([string]$Root, $Id, [string]$Command, $Adapter) {
    $clean = [regex]::Replace($Command, '(?i)\s(-m|--message)[\s=]*("[^"]*"|''[^'']*'')', ' ')
    foreach ($seg in ($clean -split '[|;&\r\n]+')) {
        $sent = $seg -match '(?i)\bgh(\.exe)?\s+pr\s+create\b'
        $g = [regex]::Match($seg, '(?i)\bgit(\.exe)?(\s+-[Cc]\s+("[^"]+"|''[^'']+''|\S+)|\s+--?[\w-]+(=\S+)?)*\s+(?<verb>merge|pull|rebase|cherry-pick|checkout|switch|restore|push)\b(?<rest>.*)$')
        if (-not $sent -and -not $g.Success) { continue }
        $verb = $g.Groups['verb'].Value.ToLowerInvariant()
        if ($sent -or $verb -eq 'push') {
            if ("$(git -C $Root rev-parse --abbrev-ref HEAD 2>$null)" -in 'main', 'master') { continue }
            $theirs = @(Get-OtherItemCommits $Root $Id @('origin/main..HEAD') $Adapter)
            if ($theirs.Count) { return "this branch carries another item's unmerged work: $(@($theirs | Select-Object -First 5) -join '; '). Take it out first" }
            continue
        }
        foreach ($t in @($g.Groups['rest'].Value -split '[\s=]+' | ForEach-Object { $_.Trim('''"') } | Where-Object { $_ -and $_ -notlike '-*' })) {
            if ($t -eq 'FETCH_HEAD' -and $clean -match '(?i)\bfetch\b[^|;&\r\n]*\btopic/(\d+)') { $t = "topic/$($Matches[1])" }
            if ($t -match '^(\+?[\w./-]*/)?topic/(\d+)(-|$|:|\.|\^|~|@)') {
                $m = $Matches[2]
                if ("$Id" -ne $m -and -not $(try { Test-SameWork $Adapter $Id $m } catch { $false })) { return "$t is another item's branch (#$m)" }
                continue
            }
            if ($verb -in 'checkout', 'switch', 'restore') { continue }
            $range = if ($t -match '\.\.') { @($t) } elseif (git -C $Root rev-parse -q --verify "$t^{commit}" 2>$null) { if ($verb -eq 'cherry-pick') { @('-1', $t) } else { @($t, '--not', 'origin/main', 'HEAD') } } else { continue }
            $theirs = @(Get-OtherItemCommits $Root $Id $range $Adapter)
            if ($theirs.Count) { return "$t brings in another item's unmerged work: $(@($theirs | Select-Object -First 5) -join '; ')" }
        }
    }
    $null
}
# Why a wait would not be true about who is working, or $null: another agent has the work, or nothing of the worker's own runs.
# Whether something was put to the operator since they last spoke (asked_operator.py), or $null when that cannot be told.
function Test-OperatorAsked([string]$Root = '.') {
    $dirs = if ($env:NKDA_TRANSCRIPT_DIR) { @($env:NKDA_TRANSCRIPT_DIR) } else {
        $top = git -C $Root rev-parse --show-toplevel 2>$null
        $mangled = ([IO.Path]::GetFullPath($(if ($top) { $top } else { $Root }))) -replace '[:\\/.]', '-'
        @(Get-ChildItem $HOME -Directory -Force -Filter '.*' -ErrorAction SilentlyContinue | ForEach-Object { Join-Path $_.FullName "projects/$mangled" })
    }
    $files = @($dirs | Where-Object { Test-Path $_ } | ForEach-Object { Get-ChildItem $_ -Filter *.jsonl -File } | Where-Object { $_.LastWriteTime -gt (Get-Date).AddDays(-1) } | ForEach-Object FullName)
    if (-not $files.Count) { return $null }
    try { $o = "$(python3 -I (Join-Path $PSScriptRoot '../scripts/asked_operator.py') @files 2>$null)".Trim(); if ($LASTEXITCODE -ne 0) { return $null } } catch { return $null }
    $o -eq 'yes'
}
function Get-FalseWait([string]$On, [string]$What, [string]$Root = '.') {
    if ($On -eq 'operator') {
        if ((Test-OperatorAsked $Root) -eq $false) { return 'nothing has been put to the operator since they last spoke, so they are not what you wait on. Put it to them first (the question card or the next-step box), then record the wait; if someone else has the work, name them' }
        return $null
    }
    if ($On -notin 'self', 'review', 'manager') { return $null }
    $m = [regex]::Match($What, '(?i)(^\W*(the\s+)?|\b(waiting (on|for)|with|from|by)\s+the\s+)(?<who>architect|designer)\b')
    if ($m.Success) { $who = $m.Groups['who'].Value.ToLowerInvariant(); return "the $who has this, not $(if ($On -eq 'manager') { 'the manager' } elseif ($On -eq 'review') { 'a reviewer you started' } else { 'a run of your own' }): use -On $who" }
    if ($On -eq 'manager') { return $null }
    $runs = Get-BackgroundRuns $Root
    if ($null -ne $runs -and -not $runs.Count) { return "nothing you started is running, so you are not waiting on $(if ($On -eq 'review') { 'a review' } else { 'your own run' }). Name who has the work (-On architect, designer, manager or operator), or start it first" }
    $null
}

# The state where building starts: Building, or the first In Progress state after Specified if a repo names it otherwise.
function Get-BuildState($Config) {
    if (@($Config.order) -contains 'Building') { return 'Building' }
    @($Config.states | Where-Object { $_.category -eq 'In Progress' } | ForEach-Object { $_.name }) | Select-Object -Last 1
}
function Test-BeforeBuilding($Config, [string]$State) {
    $o = @($Config.order); $i = Get-StateIndex $o $State; $b = Get-StateIndex $o (Get-BuildState $Config)
    $i -ge 0 -and $b -ge 0 -and $i -lt $b
}

function Get-TopicBranch([string]$Root = '.', $Id) {
    # The item's branch on the remote: topic/<item folder> (topic/<id>-<short name>). Once the folder is removed
    # (before the pull request is marked ready), the topic/<id>-* branch already pushed, else topic/<id>.
    # An item built in work packages has a branch for each: topic/<id>-wp<n>-<short name>, for the one being built.
    $wp = Get-CurrentPackage $Root $Id
    $folder = Get-ItemFolder $Root $Id
    if ($folder) { $leaf = Split-Path $folder -Leaf; return "topic/$(if ($wp) { $leaf -replace "^$Id-", "$Id-wp$wp-" } else { $leaf })" }
    $pushed = @(git -C $Root ls-remote --heads origin "refs/heads/topic/$Id-*" 2>$null | ForEach-Object { ($_ -split '\s+')[1] -replace '^refs/heads/', '' })
    if ($wp) { $pushed = @($pushed | Where-Object { $_ -match "^topic/$Id-wp$wp-" }) }
    if ($pushed.Count -eq 1) { return $pushed[0] }
    if ($wp) { "topic/$Id-wp$wp" } else { "topic/$Id" }
}

function Get-SpecAgreed([string]$Text) {
    # The operator's words on the last "Spec agreed:" line, or $null when there are fewer than three characters. Words he
    # chose by clicking an offered answer count as his.
    $m = [regex]::Matches($Text, '(?m)^Spec agreed:[ \t]*(.*)$') | Select-Object -Last 1
    if (-not $m) { return $null }
    $words = $m.Groups[1].Value.Trim()
    if ($words.Length -lt 3) { return $null }
    $words
}

function Get-TextHash([string]$Path) {
    # The fingerprint of a text file's content: SHA-256 of its UTF-8 text with line endings normalised to LF, so a
    # checkout that converts LF to CRLF (or back) does not make an approved file look changed.
    $text = [IO.File]::ReadAllText($Path) -replace "`r`n", "`n"
    ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($text)))).ToLowerInvariant()
}

function Test-TextHash([string]$Path, [string]$Hash) {
    # Whether a recorded fingerprint still matches the file: the line-ending-normalised fingerprint, or one recorded
    # before that change over the file's raw bytes (so approvals bound earlier stay valid).
    $Hash = $Hash.ToLowerInvariant()
    (Get-TextHash $Path) -eq $Hash -or (Get-FileHash $Path -Algorithm SHA256).Hash.ToLowerInvariant() -eq $Hash
}

function Get-SharedSource($Config, [string]$Root = '.') {
    # nkda-speckit: NKDA_SPECKIT_SOURCE, or `sharedSource` in the repo's workflow settings, relative to the main checkout.
    if ($env:NKDA_SPECKIT_SOURCE) { return $env:NKDA_SPECKIT_SOURCE }
    if (-not ($Config -and $Config['sharedSource'])) { return $null }
    if ([IO.Path]::IsPathRooted($Config.sharedSource)) { return $Config.sharedSource }
    $common = git -C $Root rev-parse --git-common-dir 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $common) { return (Join-Path $Root $Config.sharedSource) }
    $abs = if ([IO.Path]::IsPathRooted($common)) { $common } else { Join-Path $Root $common }
    Join-Path (Split-Path ([IO.Path]::GetFullPath($abs)) -Parent) $Config.sharedSource
}

function Get-RetroNote($Config, $Item, [string]$Root = '.') {
    # The item's retrospective note: the retro.md artifact on its issue (the operator, 2026-12-03), or $null.
    $a = try { @(Get-ItemArtifacts $Root $Item.id | Where-Object { $_.name -eq 'retro.md' }) | Select-Object -First 1 } catch { $null }
    if ($a) { $a } else { $null }
}

function Resolve-SpecPath([string]$Root = '.', [string]$Path) {
    # A recorded spec path, or, when the file has since moved into the item's folder (a bug assessment moved out of
    # .specify/bugs/), the file of the same name there. $null if neither exists. The fingerprint still decides whether
    # it is the same spec.
    $p = Join-Path $Root $Path
    if (Test-Path $p) { return $p }
    $cur = Join-Path $Root '.specify/items/current.json'
    if (-not (Test-Path $cur)) { return $null }
    $folder = Get-ItemFolder $Root ((Get-Content $cur -Raw | ConvertFrom-Json).number)
    if ($folder -and (Test-Path (Join-Path $folder (Split-Path $Path -Leaf)))) { return (Join-Path $folder (Split-Path $Path -Leaf)) }
    $null
}

function Get-CurrentItemId([string]$Root = '.') {
    $cur = Join-Path $Root '.specify/items/current.json'
    if (Test-Path $cur) { (Get-Content $cur -Raw | ConvertFrom-Json).number } else { $null }
}

# The item's spec record in board state (never on the item record, which in "artifacts" mode is published to the
# issue): { approval = approvals.Spec { words, at, path, sha256, fixes, recordWaivers }; presented = { path, sha256, at } }.
# $null when board state holds neither for the item; the legacy record lines are read only then.
function Get-StoredSpec([string]$Root = '.', $Id) {
    $old = Get-Variable -Scope Script -Name StoreRoot -ValueOnly -ErrorAction SilentlyContinue
    if ($null -eq $Id -or "$Id" -eq '') { $Id = Get-CurrentItemId $Root }
    if ($null -eq $Id -or "$Id" -eq '') { return $null }
    $script:StoreRoot = $Root
    try { $s = Read-BoardState } finally { $script:StoreRoot = $old }
    $k = "$Id"
    if (-not $s.ContainsKey($k)) { return $null }
    $r = $s[$k]
    $a = if ($r['approvals'] -and $r['approvals'].ContainsKey('Spec')) { $r['approvals']['Spec'] } else { $null }
    $p = $r['specPresented']
    if (-not $a -and -not $p) { return $null }
    @{ approval = $a; presented = $p }
}
function Update-StoredSpec([string]$Root = '.', $Id, [scriptblock]$Change) {
    $old = Get-Variable -Scope Script -Name StoreRoot -ValueOnly -ErrorAction SilentlyContinue; $script:StoreRoot = $Root
    try { $s = Read-BoardState; $r = Get-ItemRecord $s $Id; & $Change $r; Write-BoardState $s } finally { $script:StoreRoot = $old }
}
# A Spec Kit workflow gate's record: what was shown (path, sha256) and, once given, the operator's verdict.
function Get-StoredGate([string]$Root = '.', $Id, [string]$What) {
    $old = Get-Variable -Scope Script -Name StoreRoot -ValueOnly -ErrorAction SilentlyContinue; $script:StoreRoot = $Root
    try { $s = Read-BoardState; $k = "$Id"; if ($s.ContainsKey($k) -and $s[$k].ContainsKey('gates') -and $s[$k]['gates'].ContainsKey($What)) { $s[$k]['gates'][$What] } else { $null } }
    finally { $script:StoreRoot = $old }
}
# Whether a workflow gate gave the operator's approval: Result -> the 'result' gate accepted, Names -> the 'names' gate
# approved, each still bound to the hash of the file he was shown.
function Test-GateVerdict([string]$Root = '.', $Id, [string]$Name) {
    $map = @{ Result = @('result', 'accept'); Names = @('names', 'approve'); WP = @('wp', 'approve') }
    if (-not $map.ContainsKey($Name)) { return $false }
    $g = Get-StoredGate $Root $Id $map[$Name][0]
    if (-not $g -or "$($g['verdict'])" -ne $map[$Name][1]) { return $false }
    $f = Join-Path $Root "$($g['path'])"
    if (-not ((Test-Path $f) -and (Test-TextHash $f "$($g['sha256'])"))) { return $false }
    # The item record the policy reads must be the one he was shown too (a name added after approval does not pass).
    if ($g['recordSha256']) { $rf = Join-Path $Root "$($g['record'])"; return ((Test-Path $rf) -and (Test-TextHash $rf "$($g['recordSha256'])")) }
    $true
}
function Set-StoredGate([string]$Root = '.', $Id, [string]$What, [hashtable]$Values) {
    Update-StoredSpec $Root $Id { param($r) if (-not $r.ContainsKey('gates')) { $r['gates'] = @{} }; if (-not $r['gates'].ContainsKey($What)) { $r['gates'][$What] = @{} }; foreach ($k in $Values.Keys) { $r['gates'][$What][$k] = $Values[$k] } }.GetNewClosure()
}
function Set-StoredSpecPresented([string]$Root = '.', $Id, [string]$Path, [string]$Hash) {
    Update-StoredSpec $Root $Id { param($r) $r['specPresented'] = @{ path = $Path; sha256 = $Hash; at = (Get-Date).ToUniversalTime().ToString('o') } }.GetNewClosure()
}
function Set-StoredSpecApproval([string]$Root = '.', $Id, [string]$Words, [string]$Path, [string]$Hash, [object[]]$Fixes = @(), [string[]]$RecordWaivers = @(), [string]$TermsHash = '') {
    Update-StoredSpec $Root $Id {
        param($r)
        if (-not $r['approvals']) { $r['approvals'] = @{} }
        $r['approvals']['Spec'] = @{ words = $Words; at = (Get-Date).ToUniversalTime().ToString('o'); path = $Path; sha256 = $Hash; fixes = @($Fixes); recordWaivers = @($RecordWaivers); termsSha256 = $TermsHash }
    }.GetNewClosure()
}
# The parts of the item record the operator approves with the spec (#248): its Permanent names section and its Cause:
# and Fix: lines, as one sha256. A change to any of them after his approval needs his approval again.
function Get-RecordTermsHash([string]$Text) {
    $t = "$Text" -replace "`r`n", "`n"
    $names = "$(Get-Section $t 'Permanent names')".Trim()
    $inline = [regex]::Match($t, '(?m)^Permanent names:[ \t]*(.*)$')
    $lines = @([regex]::Matches($t, '(?m)^(Cause|Fix):[ \t]*(.*?)[ \t]*$') | ForEach-Object { "$($_.Groups[1].Value): $($_.Groups[2].Value)" })
    $joined = (@("names: $names", "inline: $(if ($inline.Success) { $inline.Groups[1].Value.Trim() })") + $lines) -join "`n"
    $sha = [Security.Cryptography.SHA256]::Create()
    try { -join ($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($joined)) | ForEach-Object { $_.ToString('x2') }) } finally { $sha.Dispose() }
}
# An approval line written into a spec or item record (Hub #563): approvals and answers are kept in board state, never
# in the record. Catches "answered by <who>, <date>" and "(<Name>, <date>: ...". $null when there is none.
function Get-ApprovalLineProblem([string]$Text) {
    $t = "$Text" -replace "`r`n", "`n"
    $m = [regex]::Match($t, '(?im)^.*\b(answered|approved|agreed|accepted|decided)\s+by\s+(the\s+)?\w+\b[^\n]*\d{4}-\d{2}-\d{2}.*$')
    if (-not $m.Success) { $m = [regex]::Match($t, '(?m)^.*[(;]\s*[A-Z][\w-]+,\s*\d{4}-\d{2}-\d{2}\s*:.*$') }
    if ($m.Success) { return "it holds an approval line ('$($m.Value.Trim())'): approvals and answers are kept in board state, never in the record. Write only the decision itself" }
    $null
}
# Whether the change from $Old to $New only removes approval wording (an item specified before #397 or Hub #563 carries
# it): every line removed says who approved or answered, and every line changed is the old line with such words taken
# out. Such a fix changes nothing that is built, whatever its size.
function Test-OnlyApprovalWordingRemoved([string]$Old, [string]$New, [string]$Root = '.') {
    $said = '(?i)\b(approv\w*|agreed|accept\w*|answered|decided|signed off)\b|\(\s*[A-Z][\w-]+,\s*\d{4}-\d{2}-\d{2}'
    # The operator's name (git's user.name here) in the removed text also marks it as attribution.
    $name = "$(git -C $Root config user.name 2>$null)".Trim()
    $who = @(@(if ($name) { $name; ($name -split '\s+')[0] }) | Where-Object { $_.Length -ge 2 } | Select-Object -Unique | ForEach-Object { [regex]::Escape($_) })
    if ($who.Count) { $said += "|\b(?:$($who -join '|'))\b" }
    $d = @(Compare-Object @(("$Old" -replace "`r`n", "`n") -split "`n") @(("$New" -replace "`r`n", "`n") -split "`n"))
    $gone = [Collections.Generic.List[string]]::new(); @($d | Where-Object SideIndicator -eq '<=' | ForEach-Object { $gone.Add("$($_.InputObject)") })
    $added = @($d | Where-Object SideIndicator -eq '=>' | ForEach-Object { "$($_.InputObject)" } | Where-Object { $_.Trim() })
    if (-not $gone.Count) { return $false }
    foreach ($a in $added) {
        # The changed line is the old one with text taken out: a character subsequence of it, the removed text attribution.
        $hit = $null
        foreach ($g in $gone) {
            # Each stretch of removed text, other than spaces and punctuation, must itself be attribution.
            $i = 0; $runs = [Collections.Generic.List[string]]::new(); $cur = [Text.StringBuilder]::new()
            foreach ($ch in $g.ToCharArray()) {
                if ($i -lt $a.Length -and $ch -eq $a[$i]) { $i++; if ($cur.Length) { $runs.Add($cur.ToString()); [void]$cur.Clear() } }
                else { [void]$cur.Append($ch) }
            }
            if ($cur.Length) { $runs.Add($cur.ToString()) }
            $words = @($runs | Where-Object { $_ -match '\w' })
            if ($i -eq $a.Length -and $words.Count -and -not @($words | Where-Object { $_ -notmatch $said }).Count) { $hit = $g; break }
        }
        if (-not $hit) { return $false }
        [void]$gone.Remove($hit)
    }
    -not @($gone | Where-Object { $_.Trim() -and $_ -notmatch $said }).Count
}
# Which parts of a spec that decide what is built differ between two versions: its paths (front matter), its Permanent
# names section or line, its Vertical slice section and any "Slice ..." line. $null when none differs.
function Get-BuildTermsChange([string]$Old, [string]$New) {
    $parts = {
        param([string]$t)
        $t = "$t" -replace "`r`n", "`n"
        $fm = [regex]::Match($t, '\A---\n(?<f>[\s\S]*?)\n---')
        $paths = if ($fm.Success) { [regex]::Match($fm.Groups['f'].Value, '(?m)^paths:.*(\n[ \t]+.*)*').Value.Trim() } else { '' }
        $names = "$(Get-Section $t 'Permanent names')".Trim() + '|' + [regex]::Match($t, '(?m)^Permanent names:.*$').Value.Trim()
        $slice = "$(Get-Section $t 'Vertical slice')".Trim() + '|' + (@([regex]::Matches($t, '(?m)^Slice\b.*$') | ForEach-Object { $_.Value.Trim() }) -join "`n")
        @{ paths = $paths; 'permanent names' = $names; 'vertical slice' = $slice }
    }
    $a = & $parts $Old; $b = & $parts $New
    $diff = @('paths', 'permanent names', 'vertical slice' | Where-Object { $a[$_] -ne $b[$_] })
    if ($diff.Count) { $diff -join ', ' } else { $null }
}
function Add-StoredSpecFix([string]$Root = '.', $Id, [string]$Path, [string]$From, [string]$To, [string]$Reason, [hashtable]$More = @{}) {
    Update-StoredSpec $Root $Id {
        param($r)
        $a = $r['approvals']['Spec']
        $a['fixes'] = @(@($a['fixes'] | Where-Object { $_ }) + @(@{ path = $Path; from = $From; to = $To; reason = $Reason; at = (Get-Date).ToUniversalTime().ToString('o') } + $More))
    }.GetNewClosure()
}

# The operator's spec approval as it stands: from board state, or (only when board state holds no spec record for the item)
# from the legacy record lines, so items already in flight are not stranded. $null when there is none.
# @{ source = 'board'|'legacy'; words; path; sha256; accepted (the approved hash and each recorded small fix's);
#    presented (the hash last presented, or $null); recordWaivers (board only) }
function Get-SpecApproval([string]$Text, [string]$Root = '.', $Id) {
    $st = Get-StoredSpec $Root $Id
    if ($st) {
        $a = $st.approval
        if (-not $a) { return $null }
        $acc = [Collections.Generic.List[string]]::new(); $acc.Add("$($a['sha256'])")
        foreach ($fx in @($a['fixes'] | Where-Object { $_ })) { if ($acc.Contains("$($fx['from'])")) { $acc.Add("$($fx['to'])") } }
        # A presentation after the approval needs a new approval, unless it shows a version the approval covers.
        $pres = $st.presented
        # Compared as times: board state reads its timestamps back as dates, and as text they keep only whole seconds.
        $later = $pres -and $pres['at'] -and (-not $a['at'] -or ([datetime]$pres['at']).ToUniversalTime() -gt ([datetime]$a['at']).ToUniversalTime())
        return @{ source = 'board'; words = "$($a['words'])"; path = "$($a['path'])"; sha256 = "$($a['sha256'])"; accepted = $acc
                  presented = $(if ($later) { "$($pres['sha256'])" } else { $null }); recordWaivers = @($a['recordWaivers'] | Where-Object { $_ }) }
    }
    $words = Get-SpecAgreed $Text
    if (-not $words) { return $null }
    $agreed = [regex]::Matches($Text, '(?m)^Spec agreed:') | Select-Object -Last 1
    $ver = [regex]::Matches($Text, '(?m)^Spec version:[ \t]*(?<p>\S+)[ \t]+sha256[ \t]+(?<h>[0-9a-f]{64})[ \t]*$') | Where-Object { $_.Index -gt $agreed.Index } | Select-Object -First 1
    @{ source = 'legacy'; words = $words; path = $(if ($ver) { $ver.Groups['p'].Value } else { $null }); sha256 = $(if ($ver) { $ver.Groups['h'].Value } else { $null }) }
}

function Get-SpecApprovalProblem([string]$Text, [string]$Root = '.', $Id) {
    # Why the operator's spec approval does not stand for the spec as it is now, or $null when it does. The approval is
    # kept in board state (approvals.Spec, recorded by spec-agreed.ps1 with his words and bound to the version he was
    # shown). Only when board state holds no spec record for the item are the legacy record lines read ("Spec agreed:",
    # "Spec version:", "Spec presented:", "Spec fix:"), so items already in flight are not stranded.
    # A spec changed since, or an approval never bound, needs the operator's approval again: he approves only what he saw.
    $st = Get-StoredSpec $Root $Id
    if ($st) {
        $a = Get-SpecApproval $Text $Root $Id
        if (-not $a -or "$($a.words)".Trim().Length -lt 3) { return "no Spec approval with the operator's own words in board state (spec-agreed.ps1 -Words records it)" }
        if (-not $a.sha256 -or -not $a.path) { return "the operator's approval is not bound to a spec version (spec-agreed.ps1 records it)" }
        if ($a.presented -and -not $a.accepted.Contains($a.presented)) { return "the operator has not approved the version last presented to him" }
        $file = Resolve-SpecPath $Root $a.path
        if (-not $file -and $st.presented) { $file = Resolve-SpecPath $Root "$($st.presented['path'])" }
        if (-not $file) { return "the approved spec $($a.path) is missing" }
        if (-not ($a.accepted | Where-Object { Test-TextHash $file $_ })) { return "the spec changed after the operator approved it; record a small fix with spec-fix.ps1, or get his approval again" }
        # Approvals recorded before #248 carry no terms hash and are not checked.
        $terms = if ($st.approval) { "$($st.approval['termsSha256'])" } else { '' }
        if ($terms -and $terms -ne (Get-RecordTermsHash $Text)) { return "the item record's Permanent names, Cause: or Fix: changed after the operator approved the spec; present the spec again and get his approval" }
        return $null
    }
    if (-not (Get-SpecAgreed $Text)) { return "no 'Spec agreed:' line with the operator's own words" }
    $agreed = [regex]::Matches($Text, '(?m)^Spec agreed:') | Select-Object -Last 1
    $ver = [regex]::Matches($Text, '(?m)^Spec version:[ \t]*(?<p>\S+)[ \t]+sha256[ \t]+(?<h>[0-9a-f]{64})[ \t]*$') | Select-Object -Last 1
    if (-not $ver -or $ver.Index -lt $agreed.Index) { return "the operator's approval is not bound to a spec version (spec-agreed.ps1 records it)" }
    # The approval is bound to exactly the latest version presented to him. A presentation after his approval of the
    # same text (the file only moved, say) does not need his approval again.
    $presented = @([regex]::Matches($Text, '(?m)^Spec presented:[ \t]*(?<p>\S+)[ \t]+sha256[ \t]+(?<h>[0-9a-f]{64})[ \t]*$'))
    if (-not $presented) { return "no 'Spec presented:' line: the spec was never presented to the operator" }
    $shown = $presented[-1]
    $bound = [regex]::Matches($Text, '(?m)^Spec version:[ \t]*(?<p>\S+)[ \t]+sha256[ \t]+(?<h>[0-9a-f]{64})[ \t]*$') | Where-Object { $_.Index -gt $agreed.Index } | Select-Object -First 1
    $before = $presented | Where-Object { $_.Index -lt $agreed.Index } | Select-Object -Last 1
    if ($before -and $bound.Groups['h'].Value -ne $before.Groups['h'].Value -and $shown.Groups['h'].Value -ne $bound.Groups['h'].Value) { return "the approval is bound to a version other than the one presented to the operator" }
    if (-not $before -and $shown.Groups['h'].Value -ne $bound.Groups['h'].Value) { return "the approval is bound to a version other than the one presented to the operator" }
    # Small fixes made after his approval (his own answers written in, typing mistakes) keep it, when each is recorded
    # by spec-fix.ps1 as "Spec fix: <path> sha256 <old> -> <new>: <what was fixed>", starting from the approved version.
    $accepted = [Collections.Generic.List[string]]::new(); $accepted.Add($bound.Groups['h'].Value)
    $lastFix = $null
    foreach ($fx in [regex]::Matches($Text, '(?m)^Spec fix:[ \t]*\S+[ \t]+sha256[ \t]+(?<o>[0-9a-f]{64})[ \t]*->[ \t]*(?<n>[0-9a-f]{64}):') | Where-Object { $_.Index -gt $agreed.Index }) {
        if (-not $accepted.Contains($fx.Groups['o'].Value)) { return "a 'Spec fix:' starts from a version the operator did not approve" }
        $accepted.Add($fx.Groups['n'].Value); $lastFix = $fx
    }
    # A version presented after his approval needs it, unless a small fix recorded later replaced that version.
    if ($shown.Index -gt $agreed.Index -and -not $accepted.Contains($shown.Groups['h'].Value) -and -not ($lastFix -and $lastFix.Index -gt $shown.Index)) { return "the operator has not approved the version last presented to him" }
    $file = Resolve-SpecPath $Root $ver.Groups['p'].Value
    if (-not $file) { $file = Resolve-SpecPath $Root $shown.Groups['p'].Value }
    if (-not $file) { return "the approved spec $($ver.Groups['p'].Value) is missing" }
    if (-not ($accepted | Where-Object { Test-TextHash $file $_ })) { return "the spec changed after the operator approved it; record a small fix with spec-fix.ps1, or get his approval again" }
    $null
}

function Get-SkillText([string]$Extension, [string]$CommandFile) {
    # The agent skill Spec Kit generates from an extension command: the same text, with the skill front matter.
    $t = (Get-Content $CommandFile -Raw) -replace "`r`n", "`n"
    $m = [regex]::Match($t, '(?s)\A---\n(.*?)\n---\n(.*)\z')
    $desc = [regex]::Match($m.Groups[1].Value, '(?m)^description:\s*(.+)$').Groups[1].Value.Trim().Trim('"')
    if ($desc -match ": |^[\[\]{}&*!|>%@``#,?'""-]") { $desc = "'" + $desc.Replace("'", "''") + "'" }
    $name = "speckit-$Extension-$([IO.Path]::GetFileNameWithoutExtension($CommandFile))"
    # Spec Kit v1.4.2+ records the extension's version (extension.yml) as metadata.version, after source (#180).
    $yml = Join-Path (Split-Path (Split-Path $CommandFile -Parent) -Parent) 'extension.yml'
    $ver = if (Test-Path $yml) { [regex]::Match((Get-Content $yml -Raw), '(?m)^\s+version:\s*"?([^"\s]+)"?').Groups[1].Value } else { '' }
    $verLine = if ($ver -and $ver -ne 'unknown') { "`n  version: $ver" } else { '' }
    "---`nname: $name`ndescription: $desc`ncompatibility: Requires spec-kit project structure with .specify/ directory`nmetadata:`n  author: nkdAgility`n  source: ${Extension}:commands/$(Split-Path $CommandFile -Leaf)$verLine`n---`n" + $m.Groups[2].Value
}

function Resolve-SkillsFolder([string]$Path) {
    # A skills folder may be a link (the Hub's .claude/skills points at platform/capabilities/skills). Its target is
    # resolved against the link's own folder, not the current directory, so files under it can be read.
    $i = Get-Item $Path -Force -ErrorAction SilentlyContinue
    # A real link is followed first. Git on Windows can create a file-type link to a folder (in a worktree, say): it
    # looks like an empty file and cannot be read, but its target is the folder.
    if ($i -and $i.LinkType -and $i.Target) {
        $t = "$(@($i.Target)[0])"
        $abs = if ([IO.Path]::IsPathRooted($t)) { $t } else { [IO.Path]::GetFullPath((Join-Path (Split-Path $Path -Parent) $t)) }
        if (Test-Path $abs -PathType Container) { return $abs }
    }
    # Where git checks out symlinks as plain files (core.symlinks false), the link is a small file holding its target
    # path: that path is the folder (ADMP's .claude/skills holds "../.agents/skills").
    if ($i -is [IO.FileInfo] -and $i.Length -lt 512) {
        $t = (Get-Content $Path -Raw).Trim()
        if ($t -and $t -notmatch '[\r\n]') {
            $abs = if ([IO.Path]::IsPathRooted($t)) { $t } else { [IO.Path]::GetFullPath((Join-Path (Split-Path $Path -Parent) $t)) }
            if (Test-Path $abs -PathType Container) { return $abs }
        }
        return $Path
    }
    if (-not $i -or -not $i.LinkType -or -not $i.Target) { return $Path }
    $t = "$(@($i.Target)[0])"
    if ([IO.Path]::IsPathRooted($t)) { $t } else { [IO.Path]::GetFullPath((Join-Path (Split-Path $Path -Parent) $t)) }
}

function Get-SkillCopies([string]$Target, [string]$Extension, [string]$Name) {
    # Every generated copy of one skill in a target repo: the extension's .specify-dev/agent-commands/<agent>/ copy,
    # and each agent's own skills folder (a dot folder at the repo root). Copies that are links are left out.
    $found = @(Get-ChildItem (Join-Path $Target ".specify/extensions/$Extension/.specify-dev/agent-commands") -Directory -ErrorAction SilentlyContinue |
        ForEach-Object { Join-Path $_.FullName "$Name/SKILL.md" })
    $found += @(Get-ChildItem $Target -Directory -Force -Filter '.*' -ErrorAction SilentlyContinue |
        ForEach-Object { Join-Path (Resolve-SkillsFolder (Join-Path $_.FullName 'skills')) "$Name/SKILL.md" })
    @($found | Where-Object { (Test-Path $_) -and -not (((Get-Content $_ -Raw) -replace "`r`n", "`n") -match '^\.\./') })
}

# The files nkda-speckit syncs into a repo: its extensions as copied, and the skills generated from their commands.
# Only the nkda-speckit sync changes them; a change made in the repo is lost at the next sync, or drifts from it.
function Test-IsSyncedPath([string]$Rel) {
    $r = $Rel.Replace('\', '/').TrimStart('/')
    $r -match '^\.specify/extensions/' -or $r -match '(^|/)speckit-(workflow-gates|agent-evidence|engineering-checks|common)-[^/]+/'
}

# Why a commit's change to synced files is not the nkda-speckit sync, or $null when it is: every synced file it
# changes must be exactly nkda-speckit's copy at the sharedCommit the commit records (as sync-to-repo.ps1 writes it).
function Get-SyncedChangeRefusal([string]$Dir, [string]$Commit, [string]$Source) {
    $files = @(git -C $Dir diff-tree --no-commit-id --name-only -r --root $Commit | Where-Object { Test-IsSyncedPath $_ })
    if (-not $files) { return $null }
    $short = $Commit.Substring(0, [Math]::Min(8, $Commit.Length))
    $why = "commit $short changes $($files[0]), a file nkda-speckit syncs; only the nkda-speckit sync changes it"
    $cfgText = git -C $Dir show "$($Commit):.specify/memory/workflow.json" 2>$null
    $shared = if ($LASTEXITCODE -eq 0 -and "$cfgText" -match '"sharedCommit"\s*:\s*"([0-9a-f]{7,40})"') { $Matches[1] } else { $null }
    if (-not $shared -or -not $Source -or -not (Test-Path $Source)) { return "$why (and it records no sharedCommit, or nkda-speckit's checkout is not found, to check it against)." }
    $tmp = Join-Path ([IO.Path]::GetTempPath()) "nkda-sync-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
    New-Item -ItemType Directory -Force $tmp | Out-Null
    try {
        foreach ($f in $files) {
            $mine = git -C $Dir show "$($Commit):$f" 2>$null; $present = $LASTEXITCODE -eq 0
            $mine = (@($mine) -join "`n").TrimEnd("`n")
            if ($f -match '^\.specify/extensions/(?<rel>.+)$' -and $f -notmatch '/\.specify-dev/') {
                $want = git -C $Source show "$($shared):extensions/$($Matches['rel'])" 2>$null; $exists = $LASTEXITCODE -eq 0
            } elseif ($f -match '(^|/)speckit-(?<ext>workflow-gates|agent-evidence|engineering-checks|common)-(?<name>[^/]+)/SKILL\.md$') {
                $cmdText = git -C $Source show "$($shared):extensions/$($Matches['ext'])/commands/$($Matches['name']).md" 2>$null; $exists = $LASTEXITCODE -eq 0
                if ($exists) { $cf = Join-Path $tmp "$($Matches['name']).md"; Set-Content $cf (@($cmdText) -join "`n") -NoNewline -Encoding utf8; $want = Get-SkillText $Matches['ext'] $cf }
            } else { $exists = $false; $want = $null }
            $want = (@($want) -join "`n").TrimEnd("`n")
            if ($present -ne $exists -or ($present -and $mine -cne $want)) { return "$why, and $f is not nkda-speckit's copy at $($shared.Substring(0, 7))." }
        }
    } finally { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    $null
}

function Get-SharedDriftAt([string]$Source, [string]$Target, [string]$Commit) {
    # The shared drift against a commit of nkda-speckit (the one the repo last synced), not its live checkout, so work
    # in progress there never blocks an item. With no commit, the live checkout.
    if (-not $Commit) { return @(Get-SharedDrift $Source $Target) | ForEach-Object { $_ } }
    $tmp = Join-Path ([IO.Path]::GetTempPath()) "nkda-shared-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
    New-Item -ItemType Directory -Force $tmp | Out-Null
    try {
        # A zip, unpacked by PowerShell itself: a tar on the PATH may be one (Git's own, say) that cannot read C: paths.
        git -C $Source archive --format=zip -o (Join-Path $tmp 'shared.zip') $Commit extensions 2>$null
        if ($LASTEXITCODE -ne 0) { throw "sharedCommit $Commit is not a commit in $Source" }
        try { Expand-Archive (Join-Path $tmp 'shared.zip') -DestinationPath $tmp -Force } catch { throw "could not unpack sharedCommit ${Commit}: $_" }
        @(Get-SharedDrift $tmp $Target) | ForEach-Object { $_ }
    } finally { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
}

function Get-SharedDrift([string]$Source, [string]$Target) {
    # Every shared file in a target repo that is missing or differs from nkda-speckit: the extensions as copied,
    # and the skills generated from their commands.
    $drift = [Collections.Generic.List[string]]::new()
    $srcExt = (Resolve-Path (Join-Path $Source 'extensions')).Path
    $root = (Resolve-Path $Target).Path.TrimEnd('\', '/')
    foreach ($f in Get-ChildItem $srcExt -Recurse -File) {
        $rel = $f.FullName.Substring($srcExt.Length).TrimStart('\', '/').Replace('\', '/')
        $copy = Join-Path $root ".specify/extensions/$rel"
        if (-not (Test-Path $copy)) { $drift.Add(".specify/extensions/$rel (missing)"); continue }
        if (((Get-Content $f.FullName -Raw) -replace "`r`n", "`n") -cne ((Get-Content $copy -Raw) -replace "`r`n", "`n")) { $drift.Add(".specify/extensions/$rel") }
    }
    foreach ($e in Get-ChildItem $srcExt -Directory) {
        foreach ($c in Get-ChildItem (Join-Path $e.FullName 'commands') -Filter *.md -ErrorAction SilentlyContinue) {
            $n = "speckit-$($e.Name)-$($c.BaseName)"; $want = Get-SkillText $e.Name $c.FullName
            foreach ($p in Get-SkillCopies $root $e.Name $n) {
                if ((((Get-Content $p -Raw) -replace "`r`n", "`n")) -cne $want) { $drift.Add($p.Substring($root.Length + 1).Replace('\', '/')) }
            }
            # A skills folder that holds this extension's other skills must hold this one too.
            $folders = @(Get-ChildItem (Join-Path $root ".specify/extensions/$($e.Name)/.specify-dev/agent-commands") -Directory -ErrorAction SilentlyContinue | ForEach-Object FullName) +
                @(Get-ChildItem $root -Directory -Force -Filter '.*' -ErrorAction SilentlyContinue | ForEach-Object { Join-Path $_.FullName 'skills' } | Where-Object { Test-Path $_ })
            foreach ($dir in $folders) {
                if ((Get-ChildItem $dir -Directory -Filter "speckit-$($e.Name)-*" -ErrorAction SilentlyContinue) -and -not (Test-Path (Join-Path $dir "$n/SKILL.md"))) {
                    $drift.Add("$((Join-Path $dir $n).Substring($root.Length + 1).Replace('\', '/'))/SKILL.md (missing)")
                }
            }
        }
    }
    , $drift
}

function Get-Section([string]$Text, [string]$Name) {
    # The evidence is the body, then comments, then the WKR, so the last section with the name is the current one.
    # A section ends only at a heading of its own level or higher, so its sub-headings stay inside it.
    $m = @(foreach ($n in 2..4) { [regex]::Matches($Text, "(?ms)^#{$n}[ \t]*$([regex]::Escape($Name))[ \t]*\n(.*?)(?=^#{1,$n}\s|\z)") }) | Sort-Object Index | Select-Object -Last 1
    if ($m) { $m.Groups[1].Value.Trim() } else { $null }
}

# The workflow's own records (each move, which worker owns an item, restarts) are kept in the main checkout's
# .specify/manager/board-state.json, never on the issue: the item being in its state is the record the operator sees.
$script:BoardStatePathCache = @{}
function Get-BoardStatePath {
    # Read safely: a script that never set it (record-approval.ps1, say) gets the current folder.
    $sr = Get-Variable -Scope Script -Name StoreRoot -ValueOnly -ErrorAction Ignore
    $root = if ($sr) { $sr } else { '.' }
    # Found once per folder: it runs git, and a pass asks for it for every item (#185).
    $ck = try { (Resolve-Path -LiteralPath $root -ErrorAction Stop).ProviderPath } catch { return Get-BoardStatePathUncached $root }
    if ($script:BoardStatePathCache.ContainsKey($ck)) { return $script:BoardStatePathCache[$ck] }
    $script:BoardStatePathCache[$ck] = Get-BoardStatePathUncached $root
    $script:BoardStatePathCache[$ck]
}
function Get-BoardStatePathUncached([string]$root) {
    $common = git -C $root rev-parse --git-common-dir 2>$null
    $main = $root
    if ($LASTEXITCODE -eq 0 -and $common) {
        $abs = if ([IO.Path]::IsPathRooted($common)) { $common } else { Join-Path $root $common }
        $main = Split-Path ([IO.Path]::GetFullPath($abs)) -Parent
    }
    Join-Path $main '.specify/manager/board-state.json'
}
# Read once while the file is unchanged (its time and size): a pass asks for it for every item (#185).
$script:BoardStateCache = @{}
function Read-BoardState {
    $p = Get-BoardStatePath
    if (-not (Test-Path $p)) { return @{} }
    $f = Get-Item $p; $key = "$($f.FullName)|$($f.LastWriteTimeUtc.Ticks)|$($f.Length)"
    if ($script:BoardStateCache.ContainsKey('key') -and $script:BoardStateCache['key'] -eq $key) { return $script:BoardStateCache['state'] }
    $s = Get-Content $p -Raw | ConvertFrom-Json -AsHashtable
    $script:BoardStateCache = @{ key = $key; state = $s }
    $s
}
# .specify/manager/ holds runtime state only: it ignores itself, so it never shows as untracked.
function New-ManagerDir([string]$Dir) { New-Item -ItemType Directory -Force $Dir | Out-Null; $g = Join-Path $Dir '.gitignore'; if (-not (Test-Path $g)) { Set-Content $g '*' -Encoding utf8 } }
function Write-BoardState($State) { $p = Get-BoardStatePath; New-ManagerDir (Split-Path $p); $State | ConvertTo-Json -Depth 8 | Set-Content $p -Encoding utf8 }
function Get-ItemRecord($State, $Id) { $k = "$Id"; if (-not $State.ContainsKey($k)) { $State[$k] = @{ moves = @(); wkr = $null } }; $State[$k] }
function Add-StoredMove($Id, $Record) { $s = Read-BoardState; $r = Get-ItemRecord $s $Id; $r.moves = @(@($r.moves) + @($Record)); Write-BoardState $s }
function Get-StoredWkr($Id) { $s = Read-BoardState; $k = "$Id"; if ($s.ContainsKey($k)) { $s[$k].wkr } else { $null } }
function Set-StoredWkr($Id, [string]$Wkr) { $s = Read-BoardState; (Get-ItemRecord $s $Id).wkr = $Wkr; Write-BoardState $s }
function Get-StoredApproval($Id, [string]$Name) { $s = Read-BoardState; $k = "$Id"; if ($s.ContainsKey($k) -and $s[$k]['approvals'] -and $s[$k]['approvals'].ContainsKey($Name)) { $s[$k]['approvals'][$Name] } else { $null } }
function Set-StoredApproval($Id, [string]$Name, [string]$Words) {
    $s = Read-BoardState; $r = Get-ItemRecord $s $Id
    if (-not $r['approvals']) { $r['approvals'] = @{} }
    $r['approvals'][$Name] = @{ words = $Words; at = (Get-Date).ToUniversalTime().ToString('o') }; Write-BoardState $s
}
# Route 3 (spec/change-routes.md): the repo's own workflow and rules, which its manager changes straight on main once the
# operator has approved the exact text. These files are: .specify/memory/workflow.json, notes.md and the repo-root rule
# files named in capitals (AGENTS.md and the like), never README.md.
# An architecture doc (the architect's): lexicon, architecture, rules or seams at the top of docsRoot, or a system's
# architecture, rules or contracts one folder below it.
function Test-ArchitectureDoc([string]$Path, [string]$DocsRoot) {
    $rel = $Path.Replace('\', '/').TrimStart('/'); $dr = [regex]::Escape($DocsRoot.Replace('\', '/').Trim('/'))
    $rel -match "^$dr/(lexicon|architecture|rules|seams)\.md$" -or $rel -match "^$dr/[^/]+/(architecture|rules|contracts)\.md$"
}
# Who alone changes this doc: 'designer' (the design folder and the page list), 'architect' (everything else under docs/
# and docsRoot), or $null for a file that is not a doc. A repo without that agent (designer or architect false in
# workflow.json) has no owner for its part. $Config is the repo's workflow.json as a hashtable.
function Get-DocOwner([string]$Path, $Config) {
    if ($Config -isnot [System.Collections.IDictionary]) { return $null }
    $rel = $Path.Replace('\', '/') -replace '^(\./|/)+', ''
    $dir = { param($v, $d) $s = "$v".Trim().Replace('\', '/').Trim('/'); if ($s) { $s } else { $d } }
    $canvas = & $dir $Config['designCanvas'] 'docs/design-canvas'; $root = & $dir $(if ($Config['docsRoot']) { $Config['docsRoot'] } else { $Config['specRoot'] }) 'docs/specs'; $pages = & $dir $Config['designPages'] ''
    $in = { param($d) $rel.StartsWith("$d/", [StringComparison]::OrdinalIgnoreCase) }
    if ($Config['designer'] -ne $false -and ((& $in $canvas) -or ($pages -and $rel -ieq $pages))) { return 'designer' }
    if ($Config['architect'] -ne $false -and ((& $in 'docs') -or (& $in $root))) { return 'architect' }
    $null
}
# Why this commit may not carry the docs it does, or $null: a design: commit changes only the designer's docs, an
# architecture: commit only the architect's, and any other commit (made since that became the rule) none.
function Get-DocCommitProblem([string]$Root, [string]$Commit, $Config) {
    $subject = "$(git -C $Root log -1 --format=%s $Commit)"
    $kind = if ($subject -match '^design(\([^)]*\))?!?:') { 'designer' } elseif ($subject -match '^architecture(\([^)]*\))?!?:') { 'architect' } else { $null }
    if ([DateTimeOffset]::Parse("$(git -C $Root log -1 --format=%cI $Commit)") -lt [DateTimeOffset]::Parse($script:DocsOwnedFrom)) { return $null }
    foreach ($f in @(git -C $Root diff-tree --no-commit-id --name-only -r --root $Commit)) {
        $o = Get-DocOwner $f $Config
        if ($o -and $o -ne $kind) { return "commit $($Commit.Substring(0, 8)) ($subject) changes $f, which only the $o changes" }
    }
    $null
}
# The docs a branch's own commits change, made since only the designer and the architect may (work already committed stays).
# What those two put on origin/main is not the branch's own.
$script:DocsOwnedFrom = '2026-12-31T00:00:00Z'
function Get-BranchDocs([string]$Root = '.', $Config, [string]$Base = 'origin/main') {
    $own = @(git -C $Root rev-list --no-merges "--since=$($script:DocsOwnedFrom)" "$Base..HEAD" 2>$null | ForEach-Object { git -C $Root diff-tree --no-commit-id --name-only -r --root $_ })
    $now = @(git -C $Root diff --name-only "$Base...HEAD" 2>$null)
    @($own | Select-Object -Unique | Where-Object { $_ -in $now -and (Get-DocOwner $_ $Config) })
}
function Test-RepoRuleFile([string]$Path) {
    $rel = $Path.Replace('\', '/').TrimStart('/')
    $rel -ceq '.specify/memory/workflow.json' -or $rel -ceq 'notes.md' -or ($rel -cmatch '^[A-Z]+\.md$' -and $rel -cne 'README.md')
}
# A route 3 change approval: the operator's words and the git blob id of each file's exact approved text.
function Add-StoredChange([string]$Id, [string]$Words, [hashtable]$Blobs) {
    $s = Read-BoardState
    if (-not $s.ContainsKey('changes')) { $s['changes'] = @{} }
    $s['changes'][$Id] = @{ words = $Words; files = $Blobs; at = (Get-Date).ToUniversalTime().ToString('o') }
    Write-BoardState $s
}
function Get-StoredChange([string]$Id) { $s = Read-BoardState; if ($s.ContainsKey('changes') -and $s['changes'].ContainsKey($Id)) { $s['changes'][$Id] } else { $null } }
# Whether any recorded change approved this exact text (blob id) of this file.
function Test-ApprovedChangeBlob([string]$Path, [string]$Blob) {
    $s = Read-BoardState
    if (-not $s.ContainsKey('changes')) { return $false }
    foreach ($c in $s['changes'].Values) { if ($c['files'] -and "$($c['files'][$Path])" -eq $Blob) { return $true } }
    $false
}
# The confidence a gate's evidence recorded (the Output Done figure merge.ps1 reads), kept in board state because the
# reviews file it came from is removed before the pull request is marked ready.
function Get-StoredConfidence($Id, [string]$Gate) { $s = Read-BoardState; $k = "$Id"; if ($s.ContainsKey($k) -and $s[$k]['confidence'] -and $s[$k]['confidence'].ContainsKey($Gate)) { $s[$k]['confidence'][$Gate] } else { $null } }
function Set-StoredConfidence($Id, [string]$Gate, [int]$Value) {
    $s = Read-BoardState; $r = Get-ItemRecord $s $Id
    if (-not $r['confidence']) { $r['confidence'] = @{} }
    $r['confidence'][$Gate] = @{ value = $Value; at = (Get-Date).ToUniversalTime().ToString('o') }; Write-BoardState $s
}
# The end-to-end proof (#266): the repo's harness run (its "e2eProof" command, record-proof.ps1 records it), kept against
# the commit it ran on. A merge needs one for the pull request's head commit, so any later push needs a new run.
function Set-StoredProof($Id, [string]$Sha, [string]$Summary) {
    $s = Read-BoardState; $r = Get-ItemRecord $s $Id
    $r['e2eProof'] = @{ sha = $Sha; summary = $Summary; full = $true; at = (Get-Date).ToUniversalTime().ToString('o') }; Write-BoardState $s
}
# Targeted runs (proof-targeted.ps1): a few scenarios run while iterating. Kept as evidence, never as the proof.
function Add-StoredTargetedRun($Id, [string]$Sha, [string]$Scenarios, [bool]$Passed) {
    $s = Read-BoardState; $r = Get-ItemRecord $s $Id
    $r['targetedRuns'] = @(@($r['targetedRuns'] | Where-Object { $_ }) + @(@{ sha = $Sha; scenarios = $Scenarios; passed = $Passed; at = (Get-Date).ToUniversalTime().ToString('o') }) | Select-Object -Last 20)
    Write-BoardState $s
}
function Get-StoredProof($Id) { $s = Read-BoardState; $k = "$Id"; if ($s.ContainsKey($k)) { $s[$k]['e2eProof'] } else { $null } }
# A Bug's reproduction (#37): what repro-check.ps1 ran in the item's own worktree, the main commit it ran on, its exit
# code and output, and how many commits the branch had ahead of origin/main then. Kept as written by what ran it.
function Set-StoredRepro($Id, [string]$Command, [string]$Sha, [int]$Exit, [string]$Output, [int]$Ahead) {
    $s = Read-BoardState; $r = Get-ItemRecord $s $Id
    $r['repro'] = @{ command = $Command; sha = $Sha; exit = $Exit; output = $Output; ahead = $Ahead; at = (Get-Date).ToUniversalTime().ToString('o') }; Write-BoardState $s
}
function Get-StoredRepro($Id) { $s = Read-BoardState; $k = "$Id"; if ($s.ContainsKey($k)) { $s[$k]['repro'] } else { $null } }
# Why the item's reproduction does not stand, or $null when it does.
function Get-ReproProblem([string]$Evidence, $Id, [string]$Name = 'Reproduction') {
    $sec = Get-Section $Evidence $Name
    if (-not $sec) { return "no '$Name' section" }
    $r = Get-StoredRepro $Id
    if (-not $r) { return "no reproduction recorded by repro-check.ps1" }
    if (-not "$($r['command'])".Trim()) { return "the recorded reproduction names no command" }
    if ("$($r['sha'])" -notmatch '^[0-9a-f]{7,40}$') { return "the recorded reproduction names no main commit" }
    if ([int]$r['exit'] -eq 0) { return "the recorded reproduction passed on main: it does not show the bug" }
    if (-not "$($r['output'])".Trim()) { return "the recorded reproduction kept no failing output" }
    if ($null -eq $r['ahead'] -or [int]$r['ahead'] -ne 0) { return "the reproduction ran after the branch had commits ahead of origin/main" }
    if ($sec -notmatch [regex]::Escape("$($r['sha'])".Substring(0, 7))) { return "'$Name' does not name the main commit the recorded reproduction ran on" }
    $null
}
# The scenarios named in 'End-to-end scenarios' that the repo's harness does not list, or $null when every one is listed
# (or the section says 'None: <reason>', or the repo has no harness). The harness's list is the repo's own: e2eScenarios
# (names) in its workflow.json; with none set it passes with a note. Throws when the section cannot be read.
function Get-UnrunnableScenarios([string]$Evidence, $Config, [string]$Root = '.') {
    if (-not $Config -or -not $Config.ContainsKey('e2eProof') -or -not "$($Config.e2eProof)") { return $null }
    $sec = Get-Section $Evidence 'End-to-end scenarios'
    if (-not $sec) { throw "no 'End-to-end scenarios' section" }
    if ($sec -match '^(?i)none:[ \t]*\S{3,}') { return $null }
    if (-not ($Config.ContainsKey('e2eScenarios') -and @($Config.e2eScenarios).Count)) {
        [Console]::Error.WriteLine("note: scenario names not checked: add e2eScenarios (the harness's scenario names) to .specify/memory/workflow.json")
        return $null
    }
    $listed = @($Config.e2eScenarios | ForEach-Object { "$_".Trim() } | Where-Object { $_ })
    if (-not $listed.Count) { throw "the harness lists no scenarios" }
    $named = @([regex]::Matches($sec, '(?m)^[ \t]*[-*][ \t]+(?<n>[^\n]+)$') | ForEach-Object {
        $n = $_.Groups['n'].Value.Trim()
        $b = [regex]::Match($n, '`([^`]+)`')
        if ($b.Success) { $b.Groups[1].Value.Trim() } else { ($n -split '[ \t]*(?::|—| - )[ \t]*', 2)[0].Trim() }
    })
    if (-not $named.Count) { throw "'End-to-end scenarios' names no scenario ('- <name>') and does not say 'None: <reason>'" }
    $bad = @($named | Where-Object { $_ -notin $listed })
    if ($bad.Count) { $bad } else { $null }
}
# Why the 'Feature check' section does not cover the repo's feature list, or $null when it does (or the repo sets no
# featureList). The list file holds one feature per list item ('- <name>' or '- `name`: ...'); the section needs, for
# each, a line naming it with 'phone' and one with 'desktop', each marked checked ('[x]' or 'checked', not 'not checked').
function Get-FeatureCheckProblem([string]$Evidence, $Config, [string]$Root = '.') {
    if (-not $Config -or -not $Config.ContainsKey('featureList') -or -not "$($Config.featureList)".Trim()) { return $null }
    $f = Join-Path $Root "$($Config.featureList)"
    if (-not (Test-Path $f -PathType Leaf)) { return "featureList names $($Config.featureList), which does not exist" }
    $features = @([regex]::Matches(((Get-Content $f -Raw) -replace "`r`n", "`n"), '(?m)^[ \t]*[-*][ \t]+(?:\[[ xX]\][ \t]+)?(?<n>[^\n]+)$') | ForEach-Object {
        $n = $_.Groups['n'].Value.Trim(); $b = [regex]::Match($n, '`([^`]+)`')
        if ($b.Success) { $b.Groups[1].Value.Trim() } else { ($n -split '[ \t]*(?::|—| - )[ \t]*', 2)[0].Trim() }
    } | Where-Object { $_ } | Select-Object -Unique)
    if (-not $features.Count) { return "$($Config.featureList) lists no features ('- <name>')" }
    $sec = Get-Section $Evidence 'Feature check'
    if (-not $sec) { return "no 'Feature check' section" }
    $lines = @($sec -split "`n")
    $missing = @(foreach ($ft in $features) {
        foreach ($w in 'phone', 'desktop') {
            $ok = @($lines | Where-Object { $_.IndexOf($ft, [StringComparison]::OrdinalIgnoreCase) -ge 0 -and $_ -match "(?i)\b$w\b" -and $_ -match '(?i)\[x\]|(?<!not )\bchecked\b' -and $_ -notmatch '(?i)\bnot checked\b' }).Count
            if (-not $ok) { "$ft at $w width" }
        }
    })
    if ($missing.Count) { "not checked: $($missing -join ', ')" } else { $null }
}
# The item's pull request through the adapter: @{ state; isDraft; body }, or $null when it has none.
function Get-ItemPr($Adapter, $Item) {
    if ($Adapter -and $Adapter.ContainsKey('GetPr')) { return (& $Adapter.GetPr $Item) }
    if ($Item.pr) { return $Item.pr }
    $null
}
# Whether the agreed spec defers the end-to-end proof until after release: its 'End-to-end scenarios' holds the fixed line 'Proof: after release'.
function Test-ProofDeferred([string]$Evidence) {
    $sec = Get-Section $Evidence 'End-to-end scenarios'
    [bool]($sec -and [regex]::IsMatch($sec, '(?m)^[ \t]*Proof: after release[ \t]*$'))
}
# Why the item has no end-to-end proof for $Sha, or $null when it has one (or the repo names no proof command).
# Is this a code change? A changed file is code unless it is documentation, text or a record: .md, .txt, .rst, .adoc
# and image files anywhere, and anything under docs/, specs/ or .specify/ (the repo adds its own with nonCodePaths in
# workflow.json). A proof or review of $From still stands for $To when no file between them is code, and an item
# whose whole change is non-code needs no proof (the operator, 2026-12-15). Unknown commits count as code.
function Test-CodeFile([string]$Path, $Config) {
    $rel = $Path.Replace('\', '/').TrimStart('/')
    if ($rel -match '(?i)\.(md|markdown|txt|rst|adoc|png|jpe?g|gif|svg|webp)$') { return $false }
    # Repo housekeeping files never change what the code does.
    if ($rel -match '(?i)(^|/)(\.gitignore|\.gitattributes|\.editorconfig|\.markdownlint[^/]*|CODEOWNERS|LICENSE)$') { return $false }
    $non = @('docs/', 'specs/', '.specify/')
    if ($Config -is [System.Collections.IDictionary]) { if ($Config.Contains('nonCodePaths') -and $Config['nonCodePaths']) { $non += @($Config['nonCodePaths']) } }
    elseif ($Config -and $Config.PSObject.Properties['nonCodePaths'] -and $Config.nonCodePaths) { $non += @($Config.nonCodePaths) }
    foreach ($p in $non) {
        $p = "$p".Replace('\', '/').TrimStart('/')
        if ($p.EndsWith('/')) { if ($rel.StartsWith($p, [StringComparison]::OrdinalIgnoreCase)) { return $false } }
        elseif ($rel -ieq $p -or $rel.StartsWith("$p/", [StringComparison]::OrdinalIgnoreCase)) { return $false }
    }
    $true
}
# A source file's code with its comments and whitespace removed, strings kept as written: two versions that differ
# only in comments (doc comments included) or layout give the same text. Comment styles go by extension; a file
# type with none known returns its text unchanged, so any change to it counts.
function Get-CodeOnly([string]$Text, [string]$Path) {
    if ($null -eq $Text) { return $null }
    $ext = [IO.Path]::GetExtension($Path).ToLowerInvariant()
    $slash = $ext -in '.cs', '.ts', '.tsx', '.js', '.jsx', '.mjs', '.cjs', '.java', '.go', '.c', '.h', '.cpp', '.hpp', '.css', '.scss', '.less', '.swift', '.kt', '.rs', '.razor', '.cshtml', '.bicep', '.json', '.jsonc'
    $hash = $ext -in '.ps1', '.psm1', '.psd1', '.py', '.sh', '.yml', '.yaml', '.toml', '.rb', '.tf', '.dockerfile'
    $xml = $ext -in '.xml', '.csproj', '.props', '.targets', '.config', '.resx', '.xaml', '.html', '.htm', '.svg'
    if (-not ($slash -or $hash -or $xml)) { return $Text }
    $sb = [System.Text.StringBuilder]::new(); $i = 0; $n = $Text.Length
    while ($i -lt $n) {
        $c = $Text[$i]; $d = if ($i + 1 -lt $n) { $Text[$i + 1] } else { [char]0 }
        if ($xml -and $c -eq '<' -and $Text.Substring($i).StartsWith('<!--')) { $e = $Text.IndexOf('-->', $i + 4); $i = if ($e -lt 0) { $n } else { $e + 3 }; continue }
        if ($c -eq '@' -and $d -eq '*' -and $ext -in '.razor', '.cshtml') { $e = $Text.IndexOf('*@', $i + 2); $i = if ($e -lt 0) { $n } else { $e + 2 }; continue }
        if ($slash -and $c -eq '/' -and $d -eq '/') { $e = $Text.IndexOf("`n", $i); $i = if ($e -lt 0) { $n } else { $e }; continue }
        if ($slash -and $c -eq '/' -and $d -eq '*') { $e = $Text.IndexOf('*/', $i + 2); $i = if ($e -lt 0) { $n } else { $e + 2 }; continue }
        if ($hash -and $c -eq '<' -and $d -eq '#' -and $ext -in '.ps1', '.psm1', '.psd1') { $e = $Text.IndexOf('#>', $i + 2); $i = if ($e -lt 0) { $n } else { $e + 2 }; continue }
        if ($hash -and $c -eq '#') { $e = $Text.IndexOf("`n", $i); $i = if ($e -lt 0) { $n } else { $e }; continue }
        if (-not $xml -and ($c -eq '"' -or $c -eq "'" -or $c -eq '`')) {
            # A string is kept whole, so a // or # inside it is not taken for a comment.
            $verbatim = $c -eq '"' -and $i -gt 0 -and $Text[$i - 1] -eq '@'
            $j = $i + 1
            while ($j -lt $n) {
                if ($Text[$j] -eq '\' -and -not $verbatim -and $ext -notin '.ps1', '.psm1', '.psd1') { $j += 2; continue }
                if ($Text[$j] -eq $c) { if ($verbatim -and $j + 1 -lt $n -and $Text[$j + 1] -eq '"') { $j += 2; continue }; break }
                $j++
            }
            [void]$sb.Append($Text, $i, [Math]::Min($j + 1, $n) - $i); $i = $j + 1; continue
        }
        if (-not [char]::IsWhiteSpace($c)) { [void]$sb.Append($c) }
        $i++
    }
    $sb.ToString()
}
# True when nothing between $From and $To changes code: changed files are all non-code (above), or code files whose
# only changes are comments, doc comments or whitespace.
function Test-NoCodeChange([string]$Root, [string]$From, [string]$To, $Config) {
    if (-not $From -or -not $To) { return $false }
    if ($From -eq $To) { return $true }
    $names = @(git -C $Root diff --name-only "$From" "$To" 2>$null)
    if ($LASTEXITCODE -ne 0) { return $false }
    foreach ($f in @($names | Where-Object { $_ -and (Test-CodeFile $_ $Config) })) {
        $a = (git -C $Root show "${From}:$f" 2>$null) -join "`n"; $aOk = $LASTEXITCODE -eq 0
        $b = (git -C $Root show "${To}:$f" 2>$null) -join "`n"; $bOk = $LASTEXITCODE -eq 0
        if (-not $aOk -or -not $bOk) { return $false }
        if ((Get-CodeOnly $a $f) -cne (Get-CodeOnly $b $f)) {
            # A fresh review of the diff (code-changed.ps1) may have found it changes nothing the software does.
            $v = Get-StoredCodeVerdict $Root $From $To $Config
            return ($v -and -not $v['code'])
        }
    }
    $true
}
# What a verdict is kept against: the code files changed between two commits, each with its content before and after. The
# same change to code has the same key in any commits, whatever else they hold.
function Get-CodeDiffKey([string]$Root, [string]$From, [string]$To, $Config) {
    $rows = @(git -C $Root diff --raw --no-abbrev --no-renames "$From" "$To" 2>$null)
    if ($LASTEXITCODE -ne 0) { return $null }
    $rows = @($rows | Where-Object { $_ -and (Test-CodeFile ($_ -split "`t", 2)[1] $Config) } | Sort-Object)
    'diff:' + [BitConverter]::ToString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($rows -join "`n"))).Replace('-', '')
}
# Verdicts from code-changed.ps1, one per change to code: whether it changes what the software does, and why. An older
# verdict is kept for its commit pair, and only one that found no change still counts.
function Get-StoredCodeVerdict([string]$Root, [string]$From, [string]$To, $Config) {
    $s = Read-BoardState; if (-not $s.ContainsKey('codeVerdicts')) { return $null }
    $k = Get-CodeDiffKey $Root $From $To $Config
    if ($k -and $s['codeVerdicts'].ContainsKey($k)) { return $s['codeVerdicts'][$k] }
    $old = $s['codeVerdicts']["$From..$To"]
    if ($old -and -not $old['code']) { $old } else { $null }
}
function Set-StoredCodeVerdict([string]$Root, [string]$From, [string]$To, $Config, [bool]$Code, [string]$Reason) {
    $k = Get-CodeDiffKey $Root $From $To $Config; if (-not $k) { return }
    $s = Read-BoardState; if (-not $s.ContainsKey('codeVerdicts')) { $s['codeVerdicts'] = @{} }
    $s['codeVerdicts'][$k] = @{ code = $Code; reason = $Reason; at = (Get-Date).ToUniversalTime().ToString('o') }; Write-BoardState $s
}
function Get-E2EProofProblem($Config, $Id, [string]$Sha, [string]$Root = '.') {
    if (-not $Config -or -not $Config.ContainsKey('e2eProof') -or -not "$($Config.e2eProof)") { return $null }
    $base = "$(git -C $Root merge-base origin/main $Sha 2>$null)".Trim()
    if ($base -and (Test-NoCodeChange $Root $base $Sha $Config)) { return $null }
    $p = Get-StoredProof $Id
    if ($p -and $p.Contains('full') -and -not $p['full']) { $p = $null }
    if (-not $p -or -not "$($p['sha'])") { return "no end-to-end proof is recorded for #${Id}: run at least one relevant end-to-end scenario on the head commit with $($Config.e2eProof)" }
    if ("$($p['sha'])" -ne $Sha -and -not (Test-NoCodeChange $Root "$($p['sha'])" $Sha $Config)) { return "#$Id's end-to-end proof ran on $("$($p['sha'])".Substring(0, [Math]::Min(8, "$($p['sha'])".Length))), and code has changed since, up to the head commit $($Sha.Substring(0, [Math]::Min(8, $Sha.Length))): run $($Config.e2eProof) again" }
    $null
}
function Get-StoredWorktree($Id) { $s = Read-BoardState; $k = "$Id"; if ($s.ContainsKey($k)) { $s[$k]['worktree'] } else { $null } }
function Set-StoredWorktree($Id, [string]$Path) { $s = Read-BoardState; $r = Get-ItemRecord $s $Id; if ($r['worktree'] -ne $Path) { $r['worktree'] = $Path; Write-BoardState $s } }

# ---------------------------------------------------------------- waits
# An agent never waits silently: every wait is one record in board state (wait.ps1), read by staffing, the stop
# hooks and the manager. A wait is cleared by the worker when it resumes, or here once its condition is gone.
$script:WaitKinds = 'operator', 'ci', 'merge-queue', 'manager', 'architect', 'designer', 'slot', 'self', 'review', 'date'
function Set-StoredWait($Id, [string]$On, [string]$What, [string]$State, [string]$Until = '') {
    $s = Read-BoardState; $r = Get-ItemRecord $s $Id
    $r['wait'] = @{ on = $On; what = $What; state = $State; at = (Get-Date).ToUniversalTime().ToString('o') }
    if ($Until) { $r['wait']['until'] = $Until }
    Write-BoardState $s
}
function Clear-StoredWait($Id) { $s = Read-BoardState; $k = "$Id"; if ($s.ContainsKey($k) -and $s[$k].ContainsKey('wait')) { $s[$k].Remove('wait'); Write-BoardState $s } }
function Get-StoredWait($Id) { $s = Read-BoardState; $k = "$Id"; if ($s.ContainsKey($k) -and $s[$k]['wait']) { $s[$k]['wait'] } else { $null } }
# Why a recorded wait no longer stands, or $null while it does.
function Get-WaitGone($Config, $Item, $Wait, $Adapter, [string]$Root = '.') {
    if ("$($Wait['state'])" -and "$($Wait['state'])" -ne "$($Item.state)") { return "#$($Item.id) moved from $($Wait['state']) to $($Item.state)" }
    $on = "$($Wait['on'])"
    if ($on -match '^item\s*#?(\d+)$') {
        $o = try { & $Adapter.GetItem $Matches[1] } catch { $null }
        if ($o -and (Test-IsFinished $Config $o.state)) { return "#$($Matches[1]) is $($o.state)" }
        return $null
    }
    switch ($on) {
        # A dated wait stands until its day (local date); on that day the manager's next run sees the item free again.
        'date' {
            $u = "$($Wait['until'])"
            if (-not $u) { return 'it names no date' }
            if ((Get-Date).ToString('yyyy-MM-dd') -ge $u) { return "its date $u has come" }
        }
        'slot' {
            $order = Get-ItemOrder $Config $Item; $i = Get-StateIndex $order $Item.state
            if ($i -lt 0 -or $i -ge $order.Count - 1) { return $null }
            $next = Get-StateDef $Config $order[$i + 1]
            if (-not $next.wipLimit) { return "$($next.name) has no WIP limit" }
            $in = Get-WipCount @(& $Adapter.GetItems) $next.name
            if ($in -lt $next.wipLimit) { return "$($next.name) has a free slot ($in of $($next.wipLimit))" }
        }
        'operator' {
            $s = Read-BoardState; $k = "$($Item.id)"
            $ap = if ($s.ContainsKey($k) -and $s[$k]['approvals']) { @($s[$k]['approvals'].Values) } else { @() }
            $newer = @($ap | Where-Object { $_ -and "$($_['at'])" -gt "$($Wait['at'])" })
            if ($newer.Count) { return 'the operator''s approval is recorded' }
        }
        { $_ -in 'ci', 'merge-queue' } {
            Push-Location $Root
            # A failed read never clears a wait: only a read that shows the pull request gone or its checks done does.
            try { $raw = gh pr list --state open --json number,headRefName,statusCheckRollup 2>$null; $ok = $LASTEXITCODE -eq 0 } catch { $ok = $false } finally { Pop-Location }
            if (-not $ok) { return $null }
            $prs = @("$raw" | ConvertFrom-Json)
            $pr = @($prs | Where-Object { "$($_.headRefName)" -match "^topic/$($Item.id)(-|$)" }) | Select-Object -First 1
            if (-not $pr) { return 'its pull request is no longer open' }
            if ($on -eq 'ci') {
                $pending = @($pr.statusCheckRollup | Where-Object { $q = $_.PSObject.Properties; ($q['status'] -and $q['status'].Value -and $q['status'].Value -ne 'COMPLETED') -or ($q['state'] -and $q['state'].Value -in 'PENDING', 'EXPECTED') })
                if (-not $pending.Count) { return 'its checks have finished' }
            }
        }
    }
    $null
}
# The item's wait while it stands. One whose condition is gone is cleared (unless -NoWrite, for read-only callers).
function Get-ItemWait($Config, $Item, $Adapter, [string]$Root = '.', [switch]$NoWrite) {
    $w = Get-StoredWait $Item.id
    if (-not $w) { return $null }
    $gone = Get-WaitGone $Config $Item $w $Adapter $Root
    if ($gone) { if (-not $NoWrite) { Clear-StoredWait $Item.id }; return $null }
    $w
}
# Whether the operator has recorded an approval for the item since it last entered $State (Specified, Accepting).
function Test-OperatorActed($Id, [string]$State) {
    $s = Read-BoardState; $k = "$Id"
    if (-not $s.ContainsKey($k)) { return $false }
    $r = $s[$k]
    $entered = @(@($r['moves']) | Where-Object { $_ -and "$($_['to'])" -eq $State } | ForEach-Object { "$($_['at'])" }) | Sort-Object | Select-Object -Last 1
    $ap = if ($r['approvals']) { @($r['approvals'].Values | ForEach-Object { "$($_['at'])" }) } else { @() }
    $spec = if ($r['spec'] -and $r['spec'] -is [System.Collections.IDictionary] -and $r['spec']['approval']) { @("$($r['spec']['approval']['at'])") } else { @() }
    [bool](@($ap + $spec | Where-Object { $_ -and (-not $entered -or $_ -gt $entered) }).Count)
}
function Format-Wait($Wait) { if ("$($Wait['on'])" -eq 'date') { return "waiting until $($Wait['until']): $($Wait['what'])" }; $who = if ("$($Wait['on'])" -eq 'operator') { 'the operator' } elseif ("$($Wait['on'])" -eq 'self') { 'its own run' } elseif ("$($Wait['on'])" -eq 'review') { 'a reviewer (Fable, blind review or a subagent)' } elseif ("$($Wait['on'])" -in 'manager', 'architect', 'designer') { "the $($Wait['on'])" } else { "$($Wait['on'])" }; "waiting on ${who}: $($Wait['what'])" }

# ---------------------------------------------------------------- the worker's next step
# The one next step for an item, read-only: kind 'step' (something to do now), 'wait' (a recorded wait stands) or
# 'none' (the item is finished). next.ps1 prints it; the stop hook reads it.
function Get-NextStep($Config, $Item, $Adapter, [string]$Root = '.') {
    $id = $Item.id; $state = "$($Item.state)"
    $def = Get-StateDef $Config $state
    if (-not $def -or $def.kind -eq 'end' -or (Test-IsFinished $Config $state)) { return @{ kind = 'none'; text = "nothing to do: #$id is $state" } }
    $w = Get-ItemWait $Config $Item $Adapter $Root -NoWrite
    if ($w) { return @{ kind = 'wait'; text = (Format-Wait $w) } }
    $rec = "wait.ps1 -Id $id"
    if ($Config.tags -and $Config.tags.blocked -and @($Item.tags) -contains $Config.tags.blocked) {
        return @{ kind = 'step'; text = "#$id is blocked: clear its cause, or record what it waits on with $rec -On <who> -What ""<what>""" }
    }
    $order = Get-ItemOrder $Config $Item
    $i = Get-StateIndex $order $state
    $to = if ($i -ge 0 -and $i -lt $order.Count - 1) { $order[$i + 1] } else { $null }
    $entry = Get-EntryState $Config
    switch ($def.kind) {
        'wait-martin' { return @{ kind = 'step'; text = "#$id is in $state, which waits on the operator: record it with $rec -On operator -What ""<what he decides>"", then end your turn with the line it prints" } }
        'wait' {
            # The wait state right after the entry state (Approved) is left by the worker's own move into the next state.
            $ei = Get-StateIndex $order $entry
            if ($ei -ge 0 -and $i -eq $ei + 1 -and $to) {
                return @{ kind = 'step'; text = "run advance.ps1 -Reason ""<why>"" to move #$id into $to; if $to is full, record $rec -On slot -What ""$to full""" }
            }
            # A queue the worker leaves by its own pull (Refined -> Specifying) is not a wait on the operator: only a
            # full next state holds it (ADMT #3430 was told to wait on him, and invented an approval).
            if ($to) {
                $t = Test-Move -Config $Config -Item $Item -To $to -Adapter $Adapter -Root $Root -SkipScripts
                if ($t.ok -or ($t.failures.Count -eq 0)) { return @{ kind = 'step'; text = "move on: run advance.ps1 -Reason ""<why>"" (#$id $state -> $to)" } }
                if (-not @($t.failures | Where-Object { $_ -notmatch ' is full \(' }).Count) { return @{ kind = 'step'; text = "$to is full: record $rec -On slot -What ""$to full""" } }
            }
            return @{ kind = 'step'; text = "#$id is in $state, which waits on the operator: record it with $rec -On operator -What ""<what he decides>""" }
        }
        default {
            if (-not $to) { return @{ kind = 'none'; text = "nothing to do: #$id is in $state, the last state on its route" } }
            $t = Test-Move -Config $Config -Item $Item -To $to -Adapter $Adapter -Root $Root -SkipScripts
            if ($t['hold']) { return @{ kind = 'step'; text = "#$id $($t.hold)" } }
            if ($t.ok) { return @{ kind = 'step'; text = "move on: run advance.ps1 -Reason ""<why>"" (#$id $state -> $to)" } }
            $missing = @($t.failures | Where-Object { $_ -notmatch ' is full \(' })
            if (-not $missing.Count) { return @{ kind = 'step'; text = "$to is full: record $rec -On slot -What ""$to full""" } }
            $more = if ($missing.Count -gt 1) { " (and $($missing.Count - 1) more: run move-state.ps1 -WhatIf for the list)" } else { '' }
            return @{ kind = 'step'; text = "#$id in ${state}: do what the move to $to still needs: $($missing[0])$more" }
        }
    }
}

# ---------------------------------------------------------------- finished items' worktrees
# When an item is Closed or Removed, its worktree and local branch are deleted. A worktree is never used for another item, and
# no worker starts while a finished item's worktree still exists (the operator, 2026-12-30).
# What a worktree holds that is not on main, one line each; none when it may go. The workflow's own files (the item's
# records, reviews and runs, the generated skills) are not code.
$script:RecordPath = '^"?(\.[^/]+/skills/|\.specify/|specs/)'
function Get-WorktreeCode([string]$Path) {
    $changed = @(git -C $Path status --porcelain --untracked-files=all 2>$null); if ($LASTEXITCODE -ne 0) { return @('could not be read') }
    $changed = @($changed | Where-Object { $_.Length -gt 3 -and $_.Substring(3) -notmatch $script:RecordPath })
    if ($changed.Count) { "has uncommitted changes: $(@($changed | Select-Object -First 3 | ForEach-Object { $_.Substring(3) }) -join ', ')$(if ($changed.Count -gt 3) { " and $($changed.Count - 3) more" })" }
    $n = git -C $Path rev-list --count origin/main..HEAD 2>$null; if ($LASTEXITCODE -ne 0) { return 'could not be compared with main' }
    if ([int]$n -eq 0 -or (Test-AllMerged $Path @())) { return }
    # Squash-merged, and main has changed the same files since: the pull request that holds its last commit has merged.
    Push-Location $Path
    try { $head = git rev-parse HEAD; $prs = @(gh api "repos/{owner}/{repo}/commits/$head/pulls" 2>$null | ConvertFrom-Json); $ok = $LASTEXITCODE -eq 0 } catch { $ok = $false } finally { Pop-Location }
    if (-not $ok -or -not @($prs | Where-Object { $_.merged_at }).Count) { "has $n commit(s) not on main" }
}
# The worktrees whose item is finished: path, branch, id, state. One that board state gives to an open item too is that
# item's. The main checkout is never one.
function Get-FinishedWorktrees($Config, $Adapter, [string]$Root = '.') {
    $full = (Resolve-Path $Root).Path; $lines = @(git -C $full worktree list --porcelain 2>$null)
    $main = [IO.Path]::GetFullPath("$(@($lines | Where-Object { $_ -match '^worktree ' })[0])".Substring(9))
    $script:StoreRoot = $full; $bs = Read-BoardState
    $state = @{}; $get = { param($n) if (-not $state.ContainsKey("$n")) { $state["$n"] = "$((& $Adapter.GetItem "$n").state)" }; $state["$n"] }
    $trees = Get-ItemWorktrees $full
    $read = Get-ItemStates $Adapter @($trees.Keys; $bs.Keys | Where-Object { $_ -match '^\d+$' -and $bs[$_] -is [System.Collections.IDictionary] -and $bs[$_]['worktree'] })
    foreach ($k in $read.Keys) { $state["$k"] = "$($read[$k].state)" }
    foreach ($id in $trees.Keys) {
        if (-not (Test-IsFinished $Config (& $get $id))) { continue }
        foreach ($p in $trees[$id]) {
            if ($p -eq $main) { continue }
            $also = @($bs.Keys | Where-Object { $_ -match '^\d+$' -and $_ -ne $id -and $bs[$_] -is [System.Collections.IDictionary] -and $bs[$_]['worktree'] -and [IO.Path]::GetFullPath($bs[$_]['worktree']).TrimEnd('\', '/') -eq $p } | Where-Object { $s = & $get $_; $s -and -not (Test-IsFinished $Config $s) })
            if ($also.Count) { continue }
            @{ id = $id; state = $state["$id"]; path = $p; branch = "$(git -C $p branch --show-current 2>$null)".Trim() }
        }
    }
}
# Deletes each finished item's worktree and local branch, and returns the ones still there with why. The workflow's own files in
# it are kept in the main checkout's .specify/manager/finished/<item>. One still open in a chat is left whole.
function Remove-FinishedWorktrees($Config, $Adapter, [string]$Root = '.') {
    $done = @(); $held = @(); $full = (Resolve-Path $Root).Path
    git -C $full fetch -q origin main 2>$null
    foreach ($t in @(Get-FinishedWorktrees $Config $Adapter $full)) {
        $code = @(Get-WorktreeCode $t.path)
        if ($code.Count) { $held += @{ id = $t.id; path = $t.path; ask = $true; why = $code -join '; ' }; continue }
        # Renamed first: Windows refuses that whole while anything runs in the folder, where a delete would stop half way.
        $away = "$($t.path)-finished"; git -C $full worktree unlock $t.path 2>$null
        $e = "$(git -C $full worktree move $t.path $away 2>&1)"
        if ($LASTEXITCODE -ne 0) { $held += @{ id = $t.id; path = $t.path; ask = $false; why = "it is still in use (archive its chat): $e" }; continue }
        $keep = Join-Path (Split-Path (Get-BoardStatePath)) "finished/$($t.id)"; New-ManagerDir (Split-Path (Get-BoardStatePath))
        $bad = $null
        foreach ($f in @(git -C $away -c core.quotepath=off ls-files --others -- specs .specify 2>$null)) {
            try { $to = Join-Path $keep $f; New-Item -ItemType Directory -Force (Split-Path $to) | Out-Null; Copy-Item -LiteralPath (Join-Path $away $f) $to -Force -ErrorAction Stop } catch { $bad = "$_" }
        }
        if ($bad) { git -C $full worktree move $away $t.path 2>$null; $held += @{ id = $t.id; path = $t.path; ask = $false; why = "its records could not be copied: $bad" }; continue }
        $e = "$(git -C $full -c core.longpaths=true worktree remove --force $away 2>&1)"
        if (Test-Path $away) { $held += @{ id = $t.id; path = $away; ask = $false; why = "it could not be deleted: $e" }; continue }
        if ($t.branch -and $t.branch -notin 'main', 'master') { git -C $full branch -D $t.branch 2>$null | Out-Null }
        $done += @{ id = $t.id; path = $t.path; branch = $t.branch }
    }
    @{ deleted = $done; held = $held }
}

# ---------------------------------------------------------------- staffing
# The worktrees on this machine whose .specify/items/current.json names each item, from git's own list (#188: a
# restarted worker works in a new worktree while board state still names the old one).
function Get-ItemWorktrees([string]$Root = '.') {
    $map = @{}
    $lines = @(git -C $Root worktree list --porcelain 2>$null)
    foreach ($l in $lines) {
        if ($l -notmatch '^worktree (.+)$') { continue }
        $wt = $Matches[1].Trim()
        $cur = Join-Path $wt '.specify/items/current.json'
        if (-not (Test-Path $cur)) { continue }
        $n = try { "$((Get-Content $cur -Raw | ConvertFrom-Json).number)" } catch { '' }
        if ($n) { if (-not $map.ContainsKey($n)) { $map[$n] = @() }; $map[$n] += [IO.Path]::GetFullPath($wt) }
    }
    $map
}
# The newest write to any session file the agent keeps for a checkout: <home>/.<agent>/projects/<path, mangled>/*.jsonl.
function Get-LastSessionWrite([string]$Path) {
    $m = ([IO.Path]::GetFullPath($Path)) -replace '[:\\/.]', '-'
    $dirs = @(Get-ChildItem $HOME -Directory -Force -Filter '.*' -ErrorAction SilentlyContinue | ForEach-Object { Join-Path $_.FullName "projects/$m" } | Where-Object { Test-Path $_ })
    @($dirs | ForEach-Object { Get-ChildItem $_ -Filter *.jsonl -File } | Sort-Object LastWriteTime | Select-Object -Last 1 | ForEach-Object LastWriteTime) | Select-Object -First 1
}
# One row per open item in a working state (a WIP limit, or In Progress): start, resume or ok. Changes nothing.
function Get-StaffingRows($Config, [string]$Root = '.', $Items, [int]$IdleMinutes = 30) {
    $full = (Resolve-Path $Root).Path
    $script:StoreRoot = $full
    $bs = Read-BoardState
    $trees = Get-ItemWorktrees $full
    $working = @($Config.states | Where-Object { $_.wipLimit -or $_.category -eq 'In Progress' } | ForEach-Object { $_.name })
    foreach ($i in @($Items | Where-Object { $_.state -in $working })) {
        $k = "$($i.id)"
        $isChild = $i -is [System.Collections.IDictionary] -and $i.Contains('parent') -and $i['parent']
        $own = if ($bs.ContainsKey($k)) { $bs[$k] } else { @{} }
        $wkr = $own['wkr']; $wt = $own['worktree']; $key = $k
        if (-not $wkr -and $isChild -and $bs.ContainsKey("$($i['parent'])")) { $p = $bs["$($i['parent'])"]; $wkr = $p['wkr']; $wt = $p['worktree']; $key = "$($i['parent'])" }
        # Every worktree that holds the item: the one board state names, and any whose current.json names it.
        $cands = @(@($wt) + @($trees[$key]) | Where-Object { $_ -and (Test-Path $_) } | Select-Object -Unique)
        $last = @($cands | ForEach-Object { Get-LastSessionWrite $_ } | Where-Object { $_ } | Sort-Object) | Select-Object -Last 1
        $live = if ($cands.Count) { $cands[0] } else { $null }
        if ($last) { $live = @($cands | Sort-Object { Get-LastSessionWrite $_ }) | Select-Object -Last 1 }
        $idle = if ($last) { [int]((Get-Date) - $last).TotalMinutes } else { $null }
        $action, $why = if (-not $wkr) { 'start', 'no worker is assigned' }
            elseif (-not $live) { 'start', "$wkr has no worktree here$(if ($wt) { " ($wt is gone)" })" }
            elseif ($null -eq $idle) { 'resume', "$wkr has no session in its worktree" }
            elseif ($idle -gt $IdleMinutes) { 'resume', "$wkr's session has written nothing for $idle minutes" }
            else { 'ok', "$wkr active $idle minutes ago" }
        [pscustomobject]@{ id = $i.id; state = $i.state; wkr = "$wkr"; worktree = "$live"; idleMinutes = $idle; action = $action; why = $why; parent = $(if ($isChild) { $i['parent'] } else { $null }) }
    }
}
# The staffing actions the manager must take: start or resume rows, leaving out an item that rightly waits (a
# recorded wait, a blocked tag, or a state that waits on the operator).
function Get-StaffingActions($Config, [string]$Root = '.', $Adapter, $Items, [int]$IdleMinutes = 30) {
    if (-not $Items) { $Items = @(& $Adapter.GetItems) }
    $blocked = if ($Config.tags) { $Config.tags.blocked } else { $null }
    $old = $null
    foreach ($r in @(Get-StaffingRows $Config $Root $Items $IdleMinutes | Where-Object { $_.action -ne 'ok' })) {
        $it = @($Items | Where-Object { "$($_.id)" -eq "$($r.id)" }) | Select-Object -First 1
        if (-not $it) { continue }
        if ($blocked -and @($it.tags) -contains $blocked) { continue }
        # A state that waits on the operator is left alone until he has acted (an approval recorded since it entered).
        if ((Get-StateDef $Config $it.state).kind -eq 'wait-martin') { continue }
        if (Get-ItemWait $Config $it $Adapter $Root -NoWrite) { continue }
        # No worker starts while a finished item's worktree still exists.
        if ($r.action -eq 'start') { if ($null -eq $old) { $old = @(Get-FinishedWorktrees $Config $Adapter $Root).Count }; if ($old) { continue } }
        @{ action = $(if ($r.action -eq 'start') { 'start-wkr' } else { 'resume-wkr' }); id = $r.id; wkr = $r.wkr; state = $r.state; worktree = $r.worktree; why = $r.why; staffing = $true }
    }
}

function Get-ItemMoves($Item) {
    $fromComments = @($Item.comments | ForEach-Object {
        $m = [regex]::Match("$($_.body)", "<!--\s*$script:MoveMarker\s+(\{.*?\})\s*-->")
        if ($m.Success) { $m.Groups[1].Value | ConvertFrom-Json -AsHashtable }
    })
    $s = Read-BoardState; $k = "$($Item.id)"
    $stored = if ($s.ContainsKey($k)) { @($s[$k].moves) } else { @() }
    @(@($fromComments) + @($stored) | Where-Object { $_ } | Sort-Object { [datetime]$_.at })
}

function Get-StateSince($Item) {
    # A restart is not entering the state: it does not reset how long the item has waited.
    $moves = Get-ItemMoves $Item | Where-Object { $_.to -eq $Item.state -and -not $_['restart'] }
    if ($moves) { [datetime]($moves | Select-Object -Last 1).at } else { [datetime]$Item.createdAt }
}

function Get-LastActivity($Item, [string]$Root = '.') {
    # A restart counts as activity, so a restarted worker gets a full hang window (it does not reset the time in state).
    $restarts = @(Get-ItemMoves $Item | Where-Object { $_['restart'] } | ForEach-Object { [datetime]$_.at })
    $times = @(Get-StateSince $Item) + @($Item.comments | ForEach-Object { [datetime]$_.at }) + $restarts
    $Root = Get-ItemRoot $Item $Root
    $wkr = Get-ItemRecordPath $Root $Item.id
    if (Test-Path $wkr) {
        $times += (Get-Item $wkr).LastWriteTimeUtc
        $run = [regex]::Match((Get-Content $wkr -Raw), '(?m)^Run:\s*(\S+)')
        if ($run.Success) {
            $state = Join-Path $Root ".specify/workflows/runs/$($run.Groups[1].Value)/state.json"
            if (Test-Path $state) { $times += (Get-Item $state).LastWriteTimeUtc }
        }
    }
    ($times | ForEach-Object { $_.ToUniversalTime() } | Sort-Object | Select-Object -Last 1)
}

function Get-SliceLayers($Config) {
    # The layers are the repo's own (sliceLayers in its workflow.json); the core sets none.
    if ($Config -and $Config.ContainsKey('sliceLayers') -and @($Config.sliceLayers).Count) { @($Config.sliceLayers) } else { @() }
}

function Get-SliceProblem([string]$Text, [string[]]$Layers = @()) {
    # Every step under "## Vertical slice" ("### Step n: <what a customer can do>") says where a user sees or uses the
    # result ("- Shows: <what>"), and names each of the repo's layers ("- <Layer>: <what>") or "not needed: <reason>".
    # Returns the first problem, or $null.
    $s = Get-Section $Text 'Vertical slice'
    if (-not $s) { return "no 'Vertical slice' section" }
    $steps = @([regex]::Matches($s, '(?ms)^###[ \t]+(?<h>[^\n]+)\n(?<b>.*?)(?=^###[ \t]|\z)'))
    if (-not $steps.Count) { return "no steps ('### Step 1: <what a customer can do once it is done>')" }
    foreach ($st in $steps) {
        $name = $st.Groups['h'].Value.Trim(); $body = $st.Groups['b'].Value
        $sh = [regex]::Match($body, '(?im)^[ \t]*[-*][ \t]*Shows:[ \t]*(?<v>[^\n]*)$')
        if (-not $sh.Success) { return "${name}: no Shows line (where a user sees or uses the result)" }
        $sv = $sh.Groups['v'].Value.Trim()
        if (-not $sv -or $sv -match '^(?i)(tbd|todo|-|n/?a|not needed\b.*|nothing\b.*|none\b.*)$') { return "${name}: Shows is empty or 'not needed': every step is seen or used by someone" }
        foreach ($l in $Layers) {
            $m = [regex]::Match($body, "(?im)^[ \t]*[-*][ \t]*$([regex]::Escape($l)):[ \t]*(?<v>[^\n]*)$")
            if (-not $m.Success) { return "${name}: no $l line" }
            $v = $m.Groups['v'].Value.Trim()
            if (-not $v -or $v -match '^(?i)(tbd|todo|-|n/?a)$') { return "${name}: $l is empty" }
            if ($v -match '^(?i)not needed\b' -and $v -notmatch '^(?i)not needed:[ \t]*\S{3,}') { return "${name}: $l says 'not needed' but not in the form 'not needed: <reason>' (a colon, then a reason of at least 3 characters): '$v'" }
        }
    }
    $null
}

function Test-Check {
    param($Check, $Item, [string]$Evidence, $Adapter, [string]$Root = '.', [switch]$SkipScripts, $Config, $EvidenceItem)
    if ($Check.ContainsKey('types') -and $Check.types -and ($Item.type -notin $Check.types)) { return $null }
    # A check may apply only to an item of a parent ('child') or only to one without ('top'), or only out of some states.
    $isChild = $Item -is [System.Collections.IDictionary] -and $Item.Contains('parent') -and $Item['parent']
    if ($Check.ContainsKey('only') -and (($Check.only -eq 'child' -and -not $isChild) -or ($Check.only -eq 'top' -and $isChild))) { return $null }
    if ($Check.ContainsKey('fromStates') -and "$($Item.state)" -notin @($Check.fromStates)) { return $null }
    # The item whose record holds the evidence: the item itself, or for an item of a parent, the parent.
    $ev = if ($EvidenceItem) { $EvidenceItem } else { $Item }
    $Root = Get-ItemRoot $ev $Root
    if ($Check.ContainsKey('source') -and $Check.source -eq 'wkr') {
        $wkr = Get-ItemRecordPath $Root $ev.id
        $Evidence = if (Test-Path $wkr) { (Get-Content $wkr -Raw) -replace "`r`n", "`n" } else { '' }
    }
    $ok = switch ($Check.type) {
        'pattern'         { [regex]::IsMatch($Evidence, $Check.pattern) }
        'slice'           { $script:sliceProblem = Get-SliceProblem $Evidence (Get-SliceLayers $Config); $null -eq $script:sliceProblem }
        # A closing count of none ("Open findings: 0", "Open personas: 0") is a closed section, whatever it counts.
        'section'         { $s = Get-Section $Evidence $Check.name; $null -ne $s -and $s -ne '' -and -not [regex]::IsMatch($s, '(?im)^\s*(status:\s*)?(open|tbd|todo)\b(?![ \t]+\w+(?:[ \t]+\w+)*:[ \t]*0[ \t]*$)') }
        'frontMatter'     { $fm = Get-FrontMatter $Evidence; $null -ne $fm -and $fm.Contains($Check.field) -and @($fm[$Check.field] | Where-Object { "$_".Trim().Length -ge 3 }).Count -gt 0 }
        # Who manages the item and the operator's approvals are the workflow's own records (board state), never the issue.
        'wkrAssigned'     { $script:StoreRoot = $Root; [bool](Get-StoredWkr $Item.id) }
        # A workflow gate verdict counts as his approval when it is bound to what he was shown (wf-record.ps1).
        'approved'        { $script:StoreRoot = $Root; [bool](Get-StoredApproval $Item.id $Check.name) -or (Test-GateVerdict $Root $Item.id $Check.name) }
        'specAgreed'      { $null -eq (Get-SpecApprovalProblem $Evidence $Root $ev.id) }
        # Permanent names need the operator's recorded approval: "Permanent names: None" needs none.
        'namesApproved'   {
            $m = [regex]::Match($Evidence, '(?m)^Permanent names:[ \t]*(.*)$')
            $script:StoreRoot = $Root
            -not $m.Success -or $m.Groups[1].Value.Trim() -match '^(none\.?|)$' -or [bool](Get-StoredApproval $Item.id 'Names') -or (Test-GateVerdict $Root $Item.id 'Names')
        }
        # One retrospective per worker: an item of a parent closes without a note of its own (the parent carries it).
        'retroDone'       { ($Item -is [System.Collections.IDictionary] -and $Item.Contains('parent') -and $Item['parent']) -or [bool](Get-RetroNote $Config $ev $Root) }
        'noOpen'          {
            # "Decisions for Martin" was renamed "Decisions for the operator" (#24): either heading is read, so records
            # and repo configs from before the rename are still checked.
            $names = @($Check.name, ($Check.name -replace '\bMartin\b', 'the operator'), ($Check.name -replace '\bthe operator\b', 'Martin')) | Select-Object -Unique
            -not @($names | ForEach-Object { Get-Section $Evidence $_ } | Where-Object { $null -ne $_ -and [regex]::IsMatch($_, '(?i)\bopen\b') }).Count
        }
        'noOpenQuestions' { @(Get-OpenQuestions $Evidence $ev).Count -eq 0 }
        'e2eProof'        {
            # A harness proof for the commit the item's branch is on now (#266); passes in a repo with no e2eProof command.
            $head = try { "$(git -C $Root rev-parse HEAD 2>$null)".Trim() } catch { '' }
            -not (Get-E2EProofProblem $Config $Item.id $head $Root)
        }
        'confidence'      {
            $s = Get-Section $Evidence $Check.name
            $min = if ($Check.ContainsKey('min')) { $Check.min } elseif ($Config -and $Config.ContainsKey('minConfidence')) { $Config.minConfidence } else { 85 }
            $f = if ($s) { [regex]::Match($s, '(?im)^Confidence:\s*(\d{1,3})\s*%') } else { $null }
            $why = if ($s) { [regex]::IsMatch($s, '(?ims)^Reasons:\s*\n\s*-\s*\S') } else { $false }
            $f -and $f.Success -and [int]$f.Groups[1].Value -ge $min -and $why
        }
        'productOutcome'  {
            # The current product outcome, in the operator's words: .specify/memory/product-outcome.md with
            # "Outcome: <what>" and "Words: <what the operator said>".
            $f = Join-Path $Root '.specify/memory/product-outcome.md'
            if (-not (Test-Path $f)) { $false } else {
                $t = Get-Content $f -Raw
                # Each field on its own line, with a value of its own: a blank field never borrows the next line.
                [regex]::IsMatch($t, '(?m)^[^\w\n]*Outcome:[^\w\n]*?[^\S\n]*\w[^\n]{2,}$') -and [regex]::IsMatch($t, '(?m)^[^\w\n]*Words:[^\w\n]*?[^\S\n]*\S[^\n]{2,}$')
            }
        }
        'parentAtLeast'   {
            if (-not ($Item -is [System.Collections.IDictionary] -and $Item.Contains('parent') -and $Item['parent'])) { $false }
            else { $full = @($Config.order); $ps = "$((& $Adapter.GetItem $Item['parent']).state)"; $pi = Get-StateIndex $full $ps; $pi -ge 0 -and $pi -ge (Get-StateIndex $full $Check.state) -and $ps -ne (Get-CategoryState $Config 'Removed') }
        }
        'parentInState'   { $Item -is [System.Collections.IDictionary] -and $Item.Contains('parent') -and $Item['parent'] -and (& $Adapter.GetItem $Item['parent']).state -eq $Check.state }
        'hasChildren'     { @($Item['children']).Count -gt 0 }
        'childrenDone'    {
            $kids = @($Item['children'] | ForEach-Object { & $Adapter.GetItem $_ })
            $done = Get-CategoryState $Config 'Completed'
            $kids.Count -gt 0 -and -not ($kids | Where-Object { -not (Test-IsFinished $Config $_.state) }) -and ($kids | Where-Object { $_.state -eq $done })
        }
        'prMerged'        { (& $Adapter.GetPrState $Item) -eq 'MERGED' }
        # The item has a type the workflow knows before it is pulled (#37).
        'itemType'        { "$($Item.type)" -in @('Bug', 'Product Backlog Item', 'Feedback') }
        # A Bug's reproduction is the record repro-check.ps1 wrote, and the section names the commit it ran on (#37).
        'reproRun'        { $script:StoreRoot = $Root; $null -eq (Get-ReproProblem $Evidence $ev.id $(if ($Check.ContainsKey('name') -and $Check.name) { $Check.name } else { 'Reproduction' })) }
        # Every scenario named is one the repo's harness lists; a list that cannot be read fails (#37).
        'e2eRunnable'     {
            try { $bad = @(Get-UnrunnableScenarios $Evidence $Config $Root | Where-Object { $_ }); -not $bad.Count }
            catch { $false }
        }
        # A file of the item's own folder (specs/<id>-<name>/<name>), not empty (#37).
        'file'            {
            $folder = Get-ItemFolder $Root $ev.id
            if (-not $folder) { $false }
            else { $f = Join-Path $folder $Check.name; (Test-Path $f -PathType Leaf) -and "$(Get-Content $f -Raw)".Trim().Length -gt 0 }
        }
        # The item's Signal says where and how it is read after release: a 'Signal' section or a 'Signal:' line.
        'signal'          {
            $sg = Get-Section $Evidence 'Signal'
            if (-not $sg) { $m = @([regex]::Matches($Evidence, '(?im)^[^\w\n]*Signal:[ \t]*(?<v>[^\n]*)$')) | Select-Object -Last 1; $sg = if ($m) { $m.Groups['v'].Value.Trim() } else { '' } }
            $sg -and $sg -notmatch '^(?i)(tbd|todo|-|n/?a|none\b.*|nothing\b.*|<[^>]*>)$'        }
        # An item whose paths touch what users see (userFacingPaths in workflow.json) shows its design or the built
        # result; one that touches none passes. 'not needed: <reason>' answers the Design section.
        'design'          {
            $uf = @(if ($Config -and $Config.ContainsKey('userFacingPaths')) { $Config.userFacingPaths | Where-Object { $_ } })
            if (-not $uf.Count) { $true } else {
                $rec = Get-ItemRecordPath $Root $ev.id
                $fm = if (Test-Path $rec) { Get-FrontMatter (Get-Content $rec -Raw) } else { $null }
                if (-not $fm -or -not $fm.Contains('paths')) { $false }
                else {
                    $touch = @($fm['paths'] | Where-Object { $p = "$_".Replace('\', '/').TrimStart('/'); @($uf | Where-Object { $u = "$_".Replace('\', '/').TrimStart('/'); $p.StartsWith($u, [StringComparison]::OrdinalIgnoreCase) -or $u.StartsWith($p, [StringComparison]::OrdinalIgnoreCase) }).Count })
                    if (-not $touch.Count) { $true } else {
                        $nm = if ($Check.ContainsKey('name') -and $Check.name) { $Check.name } else { 'Design' }
                        $s = Get-Section $Evidence $nm
                        $s -and $s -notmatch '^(?i)(tbd|todo|open|-|n/?a|<[^>]*>)$' -and ($nm -eq 'Design' -or $s -notmatch '^(?i)not needed\b') -and ($s -notmatch '^(?i)not needed\b' -or $s -match '^(?i)not needed:[ \t]*\S{3,}')
                    }
                }
            }
        }
        # An open draft pull request for the item (#37); a read that fails, fails the check.
        'prDraft'         {
            try { $pr = Get-ItemPr $Adapter $Item; $pr -and "$($pr.state)" -eq 'OPEN' -and [bool]$pr.isDraft }
            catch { $false }
        }
        # The pull request's description names the item: Closes/Fixes/Resolves #<id> (#216).
        'prLinksItem'     {
            try { $pr = Get-ItemPr $Adapter $Item; $pr -and "$($pr.body)" -match "(?i)\b(close[sd]?|fix(e[sd])?|resolve[sd]?|refs?)\s+#$($Item.id)\b" }
            catch { $false }
        }
        # Where the agreed spec deferred the proof until after merge, a proof is recorded on released work: a commit
        # origin/main holds (#20). It passes when the spec does not defer the proof.
        'e2eProofReleased' {
            if (-not (Test-ProofDeferred $Evidence)) { $true } else {
                $script:StoreRoot = $Root
                $p = Get-StoredProof $Item.id
                if (-not $p -or -not "$($p['sha'])") { $false }
                else { git -C $Root merge-base --is-ancestor "$($p['sha'])" origin/main 2>$null; if ($LASTEXITCODE -ne 0) { $false } else { $true } }
            }
        }
        # Every entry of the repo's feature list (featureList in workflow.json names the file) has a checked line at
        # phone and at desktop width in the 'Feature check' section (#398). Passes in a repo with no featureList.
        'featureCheck'    {
            $script:featureProblem = Get-FeatureCheckProblem $Evidence $Config $Root
            $null -eq $script:featureProblem
        }
        # No git stash entry names the item (#238): the stash is shared by every worktree.
        'noStash'         {
            $held = @(git -C $Root stash list --format='%H %gs' 2>$null | Where-Object { $_ -match "#$($Item.id)\b" })
            $script:stashHeld = $held
            -not $held.Count
        }
        'script'          {
            if ($SkipScripts) { return @{ skipped = $true; message = $Check.message } }
            # The script's output is kept, so a refusal says what failed: .specify/reviews/check-<name>.log, and its last lines.
            $slug = ((@($Check.run -split '[\s/\\]+') | Where-Object { $_ -match '\.ps1$' } | Select-Object -First 1) -replace '\.ps1$', '')
            if (-not $slug) { $slug = 'script' }
            $logRel = ".specify/reviews/check-$slug.log"
            Push-Location $Root
            try {
                New-Item -ItemType Directory -Force (Split-Path $logRel) | Out-Null
                & pwsh -NoProfile -Command ($Check.run -replace '\{id\}', "$($Item.id)") *> $logRel
                $passed = $LASTEXITCODE -eq 0
                if (-not $passed) { $script:lastScriptLog = @{ path = $logRel; tail = (@(Get-Content $logRel -Tail 8 -ErrorAction SilentlyContinue) -join "`n") } }
                $passed
            } finally { Pop-Location }
        }
        default           { throw "Unknown check type '$($Check.type)'." }
    }
    if ($ok) { $null }
    elseif ($Check.type -eq 'slice') {
        # The refusal shows the format, so a worker need not read this module to learn it.
        $fmt = "expected under '## Vertical slice': '### Step n: <what a customer can do>' then '- Shows: <where a user sees or uses it>'"
        $lay = @(Get-SliceLayers $Config); if ($lay.Count) { $fmt += " and '- <Layer>: <what>' (or 'not needed: <reason>') for $($lay -join ', ')" }
        @{ message = "$($Check.message -replace '<step>: <the layer missing or empty>', $script:sliceProblem) ($fmt)" }
    }
    elseif ($Check.type -eq 'featureCheck' -and $script:featureProblem) { @{ message = "$($Check.message) ($script:featureProblem)" } }
    elseif ($Check.type -eq 'noStash') { @{ message = "$($Check.message) ($(@($script:stashHeld | ForEach-Object { $_.Substring(0, 7) + ' ' + ($_ -replace '^\S+ ', '') }) -join '; '))" } }
    elseif ($Check.type -eq 'noOpenQuestions') {
        $why = @(Get-OpenQuestions $Evidence $ev | Where-Object { $_['why'] } | ForEach-Object { "$($_.id): $($_.why)" })
        @{ message = if ($why.Count) { "$($Check.message) ($($why -join '; '))" } else { $Check.message } }
    }
    elseif ($Check.type -eq 'script' -and $script:lastScriptLog) {
        $l = $script:lastScriptLog; $script:lastScriptLog = $null
        @{ message = "$($Check.message) (output in $($l.path); it ends:`n$($l.tail))" }
    } else { @{ message = $Check.message } }
}

# ---------------------------------------------------------------- the move

function Get-ShiftKey($Config, [string]$From, [string]$To) {
    # The move to the Removed category's state, from anywhere, has one policy, whatever the state is called.
    if ($To -eq (Get-CategoryState $Config 'Removed')) { return '*>Removed' }
    "$From>$To"
}

# The state and the parent of each of these items, by number, in one read where the board has one.
function Get-ItemStates($Adapter, [string[]]$Ids) {
    if ($Adapter.ContainsKey('GetStates')) { try { return & $Adapter.GetStates $Ids } catch { } }
    $out = @{}
    foreach ($n in @($Ids | Select-Object -Unique)) { $it = try { & $Adapter.GetItem $n } catch { $null }; if ($it) { $out["$n"] = $it } }
    $out
}
# Another item's leftovers in a worktree (#3385, #3505): the item .specify/items/current.json names and each untracked
# specs/<n>-* folder, when that item is not $Id and is finished or removed on the board. A new worker started in an old
# item's worktree finds them. Returns "#<n> (<state>)" for each.
function Get-WorktreeLeftovers([string]$Root = '.', $Id, $Config, $Adapter) {
    $nums = [Collections.Generic.List[string]]::new()
    $cur = Join-Path $Root '.specify/items/current.json'
    if (Test-Path $cur) { try { $n = "$((Get-Content $cur -Raw | ConvertFrom-Json).number)"; if ($n) { $nums.Add($n) } } catch { } }
    foreach ($d in @(git -C $Root ls-files --others -- specs 2>$null)) { $m = [regex]::Match("$d", '^specs/(\d+)-'); if ($m.Success -and -not $nums.Contains($m.Groups[1].Value)) { $nums.Add($m.Groups[1].Value) } }
    $ends = @((Get-CategoryState $Config 'Completed'), (Get-CategoryState $Config 'Removed'))
    # The same family is not a leftover: a parent's own items share its worktree.
    $parentOf = { param($x) if ($x -is [System.Collections.IDictionary] -and $x.Contains('parent') -and $x['parent']) { "$($x['parent'])" } else { $null } }
    $self = "$Id".TrimStart('#')
    $others = @($nums | Select-Object -Unique | Where-Object { "$_" -ne $self })
    if (-not $others.Count) { return }
    $read = Get-ItemStates $Adapter @($others; if ($self -and $self -ne '0') { $self })
    $mine = $read[$self]
    $family = @($self, (& $parentOf $mine)) | Where-Object { $_ -and $_ -ne '0' }
    @(foreach ($n in $others) {
        $it = $read["$n"]
        if ($it -and $it.state -in $ends -and (& $parentOf $it) -notin $family -and $n -notin $family) { "#$n ($($it.state))" }
    })
}

# The work packages an item is built in (#55): total, the highest WP<n> its record names; current, the WP its spec.md
# heading names; left, whether packages after the current one remain. An item that names none has total 0.
# A '### WP<n>' section per package counts before a mention of one. The one being built is the one open-pr.ps1 -Wp last
# opened (board state), else the spec's heading, else the first section.
function Get-ItemPackages([string]$Root = '.', $Id) {
    $none = @{ total = 0; current = 0; left = $false }
    $stored = (Get-StoredItem $Root $Id)['workPackage']
    $rec = Get-ItemRecordPath $Root $Id
    $text = if ($rec -and (Test-Path $rec)) { [IO.File]::ReadAllText($rec) } else { '' }
    $highest = { param($p) [int](@([regex]::Matches($text, $p) | ForEach-Object { [int]$_.Groups[1].Value }) + 0 | Sort-Object -Descending | Select-Object -First 1) }
    $sections = & $highest '(?m)^###[ \t]+WP(\d+)\b'
    $total = if ($sections -ge 2) { $sections } else { & $highest '\bWP(\d+)\b' }
    # The record leaves the branch before the pull request is ready (itemDocs "files"): the count kept then still stands.
    if (-not $text -and $stored) { $total = [int]$stored['total'] }
    if ($total -lt 2) { return $none }
    $spec = if ($text) { Join-Path (Split-Path $rec) 'spec.md' } else { $null }
    $head = if ($spec -and (Test-Path $spec)) { Get-Content $spec | Where-Object { $_ -match '^#\s' } | Select-Object -First 1 } else { '' }
    $m = [regex]::Match("$head", '\bWP(\d+)\b')
    $current = if ($stored) { [int]$stored['current'] } elseif ($m.Success) { [int]$m.Groups[1].Value } elseif ($sections -ge 2) { 1 } else { $total }
    @{ total = $total; current = $current; left = $current -lt $total }
}

# What board state keeps for an item, read for the repo at $Root; an empty table when it keeps nothing.
function Get-StoredItem([string]$Root = '.', $Id) {
    $old = $script:StoreRoot
    try { $script:StoreRoot = (Resolve-Path $Root).Path; $s = Read-BoardState; if ($s.ContainsKey("$Id") -and $s["$Id"] -is [System.Collections.IDictionary]) { $s["$Id"] } else { @{} } }
    finally { $script:StoreRoot = $old }
}
# Sets one value of an item's board state; $null removes it.
function Set-StoredItemValue([string]$Root = '.', $Id, [string]$Name, $Value) {
    $old = $script:StoreRoot
    try {
        $script:StoreRoot = (Resolve-Path $Root).Path; $s = Read-BoardState; $r = Get-ItemRecord $s $Id
        if ($null -eq $Value) { $r.Remove($Name) } else { $r[$Name] = $Value }
        Write-BoardState $s
    } finally { $script:StoreRoot = $old }
}
# True for a work package built after another one met the policy for In review: that one's checks do not cover it.
function Test-LaterPackage([string]$Root = '.', $Id) {
    $k = Get-ItemPackages $Root $Id
    [bool]$k.total -and [int](Get-StoredItem $Root $Id)['readyPackage'] -ne [int]$k.current
}
# The package being built, for what is kept per package: the stored one, else the one the record says comes first.
function Get-BuildPackage([string]$Root = '.', $Id) { [int](Get-ItemPackages $Root $Id).current }
# The package open-pr.ps1 has opened, for the branch name; 0 when none.
function Get-CurrentPackage([string]$Root = '.', $Id) { $w = (Get-StoredItem $Root $Id)['workPackage']; if ($w) { [int]$w['current'] } else { 0 } }

# ---------------------------------------------------------------- reviews of the diff, escrow and leftovers
# What a review of the diff (the blind review, the architect's check) reports: blockers and minor counts, the lines marked
# blocker, those among them for lost data, security or privacy, and the files it did not read. problem says why it cannot
# be counted. A review from before findings were marked counts only when it has none open.
function Get-ReviewCount([string]$File) {
    $r = @{ problem = $null; blockers = 0; minor = 0; marked = @(); severe = @(); unread = @() }
    if (-not (Test-Path $File)) { $r.problem = 'was not written'; return $r }
    $section = ''; $at = -1; $after = 0; $n = -1; $openOld = $null; $isArch = (Split-Path $File -Leaf) -like 'arch-review-*'
    foreach ($l in @(Get-Content $File)) {
        $n++
        # A section starts with its name alone on the line, or its name and a colon; a sentence starting 'Read ...' is not one.
        $h = [regex]::Match($l, '(?i)^\s*(#+\s*)?\**(?<s>Read|Not read|Not this item)(\**\s*$|:?\**:?\s*$|(:\**|\**:)\s+(?<rest>.*)$)')
        if ($h.Success) {
            $section = $h.Groups['s'].Value.ToLowerInvariant(); $rest = $h.Groups['rest'].Value.Trim()
            if ($section -eq 'not read' -and $rest -and $rest -notmatch '(?i)^\W*(none|nothing)\b') { $r.unread += $rest }
        }
        elseif ($l -match '^\s*#+\s') { $section = '' }
        $c = [regex]::Match($l, '(?i)^\s*\**(?<k>Open blockers|Minor findings|Open findings):?\**:?\s*(?<n>\d+)\s*\.?\s*$')
        if ($c.Success) {
            $section = ''
            switch ($c.Groups['k'].Value.ToLowerInvariant()) {
                'open blockers' { $r.blockers = [int]$c.Groups['n'].Value; $at = $n; $after = 0 }
                'minor findings' { $r.minor = [int]$c.Groups['n'].Value }
                'open findings' { $openOld = [int]$c.Groups['n'].Value; if ($at -lt 0) { $after = 0 } }
            }
            continue
        }
        $item = $l -match '^\s*([-*+]|\d+\.)\s+\S'
        if ($section -eq 'not read') { if ($item -and $l -notmatch '(?i)^\s*\S+\s+\W*none\b') { $r.unread += $l.Trim() }; continue }
        if ($section) { continue }
        if ($item) { $after++ }
        if ($l -match '(?i)^\s*([-*+|]|\d+\.)\s*(\**severity\**:?\s*)?\**blocker\b') {
            $r.marked += $l.Trim()
            # Only the mark counts, never the words of the finding: one may say that it is not a security hole. The architecture
            # gate's lines end with "severe: yes" or "severe: no", and one with neither counts as severe.
            $isSevere = if ($isArch) { $l -notmatch '(?i)\bsevere\s*:\s*no\W*(\(unverified: .*\))?\s*$' } else { $l -match '(?i)\bblocker\**\s*:\s*\**\s*(data|security|privacy)\b' }
            if ($isSevere) { $r.severe += $l.Trim() }
        }
    }
    if ($at -lt 0) {
        if ($null -eq $openOld) { $r.problem = "has no 'Open blockers: N' line" }
        elseif ($openOld -gt 0) { $r.problem = "has $openOld open findings that are not marked blocker or minor: review again" }
    }
    if (-not $r.problem -and $after) { $r.problem = "lists a finding after its count; the count must come after every finding" }
    $r
}
# The item's escrow (escrow.ps1), or $null. It covers only the work package it was given for, and ends when that has merged
# and the item has moved to In review. After the merge it covers only that move: code that is not on main ends it.
function Get-ItemEscrow([string]$Root = '.', $Id) {
    $e = (Get-StoredItem $Root $Id)['escrow']
    if ($e -and [int]$e['wp'] -eq (Get-BuildPackage $Root $Id) -and -not (Get-EscrowEnd $Root $Id)) { $e } else { $null }
}
# Why the escrow kept for the item no longer counts, or $null (also when none is kept). When GitHub cannot be read it does
# not count. A repo with no origin has no pull requests.
function Get-EscrowEnd([string]$Root = '.', $Id) {
    $e = (Get-StoredItem $Root $Id)['escrow']
    if (-not $e -or -not (git -C $Root remote 2>$null | Where-Object { $_ -eq 'origin' })) { return $null }
    $at = $(if ($e['at'] -is [datetime]) { $e['at'] } else { [datetime]::Parse("$($e['at'])", [Globalization.CultureInfo]::InvariantCulture) }).ToUniversalTime()
    $here = "$(git -C $Root branch --show-current 2>$null)".Trim(); $max = 200
    Push-Location $Root
    try { $raw = gh pr list --state merged --search "merged:>=$($at.ToString('yyyy-MM-ddTHH:mm:ssZ'))" --json number,headRefName,headRefOid --limit $max 2>$null; $code = $LASTEXITCODE } catch { $code = 1 } finally { Pop-Location }
    $prs = @(if ($code -eq 0) { $raw | ConvertFrom-Json })
    if ($code -ne 0 -or $prs.Count -ge $max) { return 'GitHub could not be read to check that no pull request has merged since' }
    # Its own branches only: a docs or sync pull request that names the item is not its work package.
    $pr = @($prs | Where-Object { "$($_.headRefName)" -match "^topic/$Id(-|$)" -or ($here -notin '', 'main', 'master' -and $_.headRefName -eq $here) })
    if (-not $pr.Count) { return $null }
    $moved = @((Get-StoredItem $Root $Id)['moves'] | Where-Object { $_ -and $_['shift'] -eq 'OutputDone' }).Count
    if (-not $moved -and (Test-AllMerged $Root @($pr | Select-Object -ExpandProperty headRefOid -ErrorAction Ignore))) { return $null }
    "pull request #$($pr[-1].number) has merged since"
}
# Whether a checkout holds nothing that is not on main: HEAD is in a merged pull request ($Heads: their last commits), or
# every file its commits change is as main has it.
function Test-AllMerged([string]$Root, [string[]]$Heads) {
    foreach ($h in @($Heads | Where-Object { $_ })) { git -C $Root merge-base --is-ancestor HEAD $h 2>$null; if ($LASTEXITCODE -eq 0) { return $true } }
    git -C $Root fetch -q origin main 2>$null; if ($LASTEXITCODE -ne 0) { return $false }
    $mb = git -C $Root merge-base origin/main HEAD 2>$null; if (-not $mb) { return $false }
    $files = @(git -C $Root diff --name-only $mb HEAD 2>$null | Where-Object { $_ }); if ($LASTEXITCODE -ne 0) { return $false }
    -not $files.Count -or -not (git -C $Root diff --name-only HEAD origin/main -- $files 2>$null)
}
# Why this review of the diff holds the item, or $null. A blocker the operator has accepted (escrow.ps1 -Accept) does not.
# In escrow only an open one for lost data, security or privacy does, and one whose kind cannot be told as it has no mark.
function Get-ReviewProblem([string]$File, [string]$Root = '.', $Id) {
    $c = Get-ReviewCount $File; $name = Split-Path $File -Leaf
    if ($c.problem) { return "$name $($c.problem)" }
    $ok = @((Get-StoredItem $Root $Id)['acceptedBlockers'] | Where-Object { $_ } | ForEach-Object { $_['line'] })
    $left = $c.blockers - @($c.marked | Where-Object { $_ -in $ok }).Count
    if ($left -le 0) { return $null }
    if (-not (Get-ItemEscrow $Root $Id)) { $end = Get-EscrowEnd $Root $Id; return "$name has $left open blockers$(if ($end) { "; escrow has ended: $end" })" }
    $held = @($c.severe | Where-Object { $_ -notin $ok })
    if ($held.Count) { return "escrow does not pass a blocker for lost data, security or privacy. Fix it, or show it to the operator and record that he accepts it (escrow.ps1 -Id $Id -Accept ""<part of its line>"" -Words ""<his words>""): $($held -join ' | ')" }
    if ($c.marked.Count -lt $c.blockers) { return "$name counts $($c.blockers) open blockers but marks $($c.marked.Count): escrow cannot tell whether one is for lost data, security or privacy" }
    $null
}
# Whether $Later is this commit, holds it, or has the same code.
function Test-CoversCommit([string]$Root, [string]$Commit, [string]$Later, $Config) {
    if (-not $Commit -or -not $Later) { return $false }
    if ($Commit -eq $Later) { return $true }
    git -C $Root merge-base --is-ancestor $Commit $Later 2>$null
    ($LASTEXITCODE -eq 0) -or (Test-NoCodeChange $Root $Commit $Later $Config)
}
# The item's kept blind reviews, oldest first.
function Get-BlindReviews([string]$Root, $Id) {
    $r = Get-StoredItem $Root $Id; $all = @($r['blindReviews'] | Where-Object { $_ }); $one = $r['blindReview']
    if ($one -and -not @($all | Where-Object { "$($_['head'])" -eq "$($one['head'])" -and "$($_['hash'])" -eq "$($one['hash'])" }).Count) { $all += $one }
    , $all
}
function Test-HasArchitect($Config) { -not ($Config -and $Config.ContainsKey('architect') -and $Config.architect -eq $false) }
# Why the full tests may not start yet, or $null: they run once, at the end, when no review of this code has an open
# blocker. Escrow lets them start, and so does a full run that failed here before: its fixes are checked by running it again.
function Get-FullTestsHold([string]$Root = '.', $Id, [string]$Head, $Config) {
    if (Get-ItemEscrow $Root $Id) { return $null }
    $r = Get-StoredItem $Root $Id; $why = @()
    if ($r['fullTestsFailed'] -and (Test-CoversCommit $Root "$($r['fullTestsFailed'])" $Head $Config)) { return $null }
    $all = Get-BlindReviews $Root $Id; $kept = $null
    for ($i = $all.Count - 1; $i -ge 0 -and -not $kept; $i--) { if (Test-NoCodeChange $Root "$($all[$i]['head'])" $Head $Config) { $kept = $all[$i] } }
    if (-not $kept) { $why += 'the blind review has not reported on this code' }
    else {
        $store = & { $old = $script:StoreRoot; try { $script:StoreRoot = (Resolve-Path $Root).Path; Join-Path (Split-Path (Get-BoardStatePath) -Parent) 'reviews' } finally { $script:StoreRoot = $old } }
        $h = "$($kept['hash'])"
        $file = @((Join-Path $Root '.specify/reviews/blind-review.md'), (Join-Path $store "$Id-$($h.ToLowerInvariant().Substring(0, [Math]::Min(16, $h.Length))).md") | Where-Object { (Test-Path $_) -and (Get-FileHash $_ -Algorithm SHA256).Hash -eq $h }) | Select-Object -First 1
        if (-not $file) { $why += "the blind review's report is no longer there: record it again" }
        elseif (($c = Get-ReviewCount $file).problem) { $why += "the blind review $($c.problem)" }
        elseif (($n = $c.blockers - @($c.marked | Where-Object { Test-AcceptedBlocker $r $_ }).Count) -gt 0) { $why += "the blind review has $n open blockers" }
    }
    if (Test-HasArchitect $Config) {
        $a = $r['archReview']
        if (-not $a -or -not (Test-NoCodeChange $Root "$($a['head'])" $Head $Config)) { $why += 'the architecture check has not reported on this code' }
        elseif ($a.ContainsKey('blocked') -and ($n = @($a['blocked'] | Where-Object { $_ -and -not (Test-AcceptedBlocker $r $_) }).Count)) { $why += "the architecture check has $n open blockers" }
    }
    if ($why.Count) { "the full tests run once, at the end, when no review has an open blocker: $($why -join '; '). Until then run only the tests for what you changed" } else { $null }
}
function Test-AcceptedBlocker($Record, [string]$Line) { $Line -in @($Record['acceptedBlockers'] | Where-Object { $_ } | ForEach-Object { $_['line'] }) }
# Why this review may not start a new round yet, or $null: the other one has not reported on the commit of its last round,
# or on a later one. So the blockers of both are known before they are fixed. $Kind is the review about to start.
function Get-RoundHold([string]$Root = '.', $Id, [string]$Head, [ValidateSet('blind', 'arch')][string]$Kind, $Config) {
    if (-not (Test-HasArchitect $Config) -or (Get-ItemEscrow $Root $Id)) { return $null }
    $a = (Get-StoredItem $Root $Id)['archReview']
    $arch = @(@(if ($a) { $a['earlier']; $a['previous']; $a }) | Where-Object { $_ } | ForEach-Object { "$($_['head'])" })
    $blind = @((Get-BlindReviews $Root $Id) | ForEach-Object { "$($_['head'])" })
    $mine, $others, $other = if ($Kind -eq 'blind') { $blind, $arch, 'the architecture check' } else { $arch, $blind, 'the blind review' }
    # Its last round on this branch. A round on this same code is not a new one.
    $last = $null
    for ($i = $mine.Count - 1; $i -ge 0 -and -not $last; $i--) { git -C $Root merge-base --is-ancestor $mine[$i] $Head 2>$null; if ($LASTEXITCODE -eq 0) { $last = $mine[$i] } }
    if (-not $last -or (Test-NoCodeChange $Root $last $Head $Config)) { return $null }
    if (@($others | Where-Object { Test-CoversCommit $Root $last $_ $Config }).Count) { return $null }
    "a new round starts when every review has reported on the last one: $other has not reported on $($last.Substring(0, 7)) or later. Get its result first, then fix every blocker from all of them together in one commit"
}
# What escrow lets an item go to In review without: the hand check and the parts of the spec not built. The build, the
# tests and the end-to-end proof are never among them. The review scripts judge their own findings.
function Test-EscrowWaives($Check) {
    $n = if ($Check.ContainsKey('name')) { "$($Check.name)" } else { '' }
    $Check.type -in 'confidence', 'featureCheck' -or ($Check.type -eq 'section' -and $n -in 'Output done evidence', 'Feature check') -or
    ($Check.type -eq 'noOpen' -and $n -eq 'Spec departures') -or ($Check.type -eq 'design' -and $n -eq 'Screenshot')
}
# The leftovers a completion report lists, or $null when it has no '## Leftovers' section.
function Get-Leftovers([string]$File) {
    if (-not (Test-Path $File)) { return $null }
    $t = (Get-Content $File -Raw) -replace "`r`n", "`n"
    if ($t -notmatch '(?m)^##\s+Leftovers\s*$') { return $null }
    , @("$(Get-Section $t 'Leftovers')" -split "`n" | Where-Object { $_ -match '^\s*([-*+]|\d+\.)\s+\S' -and $_ -notmatch '(?i)^\s*\S+\s+\W*none\b' } | ForEach-Object { $_.Trim() })
}
# Why the completion report does not account for the review's open findings, or $null.
function Get-LeftoversProblem([string]$Report, [string]$Review, [string]$Root = '.', $Id) {
    $c = Get-ReviewCount $Review; $l = Get-Leftovers $Report
    if ($null -ne $l -and ($l.Count -or -not $c.blockers)) { return $null }
    if ($c.blockers -and (Get-ItemEscrow $Root $Id)) { return "the completion report does not list the open findings under '## Leftovers'" }
    if ($c.minor -and $null -eq $l) { return "the completion report has no '## Leftovers' section: list the minor findings not fixed there, or None" }
    $null
}
# Keeps a work package's leftovers until the operator says where each goes (record-approval.ps1 -Name Leftovers).
function Set-StoredLeftovers([string]$Root = '.', $Id, [string[]]$Items) {
    $all = (Get-StoredItem $Root $Id)['leftovers']; if (-not $all) { $all = @{} }
    $wp = "$(Get-BuildPackage $Root $Id)"
    if ((@($all[$wp] ? $all[$wp]['items'] : @()) -join "`n") -eq (@($Items) -join "`n")) { return }
    $all[$wp] = @{ items = @($Items); at = (Get-Date).ToUniversalTime().ToString('o') }
    Set-StoredItemValue $Root $Id 'leftovers' $all
}
function Get-UnansweredLeftovers([string]$Root = '.', $Id) {
    $r = Get-StoredItem $Root $Id
    if (-not $r['leftovers']) { return @() }
    $utc = { param($v) if ($v -is [datetime]) { $v.ToUniversalTime() } else { [datetime]::Parse("$v", [Globalization.CultureInfo]::InvariantCulture, 'AdjustToUniversal,AssumeUniversal') } }
    $ans = if ($r['approvals'] -and $r['approvals']['Leftovers']) { & $utc $r['approvals']['Leftovers']['at'] } else { [datetime]::MinValue }
    @(foreach ($w in $r['leftovers'].Values) { if (@($w['items']).Count -and (& $utc $w['at']) -gt $ans) { $w['items'] } })
}

function Test-Move {
    # Returns @{ ok; shift; failures; skipped } without changing anything.
    param($Config, $Item, [Parameter(Mandatory)][string]$To, $Adapter, [string]$Root = '.', [object[]]$AllItems, [switch]$SkipScripts, [string]$Reason, [switch]$HandBack, [string]$OperatorWords)
    $from = $Item.state
    # #196: an item removed by mistake goes back to Approved, only on a reason and the operator's own words, checked
    # against what he typed (Test-OperatorSaid). Nothing else leaves Removed.
    $removedState = Get-CategoryState $Config 'Removed'
    $restoreTo = if ($Config.ContainsKey('restoreTo') -and $Config.restoreTo) { $Config.restoreTo } else { @($Config.order)[1] }
    if ($from -eq $removedState -and $To -eq $restoreTo) {
        $f = [Collections.Generic.List[string]]::new()
        if (-not "$Reason".Trim()) { $f.Add('no reason: give -Reason saying why it comes back') }
        if (-not "$OperatorWords".Trim()) { $f.Add("no operator words: give -OperatorWords with his words bringing it back") }
        elseif (-not (Test-OperatorSaid $Root $OperatorWords)) { $f.Add("'$("$OperatorWords".Trim())' is not in anything the operator typed in this checkout's sessions in the last 3 days") }
        return @{ ok = $f.Count -eq 0; shift = @{ name = 'Restored'; checks = @() }; failures = @($f); skipped = @() }
    }
    # Items never move back: nothing past the build state returns to it, whoever asks and whatever the workflow declares.
    # A fault is fixed in place, and the next work package (its record names WP1 to WPn) is built in the state it is in.
    $buildState = Get-BuildState $Config
    $pk = Get-ItemPackages $Root $Item.id
    $afterBuild = (Get-StateIndex @($Config.order) $from) -gt (Get-StateIndex @($Config.order) $buildState)
    if ($To -eq $buildState -and $afterBuild -and (Get-StateDef $Config $from).kind -ne 'end') {
        return @{ ok = $false; shift = @{ name = 'Back'; checks = @() }; failures = @('items never move back. Fix it in place, in the state it is in.'); skipped = @() }
    }
    # A hand-back (handback.ps1) returns an item that has not started building to the entry state. handback.ps1 has
    # already checked that no work is outstanding, so the move has no policy of its own.
    if ($HandBack) {
        $ok = $To -eq (Get-EntryState $Config) -and $from -ne $To -and (Test-BeforeBuilding $Config $from)
        $f = @(if (-not $ok) { "only an item before $(Get-BuildState $Config) can be handed back, to $(Get-EntryState $Config) (it is in $from)" })
        return @{ ok = $ok; shift = @{ name = 'HandBack'; checks = @() }; failures = $f; skipped = @() }
    }
    $failures = [Collections.Generic.List[string]]::new()
    $skipped = [Collections.Generic.List[string]]::new()
    $fromDef = Get-StateDef $Config $from
    $toDef = Get-StateDef $Config $To

    # Legal route: the next state in the order, a declared back move, or Removed from any unfinished state.
    $order = Get-ItemOrder $Config $Item
    $fi = Get-StateIndex $order $from; $routeFrom = $from
    if ($fi -lt 0) {
        # A state the item's route skips (a Bug left in Validating) stands where the last state on its route before it
        # stands: it moves on, and is checked, as from that state.
        $full = @($Config.order); $pi = Get-StateIndex $full $from
        $anchor = @($order | Where-Object { $k = Get-StateIndex $full $_; $k -ge 0 -and $k -lt $pi }) | Select-Object -Last 1
        if ($pi -ge 0 -and $anchor) { $fi = Get-StateIndex $order $anchor; $routeFrom = $anchor }
    }
    $next = if ($fi -ge 0 -and $fi -lt $order.Count - 1) { $order[$fi + 1] } else { $null }
    $isBack = [bool]($Config.backMoves | Where-Object { $_.from -eq $from -and $_.to -eq $To })
    # A declared extra move (Proposed to Closed for an item already done) has its own policy.
    $isExtra = $Config.ContainsKey('extraMoves') -and [bool]($Config.extraMoves | Where-Object { $_.from -eq $from -and $_.to -eq $To })
    if ($fromDef.kind -eq 'end') { $failures.Add("$from is finished; it cannot move") }
    elseif (-not ($To -eq $next -or $isBack -or $isExtra -or $To -eq (Get-CategoryState $Config 'Removed'))) { $failures.Add("$from cannot move to $To; the next state is $next") }

    # WIP limit of the state being entered; an Expedite item is not held by it.
    if ($toDef.wipLimit -and $AllItems -and -not (Test-IsExpedited $Config $Item)) {
        # A parent and its items share one slot: the parent's items, and the parent itself, are not counted against an item of it.
        $family = if ($Item -is [System.Collections.IDictionary] -and $Item.Contains('parent') -and $Item['parent']) { "$($Item['parent'])" } else { $null }
        $inTarget = @($AllItems | Where-Object { $_.state -eq $To -and "$($_.id)" -ne "$($Item.id)" -and -not ($family -and ("$($_.id)" -eq $family -or ($_ -is [System.Collections.IDictionary] -and $_.Contains('parent') -and "$($_['parent'])" -eq $family))) -and -not ($_ -is [System.Collections.IDictionary] -and $_.Contains('parent') -and $_['parent']) }).Count
        if ($inTarget -ge $toDef.wipLimit) { $failures.Add("$To is full ($inTarget of $($toDef.wipLimit))") }
    }

    $key = Get-ShiftKey $Config $routeFrom $To
    # An item of a parent moves on its parent's progress: childShifts, where it names the move, stands in for shifts.
    $isChild = $Item -is [System.Collections.IDictionary] -and $Item.Contains('parent') -and $Item['parent']
    $shift = if ($isBack) { @{ name = 'Back'; checks = @() } }
    elseif ($isChild -and $Config.ContainsKey('childShifts') -and $Config.childShifts.ContainsKey($key)) { $Config.childShifts[$key] }
    elseif ($Config.shifts.ContainsKey($key)) { $Config.shifts[$key] } else { $null }
    if (-not $shift -and $failures.Count -eq 0) { $failures.Add("no policy is defined for $key") }
    if ($shift) {
        $evItem = Get-EvidenceItem $Item $Adapter $Root
        $evidence = Get-ItemEvidence $evItem $Root
        # Out of Proposed to Removed or Closed, the move's own reason ("Removed because: ...", "Done by: ...") is its
        # evidence: nothing is written on the issue.
        if ($Reason -and $from -eq (Get-EntryState $Config) -and ($key -eq '*>Removed' -or $isExtra)) { $evidence = "$evidence`n$Reason" }
        # reasonIsEvidence (the simple workflow): the reason of any removal or extra move (a back move, a rejection) is its evidence.
        elseif ($Reason -and $Config.ContainsKey('reasonIsEvidence') -and $Config.reasonIsEvidence -and ($key -eq '*>Removed' -or $isExtra)) { $evidence = "$evidence`n$Reason" }
        $escrow = if ($shift.name -eq 'OutputDone') { Get-ItemEscrow $Root $Item.id } else { $null }
        foreach ($c in $shift.checks) {
            if ($escrow -and (Test-EscrowWaives $c)) { continue }
            $r = Test-Check -Check $c -Item $Item -EvidenceItem $evItem -Evidence $evidence -Adapter $Adapter -Root $Root -SkipScripts:$SkipScripts -Config $Config
            if ($r -and $r.ContainsKey('skipped')) { $skipped.Add($r.message) }
            elseif ($r) { $failures.Add($r.message) }
        }
        # A screen the item touches has its board through Integrating before the item is Ready (the design workflow):
        # every design request for the item has reached Handed off.
        if ($shift.name -eq 'Ready') {
            $bs = Read-BoardState
            if ($bs.ContainsKey('designs')) {
                $open = @($bs['designs'].Keys | Where-Object { "$($bs['designs'][$_]['item'])" -eq "$($Item.id)" -and "$($bs['designs'][$_]['state'])" -notin @('Handed off', 'Settled', 'Withdrawn') })
                foreach ($k in $open) { $failures.Add("design $k for this item is in $($bs['designs'][$k]['state']): a screen it touches has no board through Integrating yet (design.ps1 lists it)") }
            }
            # The same for the architecture: every architecture request for the item has reached Handed off, or was replaced by one that has.
            if ($bs.ContainsKey('archs') -and -not ($Config.ContainsKey('architect') -and $Config.architect -eq $false)) {
                $openA = @($bs['archs'].Keys | Where-Object { "$($bs['archs'][$_]['item'])" -eq "$($Item.id)" -and "$($bs['archs'][$_]['state'])" -notin @('Handed off', 'Replaced') })
                foreach ($k in $openA) { $failures.Add("architecture request $k for this item is in $($bs['archs'][$k]['state']): a part it touches is not through Integrating yet (arch.ps1 lists it)") }
            }
        }
        # The designer and the architect approve the deviations once, when all of the work is finished: they hold its Closed.
        if ($To -eq (Get-CategoryState $Config 'Completed') -and (Get-WholeWorkId $Adapter $Item.id) -eq "$($Item.id)") { if ($why = Get-DeviationProblem $Root "$($Item.id)") { $failures.Add($why) } }
        # The operator approves the small changes made to the spec while building, together, before In review.
        # For a parent they are approved once, after its last package, so they hold only the parent's Closed.
        if ($To -eq (Get-CategoryState $Config 'Completed') -and (Test-IsParent $Item)) { foreach ($i in @($Item.id) + @($Item.children)) { if ($why = Get-SmallSpecChangeProblem $Root "$i") { $failures.Add($why) } } }
        if ($shift.name -eq 'OutputDone' -and -not (Test-InBatch $Adapter $Item.id)) {
            foreach ($i in @("$($Item.id)", "$(Get-CurrentItemId $Root)" | Where-Object { $_ } | Select-Object -Unique)) { if ($why = Get-SmallSpecChangeProblem $Root $i) { $failures.Add($why) } }
        }
        # The architecture check of the diff, run by its worker, before Building > In review, in every repo with an architect.
        if ($shift.name -eq 'OutputDone' -and -not ($Config.ContainsKey('architect') -and $Config.architect -eq $false)) {
            $archMsg = "the architecture check (.specify/reviews/arch-review-$($Item.id).md, of the current commit, no open blockers) is missing"
            if ($SkipScripts) { $skipped.Add($archMsg) }
            else {
                $archScript = Join-Path $Root '.specify/extensions/workflow-gates/scripts/arch-review-done.ps1'
                if (-not (Test-Path $archScript)) { $archScript = Join-Path $PSScriptRoot '..\scripts\arch-review-done.ps1' }
                Push-Location $Root; try { $null = & pwsh -NoProfile -File $archScript 2>&1 } finally { Pop-Location }
                if ($LASTEXITCODE -ne 0) { $failures.Add($archMsg) }
            }
        }
        if ($shift.name -eq 'Merged' -and $pk.left) {
            $failures.Add("WP$($pk.current) of $($pk.total) is merged: the item stays in $from. Build WP$($pk.current + 1) there.")
        }
        # The operator has said where each leftover goes (the next work package, the backlog or drop) before the item closes.
        if ($To -eq (Get-CategoryState $Config 'Completed') -and ($lo = @(Get-UnansweredLeftovers $Root $Item.id)).Count) {
            $failures.Add("the operator has not said where these leftovers go (the next work package, the backlog or drop). Show him the list once, then record his answer with record-approval.ps1 -Id $($Item.id) -Name Leftovers -Words ""<his words>"": $($lo -join ' | ')")
        }
        # outcomeSeen: the repo also keeps an item at Outcome Done until the operator has seen each outcome working.
        if ($Config.ContainsKey('outcomeSeen') -and $Config.outcomeSeen -and $shift.name -eq 'OutcomeDone' -and "$evidence" -notmatch '(?m)^Seen:\s*\S') {
            $failures.Add("no 'Seen:' line: the operator has not yet seen each outcome working, in his words")
        }
    }
    # The item stays in the build state until its last work package is ready: an earlier one that passes is merged from there.
    $hold = if ($shift -and $shift.name -eq 'OutputDone' -and $pk.left -and -not $failures.Count) { "stays in ${from}: WP$($pk.current) of $($pk.total) is ready. Merge its pull request (open-pr.ps1 -Wp $($pk.current), then merge.ps1), then build WP$($pk.current + 1) on its own branch from origin/main" } else { $null }
    @{ ok = ($failures.Count -eq 0 -and $skipped.Count -eq 0); shift = $shift; failures = @($failures); skipped = @($skipped); hold = $hold }
}

# ---------------------------------------------------------------- config fixed per item (#93)
# An item keeps the workflow.json it had when it entered Refining: its hash is kept in board state, and a copy of that
# text under the board state's folder (configs/<hash>.json), so a later change to the repo's workflow.json does not
# change the checks for an item already under way. An item with no recorded hash uses the current config.
function Get-ConfigCopyDir { Join-Path (Split-Path (Get-BoardStatePath)) 'configs' }
function Set-StoredItemConfig($Id, [string]$Root = '.') {
    $p = Join-Path $Root '.specify/memory/workflow.json'
    if (-not (Test-Path $p)) { return $null }
    $h = Get-TextHash $p
    $dir = Get-ConfigCopyDir
    New-ManagerDir (Split-Path $dir); New-Item -ItemType Directory -Force $dir | Out-Null
    $copy = Join-Path $dir "$h.json"
    if (-not (Test-Path $copy)) { [IO.File]::WriteAllText($copy, ([IO.File]::ReadAllText($p) -replace "`r`n", "`n")) }
    $s = Read-BoardState; (Get-ItemRecord $s $Id)['configHash'] = $h; Write-BoardState $s
    $h
}
function Get-StoredItemConfigHash($Id) { $s = Read-BoardState; $k = "$Id"; if ($s.ContainsKey($k) -and $s[$k] -is [System.Collections.IDictionary] -and $s[$k].Contains('configHash')) { "$($s[$k]['configHash'])" } else { $null } }
function Get-ItemConfig($Config, $Id, [string]$Root = '.') {
    $h = Get-StoredItemConfigHash $Id
    if (-not $h) { return $Config }
    $p = Join-Path $Root '.specify/memory/workflow.json'
    if ((Test-Path $p) -and (Get-TextHash $p) -eq $h) { return $Config }
    $copy = Join-Path (Get-ConfigCopyDir) "$h.json"
    if (-not (Test-Path $copy)) { throw "#$Id entered Refining under workflow.json $($h.Substring(0, 12)), and no copy of it is kept ($copy); tell the manager, which restores it or, on the operator's word, records the current config for the item." }
    $c = Get-Content $copy -Raw | ConvertFrom-Json -AsHashtable
    $c['order'] = $c.orderAfterMerge
    $c
}

# ---------------------------------------------------------------- gates: resume and text (#235, #397)
# The gate steps a workflow run pauses at, and the approval in board state each needs before the run is resumed.
$script:GateApproval = @{ 'approve-wp' = 'WP'; 'review-plan' = 'Spec'; 'review-spec' = 'Spec'; 'review-assessment' = 'Spec' }
# The gate a run is paused at (@{ step; approval }), or $null when the run is not paused at one or is not found.
function Get-RunGate([string]$Root, [string]$RunId) {
    if ($RunId -notmatch '^[A-Za-z0-9_.-]+$') { return $null }
    $statePath = Join-Path $Root ".specify/workflows/runs/$RunId/state.json"
    if (-not (Test-Path $statePath)) { return $null }
    $run = Get-Content $statePath -Raw | ConvertFrom-Json
    $step = "$($run.current_step_id)"
    if ("$($run.status)" -in 'completed', 'failed', 'aborted' -or -not $script:GateApproval.ContainsKey($step)) { return $null }
    @{ step = $step; approval = $script:GateApproval[$step] }
}
# Whether board state holds the operator's approval with his words: the check the guard runs for `specify workflow
# resume` and wf-run.ps1 -Resume runs too, so a resume past a gate passes or is refused the same way either way.
function Test-GateApproved([string]$Root, $Id, [string]$Name) {
    $old = Get-Variable -Scope Script -Name StoreRoot -ValueOnly -ErrorAction SilentlyContinue; $script:StoreRoot = $Root
    try {
        if ($Name -eq 'Spec') { $sp = Get-StoredSpec $Root $Id; [bool]($sp -and $sp.approval -and "$($sp.approval['words'])".Trim().Length -ge 3) }
        else { $a = Get-StoredApproval $Id $Name; [bool]($a -and "$($a['words'])".Trim().Length -ge 3) }
    } finally { $script:StoreRoot = $old }
}
# Whether any workflow run in this worktree is paused at a gate.
function Test-AtGate([string]$Root = '.') {
    $runs = Join-Path $Root '.specify/workflows/runs'
    if (-not (Test-Path $runs)) { return $false }
    [bool](@(Get-ChildItem $runs -Directory -ErrorAction SilentlyContinue | Where-Object { Get-RunGate $Root $_.Name }).Count)
}
# Text shown at a gate is never a question or a list of choices (#397). The gate's own closing line ("Accept as written,
# or tell me what to adjust.") is not one; nor is code, a link, or a clarification already answered (- Q: ... A: ...).
# A run paused before the 2026-12-16 rename keeps its own copy of the workflow, which still calls the old extension
# folders. Resuming it rewrites those paths and skill ids in the run's own files to the new names. Returns the files changed.
function Update-RunOldPaths([string]$Root = '.', [string]$RunId) {
    $dir = Join-Path $Root ".specify/workflows/runs/$RunId"
    if (-not $RunId -or -not (Test-Path $dir)) { return @() }
    $map = [ordered]@{
        'extensions/engineering-checks(?=/|\b)'         = 'extensions/workflow-gates'
        'extensions/common/'                            = 'extensions/agent-evidence/'
        'speckit\.engineering-checks\.'                 = 'speckit.workflow-gates.'
        'speckit\.common\.'                             = 'speckit.agent-evidence.'
        'speckit-engineering-checks-'                   = 'speckit-workflow-gates-'
        'speckit-common-'                               = 'speckit-agent-evidence-'
        '(speckit[.-]workflow-gates[.-])wkr\b'          = '${1}worker'
        '(speckit[.-]workflow-gates[.-])chat-name\b'    = '${1}name-session'
        '(speckit[.-]agent-evidence[.-])ask-operator\b' = '${1}ask-approver'
    }
    @(foreach ($f in @(Get-ChildItem $dir -Recurse -File -Include *.yml, *.yaml, *.json -ErrorAction SilentlyContinue)) {
        $old = [IO.File]::ReadAllText($f.FullName); $new = $old
        foreach ($k in $map.Keys) { $new = [regex]::Replace($new, $k, $map[$k]) }
        if ($new -ne $old) { [IO.File]::WriteAllText($f.FullName, $new); $f.FullName }
    })
}

function Get-GateTextProblem([string]$Text) {
    $t = "$Text" -replace "`r`n", "`n"
    $t = [regex]::Replace($t, '(?s)```.*?```|~~~.*?~~~', ' ')
    $t = [regex]::Replace($t, '`[^`\n]*`', ' ')
    $t = [regex]::Replace($t, '(?i)\b[a-z][a-z0-9+.-]*://\S+|\]\([^)\s]*\)', ' ')
    $t = [regex]::Replace($t, '(?i)Accept as written, or tell me what to adjust\.?', ' ')
    $t = [regex]::Replace($t, '(?m)^\s*[-*]\s*Q\d*:.*$', ' ')
    $q = [regex]::Match($t, '(?m)^[^\n]*\?[^\n]*$')
    if ($q.Success) { return "it asks a question ('$($q.Value.Trim())')" }
    # "(a) this, (b) that and (c) the other" states things that are all so. Its marks are not those of a choice.
    $t = [regex]::Replace($t, '(?im)^[^\n]*\band[ \t]+\(?(?:\d|[b-z])[.)][ \t][^\n]*$', { param($l) if ($l.Value -match '(?i)\bor[ \t]+\(?(?:\d|[b-z])[.)][ \t]') { $l.Value } else { [regex]::Replace($l.Value, '(?i)(?<=^|\s)\(?(?:\d|[a-z])[.)](?=[ \t])', '') } })
    # So does a requirement, "it MUST fill: (a) this; (b) that", unless the line has a word of choice.
    $t = [regex]::Replace($t, '(?m)^[^\n]*\b(?:MUST|SHALL)\b[^\n]*?\s\((?:1|a)\)[ \t][^\n]*$', { param($l) if ($l.Value -match '(?i)\bor[ \t]+\(?(?:\d|[b-z])[.)][ \t]|\beither\b|\bone of\b|\b(?:choos\w*|choice|pick|options?|alternatives?|decide|undecided|which of|we can|we could)\b') { $l.Value } else { [regex]::Replace($l.Value, '(?<=\s)\((?:\d|[a-z])\)(?=[ \t])', '') } })
    $o = [regex]::Match($t, '(?im)^[^\n]*(?:^[ \t]*(?:[-*][ \t]*|#+[ \t]*)?(?:\*\*)?(?:option|choice|alternative)[ \t]+(?:\d+|[a-z])\b|\beither\b(?:[^\n.]|\.(?=\S))+\bor\b|(?:^|\s)\(?(?:1|a)[.)][ \t][^\n]+[ \t]\(?(?:2|b)[.)][ \t]|(?:(?:^|[.:][ \t]+|\bplease[ \t]+)(?:[-*][ \t]+)?(?:\*\*)?(?:choose|pick|reply|answer|say)\b|\b(?:choose|pick|reply|answer|say)[ \t]+["'']?(?:yes|no|option)\b)[^\n.]*\bor\b)[^\n]*$')
    if ($o.Success) { return "it offers a list of choices ('$($o.Value.Trim())')" }
    $null
}

# ---------------------------------------------------------------- no approval wording in item documents (#397)
# Who approved what is kept in board state only. An item's record and its other documents never say it: "approved by",
# "Accept as written", the operator's name (git's user.name in this checkout) with an approval word, or a "Spec agreed:"
# line (kept only by an item approved before board state held approvals). Text in backticks is quoted, not said.
# Returns "<file> line <n>: <text>" for each.
function Get-ApprovalWordingProblems([string]$Root = '.', $Id) {
    $name = "$(git -C $Root config user.name 2>$null)".Trim()
    $who = @(@(if ($name) { $name; ($name -split '\s+')[0] }) | Where-Object { $_.Length -ge 2 } | Select-Object -Unique | ForEach-Object { [regex]::Escape($_) })
    $pat = '(?i)\bapproved by\b|\baccept(?:ed)? as written\b'
    if ($who.Count) { $pat += "|(?i)\b(?:$($who -join '|'))\s+(?:approved|accepted|agreed|signed off)\b" }
    # Past tense only: "Martin approved this" records an approval; "Martin approves that revision" states a rule.
    $legacy = -not (Get-StoredSpec $Root $Id)
    @(foreach ($f in @(Get-ItemDocFiles $Root $Id | Where-Object { $_.rel -ne 'retro.md' })) {
        $n = 0
        foreach ($l in [IO.File]::ReadAllLines($f.path)) {
            $n++
            $plain = [regex]::Replace($l, '`[^`]*`', ' ')
            if ($plain -match $pat -or (-not $legacy -and $plain -match '^\s*Spec agreed:')) { "$($f.rel) line ${n}: $($l.Trim())" }
        }
    })
}

function Move-WorkItem {
    # The only way an item's state changes. Checks the policy, then sets the state and records the move and its reason.
    param($Config, [Parameter(Mandatory)]$Id, [Parameter(Mandatory)][string]$To, [Parameter(Mandatory)][string]$Reason,
          $Adapter, [string]$Root = '.', [switch]$WhatIf, [switch]$RunScripts, [switch]$HandBack, [string]$OperatorWords)
    if (-not $Adapter) { $Adapter = Get-BoardAdapter $Config $Root }
    $item = & $Adapter.GetItem $Id
    if (-not $item) { throw "Item $Id not found." }
    if ($item.state -eq $To) {
        # An unset state field is read as the entry state: a move to it writes the field instead of reporting it as already set.
        $unset = $item -is [System.Collections.IDictionary] -and $item.Contains('stateSet') -and -not $item['stateSet']
        if (-not $unset) { return @{ ok = $true; moved = $false; message = "already $To" } }
        if ($WhatIf) { return @{ ok = $true; moved = $false; message = "state field is empty; would set it to $To" } }
        & $Adapter.SetState $item $To
        return @{ ok = $true; moved = $false; message = "state field was empty; set it to $To" }
    }
    $all = @(& $Adapter.GetItems)
    # A -WhatIf only asks whether the item could move: it never starts the policy's scripts (done-checks.ps1 is a full
    # live proof). -RunScripts runs them anyway, for a caller whose answer depends on them (pr-ready.ps1).
    $skip = $WhatIf -and -not $RunScripts
    # The checks are those of the workflow.json the item had when it entered Refining (#93).
    $itemCfg = Get-ItemConfig $Config $item.id $Root
    $t = Test-Move -Config $itemCfg -Item $item -To $To -Adapter $Adapter -Root $Root -AllItems $all -Reason $Reason -SkipScripts:$skip -HandBack:$HandBack -OperatorWords $OperatorWords
    if ($t.failures.Count -or (-not $skip -and -not $t.ok)) { return @{ ok = $false; moved = $false; from = $item.state; to = $To; failures = $t.failures } }
    if ($t['hold']) { return @{ ok = $true; moved = $false; from = $item.state; to = $To; shift = $t.shift.name; skipped = $t.skipped; message = $t.hold } }
    if ($WhatIf) { return @{ ok = $true; moved = $false; from = $item.state; to = $To; shift = $t.shift.name; skipped = $t.skipped } }

    $fromCat = (Get-StateDef $Config $item.state).category
    $toCat = (Get-StateDef $Config $To).category
    $record = [ordered]@{ from = $item.state; to = $To; shift = $t.shift.name; at = (Get-Date).ToUniversalTime().ToString('o'); reason = $Reason }
    if ($fromCat -eq 'Proposed' -and $toCat -eq 'In Progress') { $record.records = 'started' }
    if ($toCat -in 'Completed', 'Removed') { $record.records = 'finished' }
    if ($t.shift.name -eq 'Restored') { $record.operatorWords = $OperatorWords.Trim() }
    $json = $record | ConvertTo-Json -Compress
    $text = "Moved from **$($item.state)** to **$To** ($($t.shift.name)): $Reason`n`n<!-- $script:MoveMarker $json -->"
    & $Adapter.SetState $item $To
    Add-StoredMove $item.id $record
    # The work package that met the policy for In review: a later one built there is checked in full (pr-ready.ps1).
    if ($t.shift.name -eq 'OutputDone' -and ($rp = Get-BuildPackage $Root $item.id)) { Set-StoredItemValue $Root $item.id 'readyPackage' $rp }
    # Escrow ends when the work package has merged.
    if ($t.shift.name -eq 'Merged' -and (Get-StoredItem $Root $item.id)['escrow']) { Set-StoredItemValue $Root $item.id 'escrow' $null }
    # Entering Refining (the first state on the order where work is done) fixes the item's workflow.json for the rest
    # of its way (#93).
    $firstWork = @(@($Config.order) | Where-Object { $d = Get-StateDef $Config $_; $d -and $d.kind -eq 'work' }) | Select-Object -First 1
    if ($firstWork -and $To -eq $firstWork) { Set-StoredItemConfig $item.id $Root | Out-Null }
    # A move back to a wait state (a back move or a hand-back) ends the item's hand-out: it waits to be pulled again, and
    # no pass starts or restarts a worker for it until then (ADMT #3447, sent back to Approved, was restarted).
    $toKind = (Get-StateDef $Config $To).kind
    if (($t.shift.name -in 'Back', 'HandBack') -or ($toKind -eq 'wait' -and (Get-StateIndex @($Config.order) $To) -lt (Get-StateIndex @($Config.order) $item.state))) {
        $s = Read-BoardState; $rec = Get-ItemRecord $s $item.id
        foreach ($k in 'pullTo', 'pullAction') { if ($rec.ContainsKey($k)) { $rec.Remove($k) } }
        Write-BoardState $s
    }
    # Moves are never written on the issue unless a repo turns moveComments on.
    if ($Config.board.moveComments -eq $true) { & $Adapter.AddComment $item $text }
    $result = @{ ok = $true; moved = $true; from = $item.state; to = $To; shift = $t.shift.name; records = $record['records'] }
    # Inheritance: a parent's Refined and Specified are its items' too. Each item still behind the parent is moved up
    # to the parent's state, one policy-checked move at a time (childShifts), with the reason saying it was inherited.
    # From Building on, each item moves on its own evidence. The parent's move reports what moved and what did not.
    if (-not $WhatIf -and $Config.ContainsKey('childShifts') -and $item -is [System.Collections.IDictionary] -and @($item['children']).Count) {
        $full = @($Config.order); $ti = Get-StateIndex $full $To
        $moved = [Collections.Generic.List[string]]::new(); $held = [Collections.Generic.List[string]]::new()
        foreach ($cid in @($item['children'])) {
            for ($n = 0; $n -lt $full.Count; $n++) {
                $child = & $Adapter.GetItem $cid
                if (-not $child) { break }
                $order = Get-ItemOrder $Config $child; $ci = Get-StateIndex $order "$($child.state)"
                if ($ci -lt 0 -or $ci -ge $order.Count - 1) { break }
                $next = $order[$ci + 1]
                if ((Get-StateIndex $full $next) -gt $ti -or -not $Config.childShifts.ContainsKey((Get-ShiftKey $Config "$($child.state)" $next))) { break }
                $m = Move-WorkItem -Config $Config -Id $cid -To $next -Reason "$next by inheritance from #$($item.id): $Reason" -Adapter $Adapter -Root $Root
                if (-not $m.ok) { $held.Add("#$cid ($($child.state) -> $next): $(@($m.failures) -join '; ')"); break }
                $moved.Add("#$cid -> $next")
            }
        }
        $result.children = @{ moved = @($moved); held = @($held) }
    }
    $result
}

# ---------------------------------------------------------------- watching and questions

# Questions on items filed from this date go through the check in ask-approver first: each open Q-n carries a
# "Reviewed: <reviewer>, <date>" line under it. Questions on items filed before it are treated as reviewed.
$script:ReviewedQuestionsFrom = [datetime]::Parse('2026-12-08T00:00:00Z').ToUniversalTime()
function Test-QuestionsNeedReview($Item) {
    if (-not $Item) { return $false }
    $c = if ($Item -is [System.Collections.IDictionary]) { $Item['createdAt'] } else { $Item.createdAt }
    if (-not $c) { return $false }
    try { ([datetime]"$c").ToUniversalTime() -ge $script:ReviewedQuestionsFrom } catch { $false }
}
# The questions that wait on the operator: every open question except one not yet run through the check, which goes
# back to the worker as a failing check instead (it never reaches the operator and never sets the blocked tag).
function Get-OperatorQuestions([string]$Evidence, $Item) {
    $all = @(Get-OpenQuestions $Evidence $Item)
    $unrev = @($all | Where-Object { $_['kind'] -eq 'unreviewed' } | ForEach-Object { $_.id })
    @($all | Where-Object { $_['kind'] -ne 'unreviewed' -and $_.id -notin $unrev })
}
function Get-OpenQuestions([string]$Evidence, $Item = $null) {
    $s = Get-Section $Evidence 'Questions'
    if (-not $s) { return @() }
    $open = @([regex]::Matches($s, '(?im)^\s*-\s*(Q-\d+)\b(.*?)\bopen\s*$') | ForEach-Object { @{ id = $_.Groups[1].Value; text = $_.Groups[2].Value.Trim(); kind = 'open' } })
    $unreviewed = @()
    if (Test-QuestionsNeedReview $Item) {
        $ls = @($s -split "`n")
        for ($n = 0; $n -lt $ls.Count; $n++) {
            $m = [regex]::Match($ls[$n], '(?i)^\s*-\s*(Q-\d+)\b(.*?)\bopen\s*$')
            if (-not $m.Success) { continue }
            $under = if ($n + 1 -lt $ls.Count) { $ls[$n + 1] } else { '' }
            if ($under -notmatch '(?i)^\s+Reviewed:\s*\S') {
                $unreviewed += @{ id = $m.Groups[1].Value; text = $m.Groups[2].Value.Trim(); kind = 'unreviewed'; why = 'not run through the check in ask-approver first: no "Reviewed: <reviewer>, <date>" line under it' }
            }
        }
    }
    # The operator answers in chat; the worker reconciles his answer into the spec and the files, and removes the
    # question. Only a question still marked open waits; nothing searches anywhere for an answer.
    $lines = @([regex]::Matches($s, '(?im)^\s*-\s*(Q-\d+)\b([^\n]*)$'))
    $self = @()
    # An id names one question: a reused id lets an answer to one close the other.
    $reused = @($lines | Group-Object { $_.Groups[1].Value.ToUpper() } | Where-Object Count -gt 1 |
        ForEach-Object { @{ id = $_.Group[0].Groups[1].Value; text = ''; why = "id used $($_.Count) times"; kind = 'reused' } })
    # The operator's recorded approval of the spec settles the questions raised before it: he approved the spec that
    # answers them, and no issue comment is needed as well (#202).
    $iid = if ($Item -is [System.Collections.IDictionary]) { $Item['id'] } elseif ($Item -and $Item.PSObject.Properties['id']) { $Item.id } else { $null }
    if ($iid) {
        $sp = try { Get-StoredSpec '.' $iid } catch { $null }
        if ($sp -and $sp.approval) { return @($reused) }
    }
    @($open + $self + $reused + $unreviewed)
}

function Sync-ItemWatch {
    # Run by a WKR's watch. Finds what changed on the item since it last looked, records answers to open
    # questions (a reply that names Q-n), and sets or clears the blocked tag. Returns what changed.
    param($Config, [Parameter(Mandatory)]$Id, $Adapter, [string]$Root = '.')
    if (-not $Adapter) { $Adapter = Get-BoardAdapter $Config $Root }
    $item = & $Adapter.GetItem $Id
    $seenPath = Join-Path $Root ".specify/items/$Id.seen.json"
    $seen = if (Test-Path $seenPath) { Get-Content $seenPath -Raw | ConvertFrom-Json -AsHashtable } else { @{ comments = 0; state = $item.state; tags = @($item.tags) } }
    $comments = @($item.comments)
    $new = @($comments | Select-Object -Skip ([int]$seen.comments) | Where-Object { "$($_.body)" -notmatch "<!--\s*$script:MoveMarker" })
    $changes = [ordered]@{ id = $Id; newComments = $new.Count; stateChanged = ($seen.state -ne $item.state); tagsChanged = ((@($seen.tags) -join ',') -ne (@($item.tags) -join ',')); answered = @(); blocked = $false }

    $wkr = Get-ItemRecordPath $Root $Id
    if (-not (Test-Path $wkr)) { New-Item -ItemType Directory -Force (Split-Path $wkr) | Out-Null; "# WKR-$Id`n" | Set-Content $wkr -Encoding utf8 }
    $wkrText = (Get-Content $wkr -Raw) -replace "`r`n", "`n"
    foreach ($c in $new) {
        foreach ($m in [regex]::Matches("$($c.body)", '(?m)\b(Q-\d+)\s*:\s*(.+)$')) {
            $q = $m.Groups[1].Value; $answer = $m.Groups[2].Value.Trim()
            $who = if ($c.ContainsKey('author') -and $c.author) { $c.author } else { 'reply on the item' }
            $line = [regex]::Match($wkrText, "(?im)^(\s*-\s*$q\b.*?)\bopen\s*$")
            if ($line.Success) {
                $wkrText = $wkrText.Replace($line.Value, "$($line.Groups[1].Value.TrimEnd()) answered: ""$answer"" ($who, $($c.at))")
                $changes.answered += $q
            }
        }
    }
    # Write only when an answer was recorded, so an unchanged poll does not count as activity on the WKR.
    if ($changes.answered.Count) { Set-Content $wkr $wkrText -NoNewline -Encoding utf8 }

    $item = & $Adapter.GetItem $Id
    $open = @(Get-OperatorQuestions (Get-ItemEvidence $item $Root) $item)
    $tag = $Config.tags.blocked
    $isBlocked = $item.tags -contains $tag
    # `blocked` also stays while a reason tag (spec-reconcile-required, more-information-needed) is on the item.
    $reasons = @($Config['blockedReasons'] | Where-Object { $_ -and $item.tags -contains $_ })
    $want = [bool]($open.Count -or $reasons.Count)
    if ($want -and -not $isBlocked) { & $Adapter.SetTag $item $tag $true }
    if (-not $want -and $isBlocked) { & $Adapter.SetTag $item $tag $false }
    $changes.blocked = $want
    $item = & $Adapter.GetItem $Id
    # The cursor is the snapshot this pass processed, so a reply that arrived meanwhile is read next time.
    New-Item -ItemType Directory -Force (Split-Path $seenPath) | Out-Null
    @{ comments = $comments.Count; state = $item.state; tags = @($item.tags) } | ConvertTo-Json | Set-Content $seenPath -Encoding utf8
    $changes
}

# ---------------------------------------------------------------- adoption

function Get-SupportedState {
    # Walks an item forward from Proposed along its route, through each move's policy (no WIP, no scripts),
    # and returns the furthest state its evidence supports, up to Target. Also returns what stopped it.
    param($Config, $Item, [string]$Target, $Adapter, [string]$Root = '.')
    $order = Get-ItemOrder $Config $Item
    if (Test-IsFinished $Config $Target) { return @{ state = $Target; missing = @() } }
    $entry = Get-EntryState $Config
    $stop = Get-StateIndex $order $Target; if ($stop -lt 0) { return @{ state = $entry; missing = @("'$Target' is not on this item's route") } }
    $probe = @{} + $Item; $probe.state = $entry
    for ($i = 0; $i -lt $stop; $i++) {
        $t = Test-Move -Config $Config -Item $probe -To $order[$i + 1] -Adapter $Adapter -Root $Root -SkipScripts
        $real = @($t.failures | Where-Object { $_ -notmatch ' is full \(' })
        if ($real.Count) { return @{ state = $order[$i]; missing = $real } }
        $probe.state = $order[$i + 1]
    }
    @{ state = $Target; missing = @() }
}

function Get-AdoptionPlan {
    # The reconcile dry run: for each open item, the state its old labels map to, and the state its evidence supports.
    param($Config, $Adapter, [string]$Root = '.')
    $map = $Config.adopt.map
    $plan = foreach ($item in @(& $Adapter.GetItems)) {
        $old = @($item.tags | Where-Object { $map.ContainsKey($_) }) + @(if ($item.ContainsKey('oldStatus') -and $item.oldStatus -and $Config.adopt.statusMap.ContainsKey($item.oldStatus)) { "status:$($item.oldStatus)" })
        $map = @{} + $Config.adopt.map; foreach ($k in $Config.adopt.statusMap.Keys) { $map["status:$k"] = $Config.adopt.statusMap[$k] }
        $mapped = if ($old) { ($old | ForEach-Object { $map[$_] } | Sort-Object { Get-StateIndex $Config.order $_ } | Select-Object -Last 1) } elseif ($item.state -and $item.state -ne $Config.adopt.default) { $item.state } else { $Config.adopt.default }
        $s = Get-SupportedState -Config $Config -Item $item -Target $mapped -Adapter $Adapter -Root $Root
        [ordered]@{ id = $item.id; title = $item.title; type = $item.type; old = (@($old) -join ', '); mapped = $mapped; new = $s.state; missing = @($s.missing); removeTags = @($old) }
    }
    @($plan)
}

function Format-AdoptionPlan([object[]]$Plan) {
    $lines = @('# Adoption: reconcile dry run', '', '| Item | Type | Old | Maps to | New state | Why not further |', '|---|---|---|---|---|---|')
    foreach ($p in $Plan) { $lines += "| #$($p.id) $($p.title) | $($p.type) | $($p.old) | $($p.mapped) | **$($p.new)** | $(($p.missing -join '; ')) |" }
    $lines -join "`n"
}

function Invoke-AdoptionApply {
    # Applies an approved plan: sets each item's state, records "adopted from <old>", then removes the old labels.
    param($Config, $Adapter, [object[]]$Plan, [string]$Root = '.')
    foreach ($p in $Plan) {
        $item = & $Adapter.GetItem $p.id
        # A new issue reads as its category's first state from the built-in Status before its state field is set,
        # so an item whose state field is empty is set even when it already reads as the planned state.
        $unset = $item -is [System.Collections.IDictionary] -and $item.Contains('stateSet') -and -not $item['stateSet']
        if ($item.state -ne $p.new -or $unset) {
            $rec = [ordered]@{ from = $item.state; to = $p.new; shift = 'Adopted'; at = (Get-Date).ToUniversalTime().ToString('o'); reason = "adopted from $(if ($p.old) { $p.old } else { 'no old state' })" }
            & $Adapter.SetState $item $p.new
            Add-StoredMove $item.id $rec
            if ($Config.board.moveComments -eq $true) { & $Adapter.AddComment $item "Adopted onto the workflow in **$($p.new)** ($($rec.reason)).`n`n<!-- $script:MoveMarker $($rec | ConvertTo-Json -Compress) -->" }
        }
        foreach ($t in @($p.removeTags | Where-Object { $_ -notlike 'status:*' })) { & $Adapter.SetTag (& $Adapter.GetItem $p.id) $t $false }
    }
}

# ---------------------------------------------------------------- the manager

# The spec's "## Assumptions" section: each line ends "Validated: <how>" or "Not validated: <why>", or the section is "None".
# Returns why it fails, or $null. -AllowNotValidated accepts a "Not validated:" line (the operator saw it and approved).
function Get-AssumptionProblem([string]$Text, [switch]$AllowNotValidated) {
    $s = Get-Section (("$Text") -replace "`r`n", "`n") 'Assumptions'
    if ($null -eq $s) { return 'no Assumptions section' }
    if (-not $s) { return "the Assumptions section is empty (list each assumption, or write None)" }
    if ($s -match '(?i)^none\.?$') { return $null }
    foreach ($line in @($s -split "`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ })) {
        # "Validated:" and "Validated by <how>:" both say how it was checked (#3427).
        if ($line -match '(?i)\bNot validated\b[^:\n]{0,40}:') { if (-not $AllowNotValidated) { return "an assumption is not validated: $line" } }
        elseif ($line -notmatch '(?i)\bValidated\b[^:\n]{0,40}:') { return "an assumption says neither 'Validated:' nor 'Not validated:': $line" }
    }
    $null
}

# An item counts as expedited only when it has the Expedite tag and the operator's recorded Expedite approval
# (record-approval.ps1 -Name Expedite); without the approval the tag is ignored.
function Test-IsExpedited($Config, $Item) {
    $exp = $Config.tags.expedite
    [bool]($exp -and @($Item.tags) -contains $exp -and (Get-StoredApproval $Item.id 'Expedite'))
}

function Get-PullOrder($Config, [object[]]$Items) {
    # Expedite (with the operator's recorded approval) first, then the current focus (the repo's own "focus" tag, if it sets one), then the oldest.
    $focus = if ($Config.tags -is [System.Collections.IDictionary] -and $Config.tags.Contains('focus')) { $Config.tags.focus } else { $null }
    $Items | Sort-Object @{ Expression = { if (Test-IsExpedited $Config $_) { 0 } elseif ($focus -and $_.tags -contains $focus) { 1 } else { 2 } } }, @{ Expression = { Get-StateSince $_ } }
}

function Invoke-WorkflowManager {
    # One pass: pull from wait columns into free slots, report work whose policy to move on passes,
    # find hung work, and list what needs the operator. Returns a report; changes only states and move records.
    param($Config, $Adapter, [string]$Root = '.', [datetime]$Now = (Get-Date).ToUniversalTime(), [switch]$WhatIf)
    if (-not $Adapter) { $Adapter = Get-BoardAdapter $Config $Root }
    $report = [ordered]@{ at = $Now.ToString('o'); pulls = @(); ready = @(); failing = @(); actions = @(); stuck = @(); attention = @(); statusFixed = @() }
    $order = $Config.order
    $blocked = $Config.tags.blocked

    # 0. The workflow state is the truth; the built-in Status only shows it. Put back any Status something else changed
    #    (for example GitHub's own automation moving an issue to "In progress" when a linked pull request opens).
    if ($Adapter.ContainsKey('StatusFor')) {
        foreach ($item in @(& $Adapter.GetItems)) {
            if (-not $item['stateSet'] -or -not $item['status']) { continue }
            $want = & $Adapter.StatusFor $item.state
            if ($want -and $item.status -ne $want) {
                if (-not $WhatIf) { & $Adapter.SetState $item $item.state }
                $report.statusFixed += @(@{ id = $item.id; state = $item.state; was = $item.status; now = $want })
            }
        }
    }

    # A parent's items are moved by the parent's worker as each WP is worked, never pulled or moved on by the manager:
    # they wait in Approved until their WP starts.
    $grouped = @{}
    foreach ($p in @(& $Adapter.GetItems | Where-Object { Test-IsParent $_ })) {
        $pf = & $Adapter.GetItem $p.id
        foreach ($c in @($pf['children'])) { $grouped["$c"] = $p.id }
    }

    # 1. Find work whose policy to move on passes. The manager never moves it: the item's worker does (the operator, 2026-12-02).
    foreach ($item in @(& $Adapter.GetItems)) {
        if ($grouped.ContainsKey("$($item.id)")) { continue }
        $def = Get-StateDef $Config $item.state
        if ($def.kind -notin 'work', 'wait-children' -or $item.tags -contains $blocked) { continue }
        $full = & $Adapter.GetItem $item.id
        $iorder = Get-ItemOrder $Config $full
        $i = Get-StateIndex $iorder $item.state; if ($i -lt 0 -or $i -ge $iorder.Count - 1) { continue }
        $to = $iorder[$i + 1]
        $all = @(& $Adapter.GetItems)
        $t = Test-Move -Config $Config -Item $full -To $to -Adapter $Adapter -Root $Root -AllItems $all -SkipScripts
        if ($t.ok) {
            $report.ready += @{ id = $item.id; from = $item.state; to = $to; shift = $t.shift.name; wkr = "$(Get-StoredWkr $item.id)" }
        }
        elseif ($def.kind -eq 'work') {
            # What the worker still has to do; 'changed' is true when the list differs from the last pass, so the
            # manager tells the worker once per change rather than on every pass.
            $missing = @($t.failures | Where-Object { $_ -notmatch ' is full \(' })
            if ($missing.Count) {
                $key = "$($item.state)>$to|" + ($missing -join '|')
                $s = Read-BoardState; $rec = Get-ItemRecord $s $item.id
                $changed = "$($rec['lastFailures'])" -ne $key
                if ($changed -and -not $WhatIf) { $rec['lastFailures'] = $key; Write-BoardState $s }
                $report.failing += @{ id = $item.id; state = $item.state; to = $to; missing = $missing; changed = $changed }
            }
        }
    }

    # 2. Pull from each wait column into the next state while it has free slots.
    foreach ($w in @($Config.states | Where-Object { $_.kind -eq 'wait' })) {
        $i = Get-StateIndex $order $w.name; if ($i -lt 0 -or $i -ge $order.Count - 1) { continue }
        $next = Get-StateDef $Config $order[$i + 1]
        $all = @(& $Adapter.GetItems)
        # The manager hands an item to its worker; the worker moves it in. A slot handed out but not yet moved into still counts.
        $bs = Read-BoardState
        $handed = @($all | Where-Object { $_.state -eq $w.name -and $bs.ContainsKey("$($_.id)") -and "$($bs["$($_.id)"]['pullTo'])" -eq $next.name })
        $handedIds = @($handed | ForEach-Object { "$($_.id)" })
        # slotOnStart (the simple workflow, #197): an item takes a slot only once its worker moves it in; a hand-out holds none,
        # and the worker's move is refused if the state is full by then.
        $heldOut = if ($Config.ContainsKey('slotOnStart') -and $Config.slotOnStart) { 0 } else { $handed.Count }
        $free = if ($next.wipLimit) { $next.wipLimit - (Get-WipCount $all $next.name) - $heldOut } else { [int]::MaxValue }
        # A handed-out item still waiting has a worker that may never have started (its session start refused, say):
        # its start or resume is reported again on every pass, so its slot is never held with nobody working it.
        foreach ($h in $handed) {
            if ($grouped.ContainsKey("$($h.id)")) { continue }
            # A recorded wait stops the re-report until its condition is gone (#273).
            if (Get-ItemWait $Config $h $Adapter $Root -NoWrite) { continue }
            $hr = $bs["$($h.id)"]
            $hw = "$($hr['wkr'])"
            if (-not $hw -and $h.ContainsKey('parent') -and $h.parent) { $hw = "$(Get-StoredWkr $h.parent)" }
            $firstWork = @($order | Where-Object { (Get-StateDef $Config $_).kind -eq 'work' })[0]
            $ha = if ($hr['pullAction']) { "$($hr['pullAction'])" } elseif ($next.name -eq $firstWork -and $hw -eq "WKR-$($h.id)") { 'start-wkr' } else { 'resume-wkr' }
            $report.actions += @{ action = $ha; id = $h.id; wkr = $hw; state = $next.name; again = $true }
        }
        foreach ($cand in @(Get-PullOrder $Config @($all | Where-Object { $_.state -eq $w.name -and $_.tags -notcontains $blocked -and $handedIds -notcontains "$($_.id)" -and -not $grouped.ContainsKey("$($_.id)") }))) {
            # An Expedite item is pulled even into a full state; the others wait for a free slot.
            if ($free -le 0 -and -not (Test-IsExpedited $Config $cand)) { break }
            # Pulled only once its move into the next state would pass (Specified -> Building needs the spec agreed):
            # one that would not stays in the queue, and what it lacks is listed for the operator, not pulled.
            if ($w['pullWhenReady']) { $pt = Test-Move -Config $Config -Item $cand -To $next.name -Adapter $Adapter -Root $Root -AllItems $all }
            $lack = @(if ($w['pullWhenReady']) { $pt.failures | Where-Object { $_ -notmatch ' is full \(' } })
            if ($lack.Count) { $report.attention += @{ kind = 'not-ready'; id = $cand.id; state = $w.name; detail = ($lack -join '; ') }; continue }
            # Which worker owns an item is kept in the board state only.
            $owner = Get-StoredWkr $cand.id
            if (-not $owner -and $cand.ContainsKey('parent') -and $cand.parent) { $owner = Get-StoredWkr $cand.parent }
            # A worker is given out when an item is pulled into the first work state of the order.
            $firstWork = @($order | Where-Object { (Get-StateDef $Config $_).kind -eq 'work' })[0]
            if (-not $owner -and $next.name -eq $firstWork) {
                $wkr = "WKR-$($cand.id)"
                if (-not $WhatIf) { Set-StoredWkr $cand.id $wkr }
                $pa = @{ action = 'start-wkr'; id = $cand.id; wkr = $wkr; state = $next.name }
            }
            else { $pa = @{ action = 'resume-wkr'; id = $cand.id; wkr = "$owner"; state = $next.name } }
            $report.actions += $pa
            # Handed out, not moved: the worker moves the item into the slot (auto-advance does it on the worker's first step).
            # The action is kept so a later pass can report it again while the item still waits.
            if (-not $WhatIf) { $s = Read-BoardState; $pr = Get-ItemRecord $s $cand.id; $pr['pullTo'] = $next.name; $pr['pullAction'] = $pa.action; Write-BoardState $s }
            $report.pulls += @{ id = $cand.id; from = $w.name; to = $next.name }; $free--
        }
    }

    # 3. Watchdog and attention list.
    foreach ($item in @(& $Adapter.GetItems)) {
        $def = Get-StateDef $Config $item.state
        $since = Get-StateSince $item
        $waited = [math]::Round(($Now - $since.ToUniversalTime()).TotalHours, 1)
        if ($item.tags -contains $blocked) { $report.attention += @{ kind = 'blocked'; id = $item.id; state = $item.state; waitedHours = $waited } }
        elseif ($def.kind -eq 'wait-martin') { $report.attention += @{ kind = 'decision'; id = $item.id; state = $item.state; waitedHours = $waited } }
        if ($Config.tags.expedite -and @($item.tags) -contains $Config.tags.expedite -and -not (Test-IsFinished $Config $item.state) -and -not (Test-IsExpedited $Config $item)) { $report.attention += @{ kind = 'expedite-unapproved'; id = $item.id; state = $item.state } }
        # Open questions are read only for items on the board: past the entry state, or held by a worker. Reading the
        # evidence of every Proposed issue took most of a pass (#185).
        $onBoard = $item.state -ne (Get-EntryState $Config) -or (Get-StoredWkr $item.id)
        if ($onBoard) { foreach ($oq in @(Get-OperatorQuestions (Get-ItemEvidence $item $Root) $item)) { $report.attention += @{ kind = 'question'; id = $item.id; question = $oq.id; state = $item.state } } }
        # The options of a one-spec work package have no worker of their own: its worker is watched, not them.
        if ($def.kind -eq 'work' -and $def.stuckAfterMinutes -and $item.tags -notcontains $blocked -and -not $grouped.ContainsKey("$($item.id)")) {
            $idle = ($Now - (Get-LastActivity $item $Root)).TotalMinutes
            if ($idle -gt $def.stuckAfterMinutes) {
                $restarts = @(Get-ItemMoves $item | Where-Object { $_['restart'] }).Count
                $s = @{ id = $item.id; state = $item.state; idleMinutes = [math]::Round($idle) }
                $report.stuck += $s
                if ($restarts -eq 0) {
                    $report.actions += @{ action = 'restart-step'; id = $item.id; state = $item.state }
                    if (-not $WhatIf) { Add-StoredMove $item.id ([ordered]@{ from = $item.state; to = $item.state; shift = 'Restart'; at = $Now.ToString('o'); reason = 'hung; restarted once'; restart = $true }) }
                }
                else { $report.attention += @{ kind = 'hung'; id = $item.id; state = $item.state; detail = 'hung again after a restart' } }
            }
        }
    }
    $report.attention = @($report.attention | Sort-Object { -[double]($_['waitedHours'] ?? 0) })
    $report
}

function Format-AttentionList($Report) {
    $lines = @("# Waiting on the operator ($($Report.at))", '')
    $waits = @(if ($Report -is [Collections.IDictionary]) { $Report['waitingOnOperator'] | Where-Object { $_ } })
    foreach ($w in $waits) { $lines += "- $($w.hours) h, $($w.from): $($w.what) (holds $($w.holds))" }
    if (-not $Report.attention) { return ($lines + @(if (-not $waits.Count) { 'Nothing is waiting on you.' })) -join "`n" }
    foreach ($a in $Report.attention) {
        $lines += switch ($a.kind) {
            'decision'     { "- #$($a.id) is in **$($a.state)**, waiting for your decision ($($a.waitedHours) h)." }
            'blocked'      { "- #$($a.id) is **blocked** in $($a.state) ($($a.waitedHours) h)." }
            'question'     { "- #$($a.id) has open question **$($a.question)**." }
            'hung'         { "- #$($a.id) is hung in $($a.state): $($a.detail)." }
            'expedite-unapproved' { "- #$($a.id) is tagged Expedite without the operator's recorded approval; it is pulled in the usual order." }
            'not-ready'    { "- #$($a.id) waits in $($a.state) and is not pulled until: $($a.detail)." }
            'pull-refused' { "- #$($a.id) could not be pulled from $($a.state): $($a.detail)." }
            'finished-worktree' { "- #$($a.id) is finished and its worktree holds code that is not on main: $($a.path) $($a.detail). Delete it?" }
            default        { "- #$($a.id): $($a.kind)" }
        }
    }
    $lines -join "`n"
}

# The deviations from the approved design and docs (deviation.ps1), kept for the whole of the work: on the parent when the
# item has one. Each has a number, whose it is to approve ('designer' or 'architect'), what was approved, what was built
# and the technical reason. The worker records it and carries on; it is approved once all of the work is finished.
function Get-WholeWorkId($Adapter, $Id) {
    $i = & $Adapter.GetItem $Id
    if ($i -is [System.Collections.IDictionary] -and $i.Contains('parent') -and $i['parent']) { "$($i['parent'])" } else { "$Id" }
}
function Get-Deviations([string]$Root = '.', $Id) { @((Get-StoredItem $Root $Id)['deviations'] | Where-Object { $_ }) }
function Get-DeviationProblem([string]$Root = '.', $Id) {
    $open = @(Get-Deviations $Root $Id | Where-Object { $_['decided'] -ne 'approved' })
    if (-not $open.Count) { return $null }
    "#${Id}: " + (@($open | Group-Object { $_['owner'] } | ForEach-Object { "the $($_.Name) has not approved deviation(s) $((@($_.Group) | ForEach-Object { $_['n'] }) -join ', ')" }) -join '; ') + ' (deviation.ps1 lists them)'
}
# Why the deviations cannot be approved yet, or $null: all of the work is finished once every item of it is built.
function Get-UnfinishedWork($Config, $Adapter, $Id) {
    $i = & $Adapter.GetItem $Id
    $ids = if (Test-IsParent $i) { @($i['children']) } else { @($Id) }
    $left = @(foreach ($c in $ids) { $k = & $Adapter.GetItem $c; if ($k -and -not (Test-IsFinished $Config "$($k.state)") -and -not (Test-InReviewOrPast $Config $k)) { "#$c is in $($k.state)" } })
    if ($left.Count) { $left -join ', ' } else { $null }
}
# What a reviewer is told about them.
function Get-DeviationBrief([string]$Root = '.', $Id) {
    $d = @(Get-Deviations $Root $Id | ForEach-Object { "  $($_['n']). Approved: $($_['was']) Built: $($_['now']) Technical reason: $($_['reason'])$(if ($_['decided'] -eq 'rejected') { " Rejected by the $($_['owner']): the code must match what was approved." })" })
    "the recorded deviations from the approved design and docs:$(if ($d.Count) { "`n$($d -join "`n")`n" } else { ' none. ' })Anything built differently from the approved design or docs is a blocker, unless it is listed here with a technical reason and was not rejected. Lost data, or a security or privacy hole, is always a blocker."
}

# The small changes made to an approved spec while building (spec-fix.ps1 -Small), which the operator approves together at
# the end (spec-changes.ps1). Each has a number, what was approved, what was built and why.
function Get-SmallSpecChanges([string]$Root = '.', $Id) {
    $st = Get-StoredSpec $Root $Id
    if (-not $st -or -not $st.approval) { return }
    $st.approval['fixes'] | Where-Object { $_ -and $_['small'] }
}
# Why the item cannot go to In review or merge because of them, or $null: one is not approved, or was rejected and is still there.
function Get-SmallSpecChangeProblem([string]$Root = '.', $Id) {
    $all = @(Get-SmallSpecChanges $Root $Id)
    $wait = @($all | Where-Object { -not $_['decided'] }); $back = @($all | Where-Object { $_['decided'] -eq 'rejected' -and -not $_['putBack'] })
    $why = @()
    if ($wait.Count) { $why += "the operator has not approved $($wait.Count) small change(s) made while building ($(($wait | ForEach-Object { $_['n'] }) -join ', ')). Show them the list from spec-changes.ps1 once, then record their answer with spec-changes.ps1 -Words ""<their words>""" }
    if ($back.Count) { $why += "the operator rejected small change(s) $(($back | ForEach-Object { $_['n'] }) -join ', '): put each back in the spec and the code, then record it with spec-fix.ps1 -PutsBack <number>" }
    if ($why) { "#${Id}: $($why -join '; ')" } else { $null }
}
function Set-SmallSpecChangesShown([string]$Root = '.', $Id, [int[]]$Numbers) {
    Update-StoredSpec $Root $Id { param($r) $r['specChangesShown'] = @{ numbers = @($Numbers); at = (Get-Date).ToUniversalTime().ToString('o') } }.GetNewClosure()
}
function Set-SmallSpecChangesDecided([string]$Root = '.', $Id, [string]$Words, [int[]]$Reject = @()) {
    Update-StoredSpec $Root $Id {
        param($r)
        foreach ($f in @($r['approvals']['Spec']['fixes'] | Where-Object { $_ -and $_['small'] -and -not $_['decided'] })) {
            $f['decided'] = $(if ([int]$f['n'] -in $Reject) { 'rejected' } else { 'approved' }); $f['words'] = $Words; $f['decidedAt'] = (Get-Date).ToUniversalTime().ToString('o')
        }
        $r.Remove('specChangesShown')
    }.GetNewClosure()
}
function Set-SmallSpecChangePutBack([string]$Root = '.', $Id, [int]$Number) {
    Update-StoredSpec $Root $Id { param($r) foreach ($f in @($r['approvals']['Spec']['fixes'] | Where-Object { $_ -and $_['small'] -and [int]$_['n'] -eq $Number })) { $f['putBack'] = (Get-Date).ToUniversalTime().ToString('o') } }.GetNewClosure()
}

# A separate reviewer's word on a changed spec, in .specify/reviews/spec-change.md: 'Spec sha256: <the changed spec's>'
# (spec-hash.ps1 prints it) and one 'Verdict:' line, 'nothing for people' (nothing they see or do, no permanent name and
# no scope changes), 'small change' (made for a good reason; the scope, the outcome and every acceptance check stand, and no
# permanent name, data contract or rule for who can see or do what changes), 'put back' (a rejected change is out again), or
# 'only what was answered'. Returns why it does not cover this version with $Verdict, or $null.
function Get-SpecChangeProblem([string]$Root = '.', [string]$SpecFile, [string]$Verdict) {
    $f = Join-Path $Root '.specify/reviews/spec-change.md'
    if (-not (Test-Path $f)) { return "no review of the change: a separate reviewer compares the two versions and writes $f with 'Spec sha256: <hash>' and 'Verdict: $Verdict'" }
    $t = (Get-Content $f -Raw) -replace "`r`n", "`n"
    $h = [regex]::Matches($t, '(?im)^\W*Spec sha256:\W*(?<h>[0-9a-f]{64})\W*$')
    if (-not $h.Count -or -not (Test-TextHash $SpecFile $h[$h.Count - 1].Groups['h'].Value.ToLowerInvariant())) { return "the review of the change ($f) is of another version of the spec: have this version reviewed" }
    $v = [regex]::Matches($t, '(?im)^\W*Verdict:\W*(?<v>.*?)[\W]*$')
    if ($v.Count -ne 1 -or $v[0].Groups['v'].Value -ne $Verdict) { return "the review of the change does not say 'Verdict: $Verdict'$(if ($v.Count) { " (it says '$($v[0].Groups['v'].Value)')" }): ask the operator" }
    $null
}
# Whether a product file is held while a spec revision waits. With no paths named (set-blocked.ps1 -Holds), all of it is.
function Test-PathHeld([string]$Root = '.', $Id, [string]$Rel) {
    $h = @((Get-StoredItem $Root $Id)['holds'] | Where-Object { "$_".Trim() })
    if (-not $h.Count) { return $true }
    $r = $Rel.Replace('\', '/').TrimStart('/')
    foreach ($g in $h) {
        $p = "$g".Trim().Replace('\', '/').TrimStart('/')
        if ($p -match '[*?]') { if ($r -match ('(?i)^' + ([regex]::Escape($p) -replace '\\\*\\\*/', '(.*/)?' -replace '\\\*\\\*', '.*' -replace '\\\*', '[^/]*' -replace '\\\?', '[^/]') + '$')) { return $true } }
        elseif ($r -ieq $p.TrimEnd('/') -or $r.StartsWith($p.TrimEnd('/') + '/', [StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    $false
}
# Everything recorded as waiting on the operator, longest first: each item's wait, and each design or architecture
# request shown to the operator. A permission prompt leaves no record, so it is never here.
function Get-OperatorWaits($Config, $Adapter, [string]$Root = '.') {
    $old = $script:StoreRoot
    try {
        $script:StoreRoot = (Resolve-Path $Root).Path; $s = Read-BoardState
        $utc = { param($v) if ($v -is [datetime]) { $v.ToUniversalTime() } else { [datetime]::Parse("$v", [Globalization.CultureInfo]::InvariantCulture).ToUniversalTime() } }
        $rows = @(
            foreach ($i in @(& $Adapter.GetItems)) {
                if (Test-IsFinished $Config $i.state) { continue }
                $w = Get-ItemWait $Config $i $Adapter $Root -NoWrite
                if ($w -and "$($w['on'])" -eq 'operator') {
                    $r = $s["$($i.id)"]; $h = @(if ($r) { $r['holds'] | Where-Object { $_ } })
                    @{ from = 'worker'; id = "$($i.id)"; what = "$($w['what'])"; since = (& $utc $w['at']); holds = $(if ($h.Count) { "#$($i.id): $($h -join ', ')" } else { "#$($i.id)" }) }
                }
            }
            foreach ($k in 'designs', 'archs') {
                if (-not $s[$k]) { continue }
                foreach ($n in @($s[$k].Keys)) {
                    $d = $s[$k][$n]; if ("$($d['state'])" -ne 'In review') { continue }
                    $mv = @($d['moves'] | Where-Object { $_ }) | Select-Object -Last 1
                    @{ from = $(if ($k -eq 'designs') { 'designer' } else { 'architect' }); id = "$n"; what = "approval of $(if ($k -eq 'designs') { 'design' } else { 'architecture' }) request ${n}: $($d['what'])"; since = (& $utc $mv['at']); holds = "#$($d['item'])" }
                }
            }
        )
        $now = (Get-Date).ToUniversalTime()
        @($rows | Sort-Object { $_.since } | ForEach-Object { $_['hours'] = [math]::Round(($now - $_.since).TotalHours, 1); $_['since'] = $_.since.ToString('o'); $_ })
    } finally { $script:StoreRoot = $old }
}

# A button or menu label the operator picked ("Approve as written", "Yes, approve") is the tool's text, not his words:
# an approval needs what he said. True when the words are only such a fixed phrase.
function Test-IsFixedApprovalPhrase([string]$Words) {
    $w = (("$Words".ToLowerInvariant() -replace '\(recommended\)\s*$', '' -replace '[^\w\s]', ' ') -replace '\s+', ' ').Trim()
    $w -match '^(?:(?:yes|ok|okay|sure)\s)?(?:yes|y|ok|okay|sure|lgtm|go|go ahead|proceed|continue|confirm(?:ed)?|approve[ds]?|accept(?:ed)?|agree[ds]?)(?:\s(?:it|this|that|all|now|the\s)?\s?(?:revised\s)?(?:spec|plan|package|work package|wp|changes?)?(?:\s?as written|\sas is|\sand build)?)?$'
}

Export-ModuleMember -Function Get-FinishedWorktrees, Remove-FinishedWorktrees, Get-WholeWorkId, Get-Deviations, Get-DeviationProblem, Get-UnfinishedWork, Get-DeviationBrief, Get-DocCommitProblem, Get-DocOwner, Get-BranchDocs, Get-OneSpecProblem, Test-InBatch, Test-AutoFixOn, Get-OtherItemWait, Get-OtherItemCommits, Get-OtherItemWork, Test-LaterPackage, Test-OperatorAsked, Get-FalseWait, Get-BackgroundRuns, Get-SpecChangeProblem, Get-SmallSpecChanges, Get-SmallSpecChangeProblem, Set-SmallSpecChangesShown, Set-SmallSpecChangesDecided, Set-SmallSpecChangePutBack, Test-PathHeld, Get-OperatorWaits, Get-ReviewCount, Test-IsParent, Get-ReviewProblem, Get-ItemEscrow, Get-EscrowEnd, Get-FullTestsHold, Get-RoundHold, Get-BuildPackage, Get-CurrentPackage, Get-StoredItem, Set-StoredItemValue, Get-Leftovers, Get-LeftoversProblem, Set-StoredLeftovers, Get-UnansweredLeftovers, Get-PersonalDataProblems, Test-InReviewOrPast, Test-ReadyByItems, Get-ParentPackageProblems, Set-StoredItemConfig, Get-StoredItemConfigHash, Get-ItemConfig, Get-RunGate, Test-GateApproved, Test-AtGate, Get-WorktreeLeftovers, Get-ItemPackages, Update-RunOldPaths, Get-GateTextProblem, Get-ApprovalWordingProblems, Get-WipCount,Get-E2EProofProblem, Test-ArchitectureDoc, Test-RepoRuleFile, Add-StoredChange, Get-StoredChange, Test-ApprovedChangeBlob, Add-StoredTargetedRun, Test-NoCodeChange, Test-CodeFile, Get-CodeOnly, Get-StoredCodeVerdict, Set-StoredCodeVerdict, Get-StoredProof, Set-StoredRepro, Get-StoredRepro, Set-StoredProof, Get-RecordTermsHash, Test-GateVerdict, Get-StoredGate, Set-StoredGate, Test-OperatorActed, Get-OperatorQuestions, Test-QuestionsNeedReview, Set-StoredWait, Clear-StoredWait, Get-StoredWait, Get-WaitGone, Get-ItemWait, Format-Wait, Get-NextStep, Get-ItemWorktrees, Get-StaffingRows, Get-StaffingActions, Test-OperatorSaid, Get-ItemOutstandingWork, Get-BuildState, Test-BeforeBuilding, Test-IsFixedApprovalPhrase, Get-WorkerPrefix, Get-RouteMismatch, Get-OtherItemPrs, Get-TitleWords, Get-DuplicateCandidates, Test-IsSyncedPath, Get-SyncedChangeRefusal, New-ManagerDir, Set-StoredApproval, Get-StoredConfidence, Set-StoredConfidence, Get-BuildCommands, Get-EvidenceItem, Get-TopicBranch, Get-SupportedState, Get-AdoptionPlan, Format-AdoptionPlan, Invoke-AdoptionApply, Test-IsParent, Get-ItemOrder, Get-WorkflowConfig, Get-WorkflowConfigProblem, Get-OperatorOnlyMatch, Get-StateIndex, Get-PullOrder, Test-IsExpedited, Get-AssumptionProblem, Get-SharedDriftAt, Get-SliceLayers, Get-SliceProblem, Get-CategoryState, Get-EntryState, Test-StateFlag, Test-IsFinished, Get-StateDef, New-FileBoardAdapter, New-GitHubBoardAdapter, Get-BoardAdapter,
    Get-ItemEvidence, Get-Section, Get-ItemMoves, Get-StateSince, Test-Check, Test-Move, Move-WorkItem, Invoke-WorkflowManager, Format-AttentionList, Get-OpenQuestions, Sync-ItemWatch,
    Get-SpecAgreed, Get-SpecApprovalProblem, Get-SpecApproval, Get-StoredSpec, Set-StoredSpecPresented, Set-StoredSpecApproval, Add-StoredSpecFix, Get-CurrentItemId, Get-StoredApproval,Resolve-SpecPath, Get-SharedSource, Get-RetroNote, Get-TextHash, Test-TextHash, Get-ItemFolder, Get-ItemRecordPath, New-ItemFolder, Get-ItemDocsMode, Get-ArtifactName, Get-ItemArtifacts, Get-ItemArtifactText, Get-ItemArtifactVersions, Get-ItemDocFiles, Publish-ItemDocs, Get-ItemDocsDrift, Restore-ItemDocs, Get-ItemDocsRepoArgs, Get-LastActivity, Get-StoredWkr, Get-ItemRoot, Get-StoredWorktree, Set-StoredWorktree, Get-FrontMatter, Get-SkillText, Get-SkillCopies, Resolve-SkillsFolder, Get-SharedDrift
