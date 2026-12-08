# Runs one Spec Kit workflow with Spec Kit v1.4.8, with empty input piped in so a gate pauses instead of aborting.
# Each agent step runs non-interactively, so it can do only what is allowed here up front (approved by the operator):
# Spec Kit's own scripts, the read-only scripts the steps call, edits under specs/ and .specify/, and read-only gh and
# git. Scripts that move an item, record a verdict, open a pull request or merge are left out: only the workflow's shell
# steps run them.
#   pwsh .specify/extensions/engineering-checks/scripts/wf-run.ps1 <workflow> --input key=value ...
#   pwsh .specify/extensions/engineering-checks/scripts/wf-run.ps1 -Resume <run id> [--input key=value ...]
[CmdletBinding(PositionalBinding = $false)]
param([string]$Resume = '', [Parameter(ValueFromRemainingArguments)][string[]]$Rest)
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
$env:SPECKIT_INTEGRATION_CLAUDE_EXTRA_ARGS = '--allowedTools ' + (($allowed | ForEach-Object { '"' + $_ + '"' }) -join ' ')
# Marks every agent the run starts as a workflow step, so chat-only hooks leave it alone.
$env:NKDA_STEP = '1'
$spec = 'git+https://github.com/github/spec-kit.git@v1.4.8'
$sub = [string[]]@(if ($Resume) { 'resume'; $Resume } else { 'run' })
$all = [string[]]@($sub + @($Rest | Where-Object { $_ }))
'' | uvx --from $spec specify workflow $all
exit $LASTEXITCODE
