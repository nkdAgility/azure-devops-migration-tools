# Runs one Spec Kit workflow with Spec Kit v1.4.8, with empty input piped in so a gate pauses instead of aborting.
# Each agent step runs non-interactively, so it can do only what is allowed here up front (approved by the operator):
# Spec Kit's own scripts, the read-only scripts the steps call, edits under specs/ and .specify/, and read-only gh and
# git. Scripts that move an item, record a verdict, open a pull request or merge are left out: only the workflow's shell
# steps run them.
#   pwsh .specify/extensions/engineering-checks/scripts/wf-run.ps1 <workflow> --input key=value ...
#   pwsh .specify/extensions/engineering-checks/scripts/wf-run.ps1 -Resume <run id> [--input key=value ...]
[CmdletBinding(PositionalBinding = $false)]
param([string]$Resume = '', [switch]$ListAllowed, [Parameter(ValueFromRemainingArguments)][string[]]$Rest)
$ErrorActionPreference = 'Stop'
$allowed = @(
    'PowerShell(.specify/scripts/powershell/check-prerequisites.ps1 *)'
    'PowerShell(.specify/scripts/powershell/check-prerequisites.ps1)'
    'PowerShell(.specify/scripts/powershell/create-new-feature.ps1 *)'
    'PowerShell(.specify/scripts/powershell/create-new-feature.ps1)'
    'PowerShell(.specify/scripts/powershell/resolve-template.ps1 *)'
    'PowerShell(.specify/scripts/powershell/resolve-template.ps1)'
    'PowerShell(.specify/scripts/powershell/setup-plan.ps1 *)'
    'PowerShell(.specify/scripts/powershell/setup-plan.ps1)'
    'PowerShell(.specify/scripts/powershell/setup-tasks.ps1 *)'
    'PowerShell(.specify/scripts/powershell/setup-tasks.ps1)'
    'PowerShell(.specify/extensions/engineering-checks/scripts/retro-transcript.ps1 *)'
    'PowerShell(.specify/extensions/engineering-checks/scripts/retro-transcript.ps1)'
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
                foreach ($p in @($fm['paths'] | ForEach-Object { "$_".Trim().TrimStart('/').Replace('\', '/') } | Where-Object { $_ -and $_ -notmatch '\.\.' })) { $allowed += "Edit($p)"; $allowed += "Write($p)" }
            }
        }
    }
} catch { [Console]::Error.WriteLine("wf-run: the item's paths could not be read ($_); agent steps may edit only specs/ and .specify/.") }
# -ListAllowed prints what agent steps may do, and runs nothing.
if ($ListAllowed) { $allowed; exit 0 }
$env:SPECKIT_INTEGRATION_CLAUDE_EXTRA_ARGS = '--allowedTools ' + (($allowed | ForEach-Object { '"' + $_ + '"' }) -join ' ')
# Marks every agent the run starts as a workflow step, so chat-only hooks leave it alone.
$env:NKDA_STEP = '1'
$spec = 'git+https://github.com/github/spec-kit.git@v1.4.8'
$sub = [string[]]@(if ($Resume) { 'resume'; $Resume } else { 'run' })
$all = [string[]]@($sub + @($Rest | Where-Object { $_ }))
'' | uvx --from $spec specify workflow $all
exit $LASTEXITCODE
