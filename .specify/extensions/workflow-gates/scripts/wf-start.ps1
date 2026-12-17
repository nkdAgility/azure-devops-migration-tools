# First step of a Spec Kit workflow run: makes the item current for the scripts that read .specify/items/current.json
# (open-pr.ps1, merge.ps1), and checks the item is in the state the run starts from (-From: Approved, or Specifying to pick up
# a run that stopped there). The workflow's own next step moves it. -To (older workflows) still moves it here.
# -Wkr names who works the item when none is recorded (an engine-hosted run: the Approved to Refining policy needs one).
param([Parameter(Mandatory)]$Id, [string]$To, [string]$From, [string]$Root = '.', [string]$Wkr)
$ErrorActionPreference = 'Stop'
$Id = "$Id".TrimStart('#')
# A worktree that holds a finished item's leftovers is another item's old worktree: the run does not start in it.
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$lcfg = Get-WorkflowConfig -Root $Root
$left = @(Get-WorktreeLeftovers $Root $Id $lcfg (Get-BoardAdapter $lcfg $Root))
if ($left.Count) { Write-Error "this worktree holds another item's leftovers ($($left -join ', ')): it is that item's old worktree. Start #$Id's worker in a fresh worktree."; exit 1 }
$dir = Join-Path $Root '.specify/items'; New-Item -ItemType Directory -Force $dir | Out-Null
@{ number = [int]$Id } | ConvertTo-Json | Set-Content (Join-Path $dir 'current.json') -Encoding utf8
if ($Wkr) {
    Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
    & (Get-Module Workflow) { param($r, $i, $w) $script:StoreRoot = $r; if (-not (Get-StoredWkr $i)) { Set-StoredWkr $i $w } } (Resolve-Path $Root).Path $Id $Wkr
}
if ($From) {
    Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
    $cfg = Get-WorkflowConfig -Root $Root
    $state = "$((& (Get-BoardAdapter $cfg $Root).GetItem $Id).state)"
    if ($From -notin 'Approved', 'Specifying') { Write-Error "a run starts from Approved or Specifying, not $From"; exit 1 }
    if ($state -ne $From) { Write-Error "#$Id is in $state, not ${From}: start the run with from=$state if it is Approved or Specifying"; exit 1 }
    "#$Id is in ${From}: the run starts there"
}
if (-not $To) { exit 0 }
Push-Location $Root
try { & pwsh -NoProfile -File (Join-Path $PSScriptRoot 'advance.ps1') -Id $Id -To $To -Reason "started by the workflow run"; exit $LASTEXITCODE }
finally { Pop-Location }
