# The simple workflow's review policy: the reviewer's findings file for what is under review now has no open finding.
#   -Kind spec: .specify/reviews/<id>-spec-findings.md, bound to the spec's hash (specs/<id>-*/spec.md, else item.md)
#   -Kind diff: .specify/reviews/<id>-diff-findings.md, bound to the hash of 'git diff <base>...HEAD'
# The file holds "Hash: <sha256>" and "Open findings: 0". A file for another hash is stale: the review is run again.
param([Parameter(Mandatory)]$Id, [Parameter(Mandatory)][ValidateSet('spec', 'diff')][string]$Kind, [string]$Root = '.', [string]$Base = 'origin/main')
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$Id = "$Id".TrimStart('#')
$hash = if ($Kind -eq 'spec') {
    $folder = Get-ItemFolder $Root $Id
    $spec = if ($folder -and (Test-Path (Join-Path $folder 'spec.md'))) { Join-Path $folder 'spec.md' } else { Get-ItemRecordPath $Root $Id }
    if (-not (Test-Path $spec)) { "no spec for #$Id"; exit 1 }
    Get-TextHash $spec
} else {
    $diff = (@(git -C $Root diff "$Base...HEAD" 2>$null) -join "`n")
    if ($LASTEXITCODE -ne 0) { "cannot diff $Base...HEAD"; exit 1 }
    ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($diff)))).ToLowerInvariant()
}
$file = Join-Path $Root ".specify/reviews/$Id-$Kind-findings.md"
if (-not (Test-Path $file)) { "no findings file: $file (run the review for hash $hash)"; exit 1 }
$t = Get-Content $file -Raw
$h = [regex]::Match($t, '(?im)^Hash:\s*([0-9a-f]{64})\s*$')
if (-not $h.Success -or $h.Groups[1].Value.ToLowerInvariant() -ne $hash) { "the findings are for another version (want Hash: $hash): review again"; exit 1 }
$o = [regex]::Match($t, '(?im)^Open findings:\s*(\d+)\s*$')
if (-not $o.Success) { "no 'Open findings: <n>' line in $file"; exit 1 }
if ([int]$o.Groups[1].Value -ne 0) { "$($o.Groups[1].Value) open findings in $file"; exit 1 }
"findings for #$Id $Kind ($hash): none open"
exit 0
