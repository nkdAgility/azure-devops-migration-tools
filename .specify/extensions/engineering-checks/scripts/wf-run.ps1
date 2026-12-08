# Runs one Spec Kit workflow with Spec Kit v1.4.8, with empty input piped in so a gate pauses instead of aborting. Each
# headless agent step may edit files in the checkout, and still has no shell (#270, #271: an untrusted workspace ignores
# the repo's own permissions, so the agent was refused even its own review file).
#   pwsh .specify/extensions/engineering-checks/scripts/wf-run.ps1 <workflow> --input key=value ...
#   pwsh .specify/extensions/engineering-checks/scripts/wf-run.ps1 -Resume <run id> [--input key=value ...]
[CmdletBinding(PositionalBinding = $false)]
param([string]$Resume = '', [Parameter(ValueFromRemainingArguments)][string[]]$Rest)
$ErrorActionPreference = 'Stop'
$env:SPECKIT_INTEGRATION_CLAUDE_EXTRA_ARGS = '--permission-mode acceptEdits'
$spec = 'git+https://github.com/github/spec-kit.git@v1.4.8'
$sub = [string[]]@(if ($Resume) { 'resume'; $Resume } else { 'run' })
$all = [string[]]@($sub + @($Rest | Where-Object { $_ }))
'' | uvx --from $spec specify workflow $all
exit $LASTEXITCODE
