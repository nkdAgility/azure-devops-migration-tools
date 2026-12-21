# Runs Spec Kit's setup script for a step before its agent starts (#138): a step agent cannot start a nested pwsh, so
# the workflow runs the script here and saves its JSON output to .specify/step-setup.json for the agent to read.
#   specify    create-new-feature.ps1 -Json <the feature description>   (writes feature.json, the folder, the spec template)
#   plan       setup-plan.ps1 -Json
#   tasks      check-prerequisites.ps1 -Json
#   implement  check-prerequisites.ps1 -Json -RequireTasks -IncludeTasks
param([Parameter(Mandatory)][ValidateSet('specify', 'plan', 'tasks', 'implement')][string]$Step, [string]$Text = '', [string]$Scripts = '.specify/scripts/powershell')
$ErrorActionPreference = 'Stop'
$call = switch ($Step) {
    'specify'   { @{ file = 'create-new-feature.ps1'; args = @('-Json') + @(if ("$Text".Trim()) { "$Text".Trim() }) } }
    'plan'      { @{ file = 'setup-plan.ps1'; args = @('-Json') } }
    'tasks'     { @{ file = 'check-prerequisites.ps1'; args = @('-Json') } }
    'implement' { @{ file = 'check-prerequisites.ps1'; args = @('-Json', '-RequireTasks', '-IncludeTasks') } }
}
$script = Join-Path $Scripts $call.file
if (-not (Test-Path $script)) { Write-Error "step-setup: $script is missing: Spec Kit's scripts are not installed here (specify init --script ps)."; exit 1 }
$out = & pwsh -NoProfile -File $script @($call.args) 2>&1
if ($LASTEXITCODE -ne 0) { Write-Error "step-setup: $($call.file) failed for the $Step step: $(($out | ForEach-Object { "$_" }) -join ' ')"; exit 1 }
# The JSON is the line that parses as an object; anything else the script prints is left out.
$json = @($out | ForEach-Object { "$_".Trim() } | Where-Object { $_ -like '{*' -and $(try { $null = $_ | ConvertFrom-Json; $true } catch { $false }) }) | Select-Object -Last 1
if (-not $json) { Write-Error "step-setup: $($call.file) printed no JSON for the $Step step: $(($out | ForEach-Object { "$_" }) -join ' ')"; exit 1 }
New-Item -ItemType Directory -Force .specify | Out-Null
[IO.File]::WriteAllText((Join-Path (Get-Location) '.specify/step-setup.json'), $json + "`n")
# Before implement, what is already changed is recorded (.specify/step-baseline.json: HEAD and each changed file's
# hash), so wf-check -Check changed counts only what the step itself changes.
if ($Step -eq 'implement') {
    $files = [ordered]@{}
    foreach ($f in @(@(git diff --name-only HEAD 2>$null) + @(git ls-files --others --exclude-standard 2>$null) | Where-Object { $_ } | Sort-Object -Unique)) {
        $files[$f] = if (Test-Path -LiteralPath $f -PathType Leaf) { "$(git hash-object -- $f 2>$null)".Trim() } else { 'deleted' }
    }
    $base = [ordered]@{ head = "$(git rev-parse HEAD 2>$null)".Trim(); files = $files }
    [IO.File]::WriteAllText((Join-Path (Get-Location) '.specify/step-baseline.json'), ($base | ConvertTo-Json -Depth 4) + "`n")
}
"step-setup: $Step setup saved to .specify/step-setup.json"
exit 0
