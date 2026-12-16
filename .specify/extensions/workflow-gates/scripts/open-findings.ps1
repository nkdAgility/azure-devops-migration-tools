# Fails the step if a review file reports open findings.
param([Parameter(Mandatory)][string]$File)
if (-not (Test-Path $File)) { Write-Error "$File was not written."; exit 1 }
# The count is the last 'Open findings: N' line. A reviewer may add a closing sentence after it, but never a finding:
# a list item after the count means the count does not cover every finding.
$lines = @(Get-Content $File)
$at = -1; for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i] -match '^\s*\**Open findings:?\**:?\s*\d+\s*\.?\s*$') { $at = $i } }
if ($at -lt 0) { Write-Error "$File has no 'Open findings: N' line."; exit 1 }
# A blind review's closing 'Read:' section lists what it read, not findings: its list items are not counted.
$after = @($lines | Select-Object -Skip ($at + 1))
$ri = -1; for ($i = 0; $i -lt $after.Count; $i++) { if ($after[$i] -match '^\s*(#+\s*)?\**Read:?\**:?\s*$|^\s*\**Read:\**\s') { $ri = $i; break } }
if ($ri -ge 0) { $after = @($after | Select-Object -First $ri) }
if (@($after | Where-Object { $_ -match '^\s*([-*+]|\d+\.)\s+\S' }).Count) { Write-Error "$File lists a finding after its 'Open findings: N' line; the count must come after every finding."; exit 1 }
$m = [regex]::Match($lines[$at], 'Open findings:?\**:?\s*(\d+)')
$n = [int]$m.Groups[1].Value
if ($n -gt 0) { Write-Error "$File has $n open findings."; exit 1 }
"no open findings in $File"
exit 0