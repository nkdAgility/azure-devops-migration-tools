# What the operator has approved, from any session of the repo: each item's approvals, the designs and architecture
# proposals, and the rule changes, newest first, with the words recorded. Read before asking them to approve something. Changes nothing.
#   approvals.ps1 [-Item <id>] [-Find "<text>"] [-Root <path>]
param([string]$Item, [string]$Find, [string]$Root = '.')
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$s = & (Get-Module Workflow) { param($r) $script:StoreRoot = $r; Read-BoardState } (Resolve-Path $Root).Path
$utc = { param($v) if (-not $v) { [datetime]::MinValue } elseif ($v -is [datetime]) { $v.ToUniversalTime() } else { [datetime]::Parse("$v", [Globalization.CultureInfo]::InvariantCulture).ToUniversalTime() } }
$rows = @(
    foreach ($k in @($s.Keys)) {
        if ("$k" -match '^\d+$' -and $s[$k]['approvals']) { foreach ($n in @($s[$k]['approvals'].Keys)) { $a = $s[$k]['approvals'][$n]; if ($a) { @{ at = (& $utc $a['at']); item = "$k"; what = "$n$(if ($a['path']) { " ($($a['path']))" })"; words = "$($a['words'])" } } } }
    }
    foreach ($k in 'designs', 'archs') {
        if (-not $s[$k]) { continue }
        $kind = if ($k -eq 'designs') { 'design' } else { 'architecture' }
        foreach ($n in @($s[$k].Keys)) {
            $d = $s[$k][$n]
            foreach ($a in @($d['approval'], $d['settled'] | Where-Object { $_ })) { @{ at = (& $utc $a['at']); item = "$($d['item'])"; what = "$kind request ${n}, now $($d['state']): $($d['what'])"; words = "$($a['words'])" } }
        }
    }
    if ($s['changes']) { foreach ($n in @($s['changes'].Keys)) { $a = $s['changes'][$n]; @{ at = (& $utc $a['at']); item = ''; what = "rule change $n ($(@($a['files'].Keys) -join ', '))"; words = "$($a['words'])" } } }
)
if ($Item) { $rows = @($rows | Where-Object { $_.item -eq $Item.TrimStart('#') }) }
if ($Find) { $rows = @($rows | Where-Object { "$($_.what) $($_.words)".Contains($Find, [StringComparison]::OrdinalIgnoreCase) }) }
if (-not $rows.Count) { 'no recorded approval matches'; exit 0 }
$rows | Sort-Object { $_.at } -Descending | ForEach-Object { "$($_.at.ToString('yyyy-MM-dd HH:mm')) $(if ($_.item) { "#$($_.item) " })$($_.what) - '$($_.words)'" }
exit 0