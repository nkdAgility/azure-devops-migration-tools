# Decides whether the commits from -From to -To (default: the item's proof commit to HEAD) change what the software
# does. A change that does not keeps its end-to-end proof and blind review. The worker's own session is not asked:
#   1. The deterministic check: docs, text and records, and comment- or layout-only edits to code, change nothing.
#   2. Anything else goes to a fresh, separate agent call that sees only the diff, with no tools and none of the
#      worker's context. The agent is the repo's own (the integration in .specify/init-options.json), run headless.
# The verdict is kept in board state for that change to the code, whatever commits hold it, where the proof and review checks read it.
#   pwsh -NoProfile -File .specify/extensions/workflow-gates/scripts/code-changed.ps1 [-From <sha>] [-To <sha>] [-Id <n>]
# Exit 0: no code changed. Exit 1: code changed, or no verdict could be reached.
param([string]$From, [string]$To = 'HEAD', [int]$Id, [string]$Root = '.')
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$full = (Resolve-Path $Root).Path
$cfg = Get-WorkflowConfig
$cur = Join-Path $Root '.specify/items/current.json'
if (-not $Id -and (Test-Path $cur)) { $Id = (Get-Content $cur -Raw | ConvertFrom-Json).number }
if (-not $From -and $Id) { $p = & (Get-Module Workflow) { param($r, $i) $script:StoreRoot = $r; Get-StoredProof $i } $full $Id; if ($p) { $From = "$($p['sha'])" } }
if (-not $From) { Write-Error 'no -From commit, and no proof is recorded for the item to compare against'; exit 1 }
$From = "$(git -C $Root rev-parse $From 2>$null)".Trim(); $To = "$(git -C $Root rev-parse $To 2>$null)".Trim()
if (-not $From -or -not $To) { Write-Error 'a commit could not be read'; exit 1 }
$span = "$($From.Substring(0,8))..$($To.Substring(0,8))"
$same = & (Get-Module Workflow) { param($r, $a, $b, $c) $script:StoreRoot = $r; Test-NoCodeChange $r $a $b $c } $full $From $To $cfg
if ($same) { "no code changed in ${span}: only docs, text, records, comments or layout, or decided so before"; exit 0 }
$kept = & (Get-Module Workflow) { param($r, $a, $b, $c) $script:StoreRoot = $r; Get-StoredCodeVerdict $r $a $b $c } $full $From $To $cfg
if ($kept) { "code changed in ${span} (decided before): $($kept['reason'])"; exit 1 }
$files = @(git -C $Root diff --name-only $From $To | Where-Object { $_ -and (Test-CodeFile $_ $cfg) })
$diff = (git -C $Root diff --unified=3 $From $To -- @files) -join "`n"
if ($diff.Length -gt 60000) { "code changed in ${span}: the diff is too large to judge it any other way"; exit 1 }
$io = Join-Path $Root '.specify/init-options.json'
$agent = if (Test-Path $io) { "$((Get-Content $io -Raw | ConvertFrom-Json).integration)" } else { '' }
if (-not $agent -or -not (Get-Command $agent -ErrorAction SilentlyContinue)) { "code changed in ${span}: the repo's agent ('$agent') is not on this machine to judge the diff"; exit 1 }
$prompt = @"
Judge this one diff and nothing else. Does it change what the software does when it runs: its behaviour, output, data, interfaces, configuration that takes effect, or text a user would see? Changes to comments, documentation, formatting, names used only inside one function, or the message a test shows when it fails do not. A change to what a test does or checks counts.
Reply with one line of JSON and nothing else: {"reason": "<one short sentence>", "code": true or false}

$diff
"@
$env:NKDA_STEP = '1'
$out = $prompt | & $agent -p --output-format json --max-turns 1 --disallowedTools 'Bash,PowerShell,Edit,Write,Read,Glob,Grep,WebFetch,WebSearch,Agent' 2>$null
$verdict = $null
try { $res = ($out | ConvertFrom-Json).result; $m = [regex]::Match("$res", '\{[^{}]*"code"\s*:\s*(true|false)[^{}]*\}'); if ($m.Success) { $verdict = $m.Value | ConvertFrom-Json } } catch { }
if (-not $verdict) { "code changed in ${span}: no verdict could be reached, so it counts as code"; exit 1 }
& (Get-Module Workflow) { param($r, $a, $b, $g, $c, $why) $script:StoreRoot = $r; Set-StoredCodeVerdict $r $a $b $g $c $why } $full $From $To $cfg ([bool]$verdict.code) "$($verdict.reason)"
"$(if ($verdict.code) { 'code changed' } else { 'no code changed' }) in $span (a fresh review of the diff): $($verdict.reason)"
exit ([int][bool]$verdict.code)
