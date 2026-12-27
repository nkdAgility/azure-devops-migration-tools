# The retrospective's evidence: this worker's own chat, rendered as readable turns for the blind reviewer.
# Finds the transcript the agent keeps for this worktree (in a dot folder under the home directory:
# <agent folder>/projects/<worktree path, mangled>/<session>.jsonl): the worker's own session, never a workflow
# run's prompt step, and writes
# .specify/reviews/retro-transcript.md: each user turn, each reply, and each tool call with the start of its result.
# -Session picks a transcript by id; -Path names one directly. What the operator typed while the worker was working is
# included, and a summary of a shortened chat is marked as the agent's own text.
# Refused while a pull request of the item is open or a work package is left: the retrospective is run once, at the end.
param([string]$Session, [string]$Path, [int]$ResultChars = 600)
$ErrorActionPreference = 'Stop'
$root = (git rev-parse --show-toplevel).Trim()
$curItem = Join-Path $root '.specify/items/current.json'
if (Test-Path $curItem) {
    Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
    $rid = "$((Get-Content $curItem -Raw | ConvertFrom-Json).number)"
    $pk = Get-ItemPackages $root $rid
    if ($pk.left) { Write-Error "#$rid still has work packages to build (WP$($pk.current) of $($pk.total)): run the retrospective once, after the last pull request has merged."; exit 1 }
    if (git remote 2>$null) {
        $pulls = gh api -X GET 'repos/{owner}/{repo}/pulls' -f state=open -f per_page=100 2>$null | ConvertFrom-Json
        if ($LASTEXITCODE -ne 0) { Write-Error "the open pull requests could not be read, so it is not known whether #$rid's last one has merged. Try again."; exit 1 }
        $openPr = @($pulls | Where-Object { $_ -and ("$($_.head.ref)" -match "^topic/$rid(-|$)" -or "$($_.body)" -match "(?i)\brefs?\s+#$rid\b") })
        if ($openPr.Count) { Write-Error "#$rid still has an open pull request ($((@($openPr) | ForEach-Object { "#$($_.number)" }) -join ', ')): run the retrospective once, after the last one has merged."; exit 1 }
    }
}
function Text($c) { if ($c -is [string]) { $c } else { (@($c) | Where-Object { $_.type -eq 'text' } | ForEach-Object text) -join "`n" } }
if (-not $Path) {
    $mangled = ([IO.Path]::GetFullPath($root)) -replace '[:\\/.]', '-'
    $dirs = @(Get-ChildItem $HOME -Directory -Force -Filter '.*' -ErrorAction SilentlyContinue | ForEach-Object { Join-Path $_.FullName "projects/$mangled" } | Where-Object { Test-Path $_ })
    if (-not $dirs) { Write-Error "No transcripts found for this worktree ($mangled)."; exit 1 }
    $file = if ($Session) { $dirs | ForEach-Object { Join-Path $_ "$Session.jsonl" } | Where-Object { Test-Path $_ } | Select-Object -First 1 }
            else {
                # The worker's own session, not the newest file. A workflow run's prompt steps keep transcripts here
                # too (they start "Follow the instructions in .specify/..." or with a /speckit command), and a
                # worktree may have served other items' workers before. The worker's session is the one whose first
                # message names this item ("wkr #<id>" or "issue #<id>"); the latest such, if it was started more than once.
                $cur = Join-Path $root '.specify/items/current.json'
                if (-not (Test-Path $cur)) { Write-Error 'No current item, so the worker''s session cannot be told apart; pass -Session or -Path.'; exit 1 }
                $id = "$((Get-Content $cur -Raw | ConvertFrom-Json).number)"
                $mine = foreach ($f in (Get-ChildItem $dirs -Filter *.jsonl)) {
                    $first = $null
                    foreach ($l in [IO.File]::ReadLines($f.FullName)) { try { $e = $l | ConvertFrom-Json } catch { continue }; if ($e.type -eq 'user' -and $e.message) { $first = Text $e.message.content; break } }
                    $first = ("$first" -replace '(?s)<system-reminder>.*?</system-reminder>', '').Trim()
                    if ($first -match '^(Follow the instructions in \.specify/|<command-(message|name)>)') { continue }
                    # A manager's brief may name the item anywhere in its first message, not only as "wkr #<id>" (#163).
                    if ($first -match "(?i)#$id\b") { $f }
                }
                if (-not $mine) { Write-Error "No session in this worktree's transcripts was started for #$id; pass -Session or -Path."; exit 1 }
                ($mine | Sort-Object LastWriteTime | Select-Object -Last 1).FullName
            }
} else { $file = $Path }
if (-not $file -or -not (Test-Path $file)) { Write-Error "Transcript not found: $file"; exit 1 }

$out = [Collections.Generic.List[string]]::new()
$out.Add("# Transcript: $(Split-Path $file -Leaf)`n")
foreach ($line in Get-Content $file) {
    try { $e = $line | ConvertFrom-Json } catch { continue }
    $at = if ($e.timestamp) { " ($($e.timestamp))" } else { '' }
    if ($e.type -eq 'attachment' -and $e.attachment.type -eq 'queued_command') {
        $by = if ($e.attachment.origin.kind) { $e.attachment.origin.kind } else { 'human' }
        $t = (Text $e.attachment.prompt).Trim()
        if ($t -and $by -eq 'human' -and $t -notmatch '^\s*<') { $out.Add("## User, typed while the worker was working$at`n$t`n") }
        continue
    }
    if ($e.type -notin 'user', 'assistant' -or -not $e.message) { continue }
    foreach ($c in @($e.message.content)) {
        if ($c -is [string] -or $c.type -eq 'text') {
            $t = (Text $c).Trim(); if (-not $t) { continue }
            $out.Add("## $(if ($e.isCompactSummary) { 'Summary, written by the agent' } elseif ($e.type -eq 'user') { 'User' } else { 'Worker' })$at`n$t`n")
        } elseif ($c.type -eq 'tool_use') {
            $arg = ($c.input | ConvertTo-Json -Compress -Depth 4); if ($arg.Length -gt 800) { $arg = $arg.Substring(0, 800) + ' ...' }
            $out.Add("### Tool call: $($c.name)$at`n``````n$arg`n``````n")
        } elseif ($c.type -eq 'tool_result') {
            $r = (Text $c.content).Trim(); if ($r.Length -gt $ResultChars) { $r = $r.Substring(0, $ResultChars) + ' ...' }
            $out.Add("### Tool result`n``````n$r`n``````n")
        }
    }
}
New-Item -ItemType Directory -Force (Join-Path $root '.specify/reviews') | Out-Null
$dest = Join-Path $root '.specify/reviews/retro-transcript.md'
$out -join "`n" | Set-Content $dest -Encoding utf8
"transcript written: $dest ($($out.Count) entries)"
exit 0
