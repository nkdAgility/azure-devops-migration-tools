# Stop hook: a worker's chat is named [WKR#<id>][<state>] - <system> - <topic>, with the item's current state.
# Reads the hook payload on stdin. Only a worker's checkout (.specify/items/current.json) is checked; the manager's is not.
# Asks the worker to rename (exit 2, the reason on stderr) when the title is missing or does not match; otherwise exits 0.
$ErrorActionPreference = 'Stop'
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
    Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
    $cfg = Get-WorkflowConfig -Root $root
    $ad = Get-BoardAdapter $cfg $root
    $state = (& $ad.GetItem $id).state
    $want = "[WKR#$id][$state] - "
    if ($title -and $title.StartsWith($want) -and $title -match '^\[WKR#\d+\]\[[^\]]+\] - \S.* - \S') { exit 0 }
    $now = if ($title) { '`' + $title + '`' } else { 'unnamed' }
    [Console]::Error.WriteLine('Rename this chat to `' + $want + '<system> - <topic>`: the item''s issue number, its current state (' + $state + '), the system it touches and a few words on what it is for. It is now: ' + $now + '.')
    exit 2
}
catch { exit 0 }  # The name check never stops work on its own error.
