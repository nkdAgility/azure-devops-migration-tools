# Turn-start hook (#37): in a worker's checkout (.specify/items/current.json), runs next.ps1 at the start of every turn
# and adds the one next step it prints to the turn, so the worker never has to remember to run it.
# Reads the hook payload on stdin (its cwd is the checkout). Prints the step on stdout and always exits 0: a slow or
# failed read never blocks the turn, it only says next.ps1 did not answer.
$ErrorActionPreference = 'Stop'
# A workflow step (started by wf-run.ps1) is not the worker: it runs only its own step (#277).
if ($env:NKDA_STEP) { exit 0 }
$payload = try { [Console]::In.ReadToEnd() } catch { '' }
$call = try { $payload | ConvertFrom-Json } catch { $null }
$root = if ($call -and $call.cwd) { "$($call.cwd)" } else { '.' }
if (-not (Test-Path (Join-Path $root '.specify/items/current.json'))) { exit 0 }
# next.ps1 runs in a child given 20 s, so a slow board call cannot hold the turn past the hook's timeout.
$psi = [Diagnostics.ProcessStartInfo]::new((Get-Process -Id $PID).Path)
foreach ($a in '-NoProfile', '-File', (Join-Path $PSScriptRoot 'next.ps1'), '-Root', $root) { $psi.ArgumentList.Add($a) }
$psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.UseShellExecute = $false
$p = [Diagnostics.Process]::Start($psi)
$outTask = $p.StandardOutput.ReadToEndAsync(); $errTask = $p.StandardError.ReadToEndAsync()
if (-not $p.WaitForExit(20000)) { try { $p.Kill($true) } catch { }; 'next.ps1 (turn start): no answer within 20 s; run it yourself before anything else.'; exit 0 }
$p.WaitForExit()
$out = "$($outTask.Result)".Trim(); $err = "$($errTask.Result)".Trim()
if ($p.ExitCode -eq 0 -and $out) { "next.ps1 (turn start): $out" }
else { "next.ps1 (turn start) failed: $(if ($err) { $err } else { $out }); run it yourself before anything else." }
exit 0
