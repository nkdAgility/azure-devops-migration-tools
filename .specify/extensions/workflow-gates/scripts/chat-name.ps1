# Stop hook: a worker's chat is named [<type>#<id>][<state>] - <system> - <topic>: <type> is BUG, PBI or FBK (WKR for any
# other type), from the item the worker was created for; <id> is fixed for the worker's life.
# Reads the hook payload on stdin. The name is checked only in a worker's checkout (.specify/items/current.json).
# Asks the worker to rename (exit 2, the reason on stderr) when the title is missing or does not match; otherwise exits 0.
$ErrorActionPreference = 'Stop'
# A workflow step (started by wf-run.ps1) has no chat to name (#277).
if ($env:NKDA_STEP) { exit 0 }
# Spec Kit stops a hook at 30 s with exit 2, which keeps the agent going (github/spec-kit issue 5336). The check runs in a
# child process given 20 s; if it has not finished (a slow board call), the hook lets the stop stand (#181).
if (-not $env:NKDA_CHAT_NAME_CHILD) {
    $payload = [Console]::In.ReadToEnd()
    $psi = [Diagnostics.ProcessStartInfo]::new((Get-Process -Id $PID).Path, "-NoProfile -File `"$PSCommandPath`"")
    $psi.RedirectStandardInput = $true; $psi.RedirectStandardError = $true; $psi.RedirectStandardOutput = $true; $psi.UseShellExecute = $false
    $psi.Environment['NKDA_CHAT_NAME_CHILD'] = '1'
    $p = [Diagnostics.Process]::Start($psi); $p.StandardInput.Write($payload); $p.StandardInput.Close()
    $errTask = $p.StandardError.ReadToEndAsync(); $outTask = $p.StandardOutput.ReadToEndAsync()
    if (-not $p.WaitForExit(20000)) { try { $p.Kill($true) } catch { }; exit 0 }
    $p.WaitForExit()
    if ($outTask.Result) { [Console]::Out.Write($outTask.Result) }
    if ($errTask.Result) { [Console]::Error.Write($errTask.Result) }
    exit $p.ExitCode
}
# After the name, the same hook keeps work moving (system-fixes part D): a worker whose item has a next step and no
# recorded wait, or a manager whose pass lists a start-wkr or resume-wkr, is sent back once with that step. It never
# blocks twice on the same step in a session, never blocks a recorded wait, and lets the stop stand when another
# stop hook already sent the agent back (stop_hook_active).
function Send-Nudge([string]$Root, [string]$Session, [string]$Step) {
    # The step last nudged in this session, kept under the main checkout's .specify/manager/ (ignored by git).
    $common = git -C $Root rev-parse --git-common-dir 2>$null
    $main = if ($LASTEXITCODE -eq 0 -and $common) { Split-Path ([IO.Path]::GetFullPath($(if ([IO.Path]::IsPathRooted($common)) { $common } else { Join-Path $Root $common }))) -Parent } else { $Root }
    $dir = Join-Path $main '.specify/manager/stop-nudge'
    $sid = if ($Session -match '^[\w-]+$') { $Session } else { 'unknown' }
    $f = Join-Path $dir "$sid.json"
    # The same step is let through once per hour, not once per session: a worker that stops on it again later, with
    # still no recorded wait, is sent back again (unrecorded waits, #3388 retro). stop_hook_active stops a loop.
    if (Test-Path $f) { $prev = Get-Content $f -Raw | ConvertFrom-Json; if ("$($prev.step)" -eq $Step -and ((Get-Date).ToUniversalTime() - [datetime]::Parse("$($prev.at)").ToUniversalTime()).TotalMinutes -lt 60) { exit 0 } }
    New-ManagerDir (Join-Path $main '.specify/manager'); New-Item -ItemType Directory -Force $dir | Out-Null
    @{ step = $Step; at = (Get-Date).ToUniversalTime().ToString('o') } | ConvertTo-Json -Compress | Set-Content $f -Encoding utf8
    [Console]::Error.WriteLine("Your item has a next step and no recorded wait: $Step. Do it, or record why with wait.ps1.")
    exit 2
}
try {
    $call = [Console]::In.ReadToEnd() | ConvertFrom-Json
    if ($call.stop_hook_active) { exit 0 }
    $root = if ($call.cwd) { "$($call.cwd)" } else { '.' }
    $top = git -C $root rev-parse --show-toplevel 2>$null
    if ($LASTEXITCODE -eq 0 -and $top) { $root = $top }
    $title = $null
    if ($call.transcript_path -and (Test-Path $call.transcript_path)) {
        $line = Select-String -Path $call.transcript_path -Pattern '"type":"custom-title"' | Select-Object -Last 1
        if ($line) { $title = ($line.Line | ConvertFrom-Json).customTitle }
    }
    # A manager's session is never treated as a worker's, even in a worker's worktree (#194).
    if ($title -and $title -match '^\s*MANAGER\b') { $isManager = $true } else { $isManager = $false }
    # The UX designer's chat (DESIGNER, in the main checkout) is neither a worker's nor the manager's: nothing to check.
    if ($title -and $title -match '^\s*DESIGNER\b') { exit 0 }
    # The same for the architect's chat (ARCHITECT, in the main checkout).
    if ($title -and $title -match '^\s*ARCHITECT\b') { exit 0 }
    $cur = Join-Path $root '.specify/items/current.json'
    if (-not (Test-Path $cur) -or $isManager) {
        # The manager's check runs only in the main checkout (not a worktree) of a repo with a workflow.
        $gd = git -C $root rev-parse --git-dir 2>$null; $gc = git -C $root rev-parse --git-common-dir 2>$null
        $isMain = $gd -and $gc -and ([IO.Path]::GetFullPath($(if ([IO.Path]::IsPathRooted($gd)) { $gd } else { Join-Path $root $gd })) -eq [IO.Path]::GetFullPath($(if ([IO.Path]::IsPathRooted($gc)) { $gc } else { Join-Path $root $gc })))
        if (-not $isMain -or -not (Test-Path (Join-Path $root '.specify/memory/workflow.json'))) { exit 0 }
        Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
        $cfg = Get-WorkflowConfig -Root $root
        $acts = @(Get-StaffingActions $cfg $root (Get-BoardAdapter $cfg $root))
        if (-not $acts.Count) { exit 0 }
        Send-Nudge $root "$($call.session_id)" ("the pass lists " + (($acts | ForEach-Object { "$($_.action) #$($_.id) ($($_.why))" }) -join '; '))
    }
    $id = "$((Get-Content $cur -Raw | ConvertFrom-Json).number)"
    if (-not $id) { exit 0 }
    # current.json written by an earlier session, for an item now finished: this is that item's old worktree, and the
    # chat is not renamed after it (#3505 was told to rename to #3509's). The worker is told to move instead.
    $wfOwn = Join-Path $root '.specify/items/worker.json'
    $ownSession = (Test-Path $wfOwn) -and "$(try { (Get-Content $wfOwn -Raw | ConvertFrom-Json).session } catch { '' })" -eq "$($call.session_id)"
    if (-not $ownSession) {
        Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
        $lc = Get-WorkflowConfig -Root $root
        $left = @(Get-WorktreeLeftovers $root 0 $lc (Get-BoardAdapter $lc $root))
        if ($left.Count) { Send-Nudge $root "$($call.session_id)" "this worktree holds another item's leftovers ($($left -join ', ')): it is that item's old worktree. Do no work here; ask the manager to start you in a fresh worktree" }
    }
    # The worker's number is the item it was created for (its parent, when it holds several items), fixed for its life
    # (the operator, 2026-12-02). It is kept in .specify/items/worker.json; a worker that has none yet keeps the number its
    # chat already carries, else takes its current item's.
    Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
    $cfg = Get-WorkflowConfig -Root $root
    $ad = Get-BoardAdapter $cfg $root
    $get = { param($n) try { $it = & $ad.GetItem "$n" 2>$null; if ($it -and $it.state) { $it } } catch { $null } }
    # A worker number is always an item on the board: an older WKR number that is not an item (WKR#083) is never kept.
    $wf = Join-Path $root '.specify/items/worker.json'
    # The file belongs to the session that wrote it: in a worktree reused by a new worker, an earlier worker's number is
    # never taken (#3472 was told to rename to #3454's). A file from another session, or with none, is worked out again.
    $sid = "$($call.session_id)"
    $wj = if (Test-Path $wf) { try { Get-Content $wf -Raw | ConvertFrom-Json } catch { $null } } else { $null }
    $wid = if ($wj -and $sid -and $wj.PSObject.Properties['session'] -and "$($wj.session)" -eq $sid) { "$($wj.number)" } else { $null }
    $own = if ($wid) { & $get $wid } else { $null }
    if (-not $own) {
        $m = if ($title) { [regex]::Match($title, '^\[(?:WKR|BUG|PBI|FBK)#(\d+)\]') } else { $null }
        $own = if ($m -and $m.Success) { & $get $m.Groups[1].Value } else { $null }
        $wid = if ($own) { "$([int]$m.Groups[1].Value)" } else { $id }
        if (-not $own) { $own = & $get $id }
        # Kept only from a successful read: a failed one (a rate limit) must not fix the worker to another number (#252).
        if ($own) { @{ number = $wid; session = $sid } | ConvertTo-Json | Set-Content $wf -Encoding utf8 }
    }
    # A failed lookup never stands in for a state: say so and leave the name alone.
    if (-not $own) { [Console]::Error.WriteLine("chat-name: #$wid could not be read from the board, so the chat name was not checked."); exit 0 }
    $state = $own.state
    $id = $wid
    $pre = Get-WorkerPrefix $own.type
    $want = "[$pre#$id][$state] - "
    if (-not ($title -and $title.StartsWith($want) -and $title -match '^\[[A-Z]+#\d+\]\[[^\]]+\] - \S.* - \S')) {
        $now = if ($title) { '`' + $title + '`' } else { 'unnamed' }
        [Console]::Error.WriteLine('Rename this chat to `' + $want + '<system> - <topic>`: your item''s type (' + $pre + '), your permanent worker number, its current state (' + $state + '), the system it touches and a few words on what it is for. It is now: ' + $now + '.')
        exit 2
    }
    # The name is right: does the worker's current item have a next step and no recorded wait?
    $citem = & $get "$((Get-Content $cur -Raw | ConvertFrom-Json).number)"
    if (-not $citem) { exit 0 }
    $n = & (Get-Module Workflow) { param($c, $i, $a, $r) $script:StoreRoot = $r; Get-NextStep $c $i $a $r } $cfg $citem $ad $root
    if ($n.kind -ne 'step') { exit 0 }
    Send-Nudge $root "$($call.session_id)" $n.text
}
catch { exit 0 }  # The name check never stops work on its own error.
