# Puts the item's bug assessment where the stock bug commands read it, before speckit.bug.fix or speckit.bug.test runs.
# bug-to-item.ps1 moves the assessment into the item's folder (specs/<issue>-<name>/assessment.md); the stock commands
# read .specify/bugs/<slug>/assessment.md, so a working copy goes there. The copy is local and never committed.
# Each clarification marker is replaced: the approved spec (the item's record) settles it.
# A report from an earlier round (fix.md, test.md) is kept under a numbered name, since the stock commands refuse to
# overwrite one in a run with no one to ask.
#   pwsh .specify/extensions/engineering-checks/scripts/bug-workspace.ps1 -Id <issue> -For fix|test
param([Parameter(Mandatory)]$Id, [Parameter(Mandatory)][ValidateSet('fix', 'test')][string]$For, [string]$Root = '.')
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$Id = "$Id".TrimStart('#')
$folder = Get-ItemFolder $Root $Id
if (-not $folder) { $rec = Get-ItemRecordPath $Root $Id; if ($rec) { $folder = Split-Path $rec } }
$src = if ($folder) { Join-Path $folder 'assessment.md' } else { $null }
if (-not $src -or -not (Test-Path $src)) { Write-Error "#$Id has no assessment in its item folder ($src); run bug-to-item.ps1 first."; exit 1 }
$dir = Join-Path $Root ".specify/bugs/bug-$Id"
New-Item -ItemType Directory -Force $dir | Out-Null
$rel = [IO.Path]::GetRelativePath((Resolve-Path $Root).Path, (Resolve-Path $folder).Path).Replace('\', '/')
$t = (Get-Content $src -Raw) -replace '\[NEEDS CLARIFICATION:\s*([^\]]+)\]', "(settled in the approved spec, $rel/item.md)"
Set-Content (Join-Path $dir 'assessment.md') $t -Encoding utf8 -NoNewline
$reports = if ($For -eq 'fix') { @('fix.md', 'test.md') } else { @('test.md') }
foreach ($r in $reports) {
    $p = Join-Path $dir $r
    if (Test-Path $p) {
        $n = 1; while (Test-Path (Join-Path $dir ("$([IO.Path]::GetFileNameWithoutExtension($r))-$n.md"))) { $n++ }
        Move-Item $p (Join-Path $dir "$([IO.Path]::GetFileNameWithoutExtension($r))-$n.md")
    }
}
"#${Id}: assessment ready for speckit.bug.$For in .specify/bugs/bug-$Id/"
exit 0
