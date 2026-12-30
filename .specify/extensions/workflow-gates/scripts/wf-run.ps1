# Runs one Spec Kit workflow with Spec Kit v1.5.1, with empty input piped in so a gate pauses instead of aborting.
# Each agent step runs non-interactively, so it can do only what is allowed here up front (approved by the operator):
# Spec Kit's own scripts, the read-only scripts the steps call, edits under specs/ and .specify/, and read-only gh and
# git. Scripts that move an item, record a verdict, open a pull request or merge are left out: only the workflow's shell
# steps run them.
#   pwsh .specify/extensions/workflow-gates/scripts/wf-run.ps1 <workflow> --input key=value ...
#   pwsh .specify/extensions/workflow-gates/scripts/wf-run.ps1 -Resume <run id> [--input key=value ...]
[CmdletBinding(PositionalBinding = $false)]
param([string]$Resume = '', [switch]$ListAllowed, [Parameter(ValueFromRemainingArguments)][string[]]$Rest)
$ErrorActionPreference = 'Stop'
$allowed = @(
    'PowerShell(*.specify/scripts/powershell/check-prerequisites.ps1*)'
    'PowerShell(*.specify/scripts/powershell/create-new-feature.ps1*)'
    'PowerShell(*.specify/scripts/powershell/resolve-template.ps1*)'
    'PowerShell(*.specify/scripts/powershell/setup-plan.ps1*)'
    'PowerShell(*.specify/scripts/powershell/setup-tasks.ps1*)'
    'PowerShell(*.specify/extensions/workflow-gates/scripts/retro-transcript.ps1*)'
    'PowerShell(*.specify/extensions/workflow-gates/scripts/docs-check.ps1*)'
    'Read'
    'Glob'
    'Grep'
    'Edit(specs/**)'
    'Edit(.specify/**)'
    'PowerShell(gh issue view *)'
    'PowerShell(gh issue artifact list *)'
    'PowerShell(gh issue artifact view *)'
    'PowerShell(gh pr view *)'
    'PowerShell(git diff *)'
    'PowerShell(git log *)'
    'PowerShell(git status *)'
    'PowerShell(git status)'
    'PowerShell(dotnet build *)'
    'PowerShell(dotnet build)'
    'PowerShell(dotnet test *)'
    'PowerShell(dotnet test)'
)
# The current item's approved paths (the "paths:" its record's front matter lists, agreed at the WP gate) may be edited
# too, and nothing else (the operator, 2026-12-09). Read again on every start and resume, so a run that wrote them while
# refining gets them on its next resume. An item with no paths gets no more than the list above.
try {
    Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
    if (Test-Path .specify/items/current.json) {
        $cid = (Get-Content .specify/items/current.json -Raw | ConvertFrom-Json).number
        $rec = Get-ItemRecordPath '.' $cid
        if ($rec -and (Test-Path $rec)) {
            $fm = Get-FrontMatter ((Get-Content $rec -Raw) -replace "`r`n", "`n")
            if ($fm -and $fm.Contains('paths')) {
                foreach ($p in @($fm['paths'] | ForEach-Object { "$_".Trim().TrimStart('/').Replace('\', '/') } | Where-Object { $_ -and $_ -notmatch '\.\.' })) { $allowed += "Edit($p)" }
            }
        }
    }
} catch { [Console]::Error.WriteLine("wf-run: the item's paths could not be read ($_); agent steps may edit only specs/ and .specify/.") }
# The repo's own build and test commands (.specify/memory/done-checks.json) and its e2e runners (buildCommands in
# workflow.json) may be run too, so a fix step can build and test its change (the operator, 2026-12-10). Each command
# is allowed by its program and first word ("dotnet build *"); environment assignments in it are left out.
try {
    if (Test-Path .specify/memory/done-checks.json) {
        $dc = Get-Content .specify/memory/done-checks.json -Raw | ConvertFrom-Json
        foreach ($k in 'build', 'test') {
            foreach ($seg in @("$($dc.$k)" -split ';' | ForEach-Object { $_.Trim() } | Where-Object { $_ -and $_ -notmatch '^\$env:' })) {
                $ws = @($seg -split '\s+')
                # A pwsh command is allowed only for its own script ("pwsh -NoProfile -File ./Build.ps1 *"), never for any
                # pwsh call: its words run up to and including the script, the first word after pwsh not starting with "-".
                $w = if ($ws[0] -match '^(pwsh|powershell)(\.exe)?$') {
                    $i = 1; while ($i -lt $ws.Count -and $ws[$i] -like '-*') { $i++ }
                    if ($i -lt $ws.Count) { @($ws[0..$i]) } else { @() }
                } else { @($ws | Select-Object -First 2) }
                if ($w.Count) { $allowed += "PowerShell($($w -join ' ') *)"; $allowed += "PowerShell($($w -join ' '))" }
            }
        }
    }
    if (Test-Path .specify/memory/workflow.json) {
        $wj = Get-Content .specify/memory/workflow.json -Raw | ConvertFrom-Json
        foreach ($bc in @($wj.buildCommands | Where-Object { $_ })) {
            $name = ("$bc" -replace '\\b', '' -replace '\\', '').Trim()
            if ($name -match '^[\w.\-]+$') { $allowed += "PowerShell(*$name*)" }
        }
    }
} catch { [Console]::Error.WriteLine("wf-run: the repo's build and test commands could not be read ($_); agent steps may not run them.") }
$allowed = @($allowed | Select-Object -Unique)
# -ListAllowed prints what agent steps may do, and runs nothing.
if ($ListAllowed) { $allowed; exit 0 }
# A resume past a gate runs the guard's own approval check for that gate (#235): it goes on only once board state holds
# the operator's approval with his words, so resuming here and `specify workflow resume` pass or are refused alike.
if ($Resume) {
    Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
    foreach ($f in Update-RunOldPaths '.' $Resume) { [Console]::Error.WriteLine("wf-run: repointed old extension paths in $f") }
    $gate = Get-RunGate '.' $Resume
    if ($gate) {
        $gid = if (Test-Path .specify/items/current.json) { (Get-Content .specify/items/current.json -Raw | ConvertFrom-Json).number } else { $null }
        if (-not $gid -or -not (Test-GateApproved (Get-Location).Path $gid $gate.approval)) {
            $how = if ($gate.approval -eq 'WP') { "record-approval.ps1 -Id $gid -Name WP -Words ""<his words>""" } else { 'spec-agreed.ps1 -Words "<his words>"' }
            [Console]::Error.WriteLine("wf-run: run $Resume is paused at $($gate.step), and the operator's $($gate.approval) approval of #$gid is not recorded: record his words with $how, then resume.")
            exit 1
        }
    }
}
# A .ps1 run directly always needs approval, whatever the allow list says, so steps run scripts through pwsh -File (#354).
$scriptRule = 'Run every .ps1 script as pwsh -NoProfile -File <script> <arguments>, never directly (.specify/...ps1, & ..., .\...). Make that call a command on its own, with nothing else in it: no ;, no if, no pipe. If the build or tests are refused here, carry on and finish your step. The workflow runs them next and sends any failures back.'
$env:SPECKIT_INTEGRATION_CLAUDE_EXTRA_ARGS = '--allowedTools ' + (($allowed | ForEach-Object { '"' + $_ + '"' }) -join ' ') + " --append-system-prompt '$scriptRule'"
# Marks every agent the run starts as a workflow step, so chat-only hooks leave it alone.
$env:NKDA_STEP = '1'
$spec = 'git+https://github.com/github/spec-kit.git@v1.5.1'
$sub = [string[]]@(if ($Resume) { 'resume'; $Resume } else { 'run' })
$all = [string[]]@($sub + @($Rest | Where-Object { $_ }))
'' | uvx --from $spec specify workflow $all
exit $LASTEXITCODE
