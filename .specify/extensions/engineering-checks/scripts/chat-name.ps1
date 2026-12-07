# Stop hook: a worker's chat is named [<type>#<id>][<state>] - <system> - <topic>: <type> is BUG, PBI or FBK (WKR for any
# other type), from the item the worker was created for; <id> is fixed for the worker's life.
# Reads the hook payload on stdin. Only a worker's checkout (.specify/items/current.json) is checked; the manager's is not.
# Asks the worker to rename (exit 2, the reason on stderr) when the title is missing or does not match; otherwise exits 0.
$ErrorActionPreference = 'Stop'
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
try {
    $call = [Console]::In.ReadToEnd() | ConvertFrom-Json
    if ($call.stop_hook_active) { exit 0 }
    $root = if ($call.cwd) { "$($call.cwd)" } else { '.' }
    $top = git -C $root rev-parse --show-toplevel 2>$null
    if ($LASTEXITCODE -eq 0 -and $top) { $root = $top }
    $cur = Join-Path $root '.specify/items/current.json'
    if (-not (Test-Path $cur)) { exit 0 }
    $id = "$((Get-Content $cur -Raw | ConvertFrom-Json).number)"
    if (-not $id) { exit 0 }
    $title = $null
    if ($call.transcript_path -and (Test-Path $call.transcript_path)) {
        $line = Select-String -Path $call.transcript_path -Pattern '"type":"custom-title"' | Select-Object -Last 1
        if ($line) { $title = ($line.Line | ConvertFrom-Json).customTitle }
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
    $wid = if (Test-Path $wf) { "$((Get-Content $wf -Raw | ConvertFrom-Json).number)" } else { $null }
    $own = if ($wid) { & $get $wid } else { $null }
    if (-not $own) {
        $m = if ($title) { [regex]::Match($title, '^\[(?:WKR|BUG|PBI|FBK)#(\d+)\]') } else { $null }
        $own = if ($m -and $m.Success) { & $get $m.Groups[1].Value } else { $null }
        $wid = if ($own) { "$([int]$m.Groups[1].Value)" } else { $id }
        if (-not $own) { $own = & $get $id }
        @{ number = $wid } | ConvertTo-Json | Set-Content $wf -Encoding utf8
    }
    # A failed lookup never stands in for a state: say so and leave the name alone.
    if (-not $own) { [Console]::Error.WriteLine("chat-name: #$wid could not be read from the board, so the chat name was not checked."); exit 0 }
    $state = $own.state
    $id = $wid
    $pre = Get-WorkerPrefix $own.type
    $want = "[$pre#$id][$state] - "
    if ($title -and $title.StartsWith($want) -and $title -match '^\[[A-Z]+#\d+\]\[[^\]]+\] - \S.* - \S') { exit 0 }
    $now = if ($title) { '`' + $title + '`' } else { 'unnamed' }
    [Console]::Error.WriteLine('Rename this chat to `' + $want + '<system> - <topic>`: your item''s type (' + $pre + '), your permanent worker number, its current state (' + $state + '), the system it touches and a few words on what it is for. It is now: ' + $now + '.')
    exit 2
}
catch { exit 0 }  # The name check never stops work on its own error.
