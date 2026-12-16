# Fails a workflow run when a Spec Kit step left no real output (#138): Spec Kit marks a command step completed
# whatever the agent did, so a refused or empty step would otherwise pass on to the next one.
#   pwsh -NoProfile -File .specify/extensions/workflow-gates/scripts/step-output.ps1 -Expect plan.md
# Exits 1 when the current feature's file is missing, empty, or still the template it was made from.
param([Parameter(Mandatory)][ValidateSet('spec.md', 'plan.md', 'tasks.md')][string]$Expect, [string]$Root = '.')
$ErrorActionPreference = 'Stop'
$fj = Join-Path $Root '.specify/feature.json'
if (-not (Test-Path $fj)) { [Console]::Error.WriteLine("step-output: no .specify/feature.json, so the step that should write $Expect made no feature."); exit 1 }
$dir = "$((Get-Content $fj -Raw | ConvertFrom-Json).feature_directory)"
if (-not $dir) { [Console]::Error.WriteLine("step-output: .specify/feature.json names no feature_directory."); exit 1 }
$file = Join-Path (Join-Path $Root $dir) $Expect
if (-not (Test-Path $file)) { [Console]::Error.WriteLine("step-output: $dir/$Expect was not written: the step before this one did not complete its work."); exit 1 }
$text = (Get-Content $file -Raw) -replace "`r`n", "`n"
if (-not $text.Trim()) { [Console]::Error.WriteLine("step-output: $dir/$Expect is empty."); exit 1 }
$tpl = Join-Path $Root ".specify/templates/$($Expect -replace '\.md$', '-template.md')"
if ((Test-Path $tpl) -and ((Get-Content $tpl -Raw) -replace "`r`n", "`n").Trim() -eq $text.Trim()) {
    [Console]::Error.WriteLine("step-output: $dir/$Expect is still the template, unchanged: the step did not write it."); exit 1
}
"$dir/$Expect written"
