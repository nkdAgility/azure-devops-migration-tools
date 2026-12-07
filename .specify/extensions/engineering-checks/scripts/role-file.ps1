# Which role file a wkr or manager session follows: wkr-simple.md / manager-simple.md when the repo's workflow.json
# selects the simple workflow ("workflow": "simple"), else wkr.md / manager.md.
#   pwsh .specify/extensions/engineering-checks/scripts/role-file.ps1 -Role wkr|manager
param([Parameter(Mandatory)][ValidateSet('wkr', 'manager')][string]$Role, [string]$Root = '.')
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
Get-RoleFile (Get-WorkflowConfig -Root $Root) $Role
exit 0
