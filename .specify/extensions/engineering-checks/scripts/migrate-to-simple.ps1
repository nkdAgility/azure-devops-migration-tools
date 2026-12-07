# Moves a repo's open items and board state onto the simple workflow (drafts/simple-policies.md, migration table).
# Dry run by default: prints each item's move and the approvals it carries. -Apply sets the states (no policy is
# checked: this is the migration, not a move) and writes the carried approvals into board state.
# Run it before the repo's workflow.json selects "workflow": "simple", while its board still has the old states.
#   pwsh .specify/extensions/engineering-checks/scripts/migrate-to-simple.ps1 [-Root .] [-Apply]
param([string]$Root = '.', [switch]$Apply)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$cfg = Get-WorkflowConfig -Root $Root
$ad = Get-BoardAdapter $cfg $Root
$full = (Resolve-Path $Root).Path
$plan = @(foreach ($it in @(& $ad.GetItems)) {
    if (Test-IsFinished $cfg "$($it.state)") { continue }
    $bs = & (Get-Module Workflow) { param($r) $script:StoreRoot = $r; Read-BoardState } $full
    $k = "$($it.id)"
    $ap = if ($bs.ContainsKey($k) -and $bs[$k]['approvals']) { [hashtable]$bs[$k]['approvals'] } else { @{} }
    $folder = Get-ItemFolder $full $it.id
    $hasSpec = $ap.ContainsKey('Spec') -or ($folder -and (Test-Path (Join-Path $folder 'spec.md')))
    $merged = "$($it.state)" -eq 'Validating' -and ((try { & $ad.GetPrState $it } catch { '' }) -eq 'MERGED')
    Get-SimpleMigration $it $ap $hasSpec $merged
})
if (-not $plan.Count) { 'nothing to migrate'; exit 0 }
foreach ($p in $plan) {
    $c = if ($p.carry.Count) { " (carries $(@($p.carry.Keys | ForEach-Object { "$_ approval" }) -join ', '))" } else { '' }
    "#$($p.id): $($p.from) -> $($p.to)$c"
}
if (-not $Apply) { 'dry run: nothing changed (add -Apply)'; exit 0 }
# The new states are written through the simple workflow's own board mapping (Accepting has a status there).
$sad = Get-BoardAdapter (Get-SimpleConfig $cfg) $Root
foreach ($p in $plan) {
    $it = & $ad.GetItem $p.id
    if ($p.to -ne $p.from) { & $sad.SetState $it $p.to }
    & (Get-Module Workflow) {
        param($r, $pl)
        $script:StoreRoot = $r
        $s = Read-BoardState; $rec = Get-ItemRecord $s $pl.id
        if ($pl.carry.Count) { if (-not $rec['approvals']) { $rec['approvals'] = @{} }; foreach ($n in $pl.carry.Keys) { $rec['approvals'][$n] = $pl.carry[$n] } }
        if ($pl.to -ne $pl.from) { $rec.moves = @(@($rec.moves) + @([ordered]@{ from = $pl.from; to = $pl.to; shift = 'Migrated'; at = (Get-Date).ToUniversalTime().ToString('o'); reason = 'simple workflow migration' })) }
        Write-BoardState $s
    } $full $p
}
"migrated $($plan.Count) item(s)"
exit 0
