# Writes what a Spec Kit gate shows the operator, and records its hash before the gate, so wf-record.ps1 can refuse a
# verdict on anything that changed after he saw it. The file is .specify/gates/<id>-<what>.md.
#   -What wp     : the item record as written, for the operator's WP approval
#   -What spec   : the item record as specified (cause, fix, e2e scenarios), for the operator's spec approval; it is
#                  also recorded as the presented spec (present-spec.ps1), so spec-agreed.ps1 binds his approval to it
#   -What names  : the permanent names the fix adds, from the item record
#   -What result : the merged pull request, the outcome line and the item's cause and fix
param([Parameter(Mandatory)]$Id, [Parameter(Mandatory)][ValidateSet('wp', 'spec', 'names', 'result')][string]$What, [string]$Root = '.', [string]$PullRequest)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$Id = "$Id".TrimStart('#')
$rec = Get-ItemRecordPath $Root $Id
$text = if ($rec -and (Test-Path $rec)) { (Get-Content $rec -Raw) -replace "`r`n", "`n" } else { '' }
$body = switch ($What) {
    'wp' { if (-not $text) { Write-Error "#$Id has no item record to present."; exit 1 }; "# #$Id work package, as written

$text" }
    'spec' { if (-not $text) { Write-Error "#$Id has no item record to present."; exit 1 }; "# #$Id spec, as presented

$text" }
    'names' { "# #$Id adds permanent names`n`n$(([string](Get-Section $text 'Permanent names')).Trim())`n" }
    'result' {
        $pr = if ($PullRequest) { $PullRequest } else { try { $nwo = gh repo view --json nameWithOwner --jq .nameWithOwner 2>$null; if ($LASTEXITCODE -eq 0 -and $nwo) { gh pr list -R $nwo --state merged --head "topic/$Id-" --json number,title,url,headRefName --jq "[.[] | select(.headRefName | startswith(\"topic/$Id-\"))][0] | \"#\(.number) \(.title) \(.url)\"" 2>$null } } catch { $null } }
        if (-not $pr) { Write-Error "#$Id has no merged pull request on a topic/$Id-* branch; the result cannot be presented."; exit 1 }
        "# #$Id result`n`nPull request: $pr`n`n## Cause`n`n$(([regex]::Match($text, '(?m)^Cause:[ \t]*(.*)$')).Groups[1].Value)`n`n## Fix`n`n$(([regex]::Match($text, '(?m)^Fix:[ \t]*(.*)$')).Groups[1].Value)`n`n## Outcome`n`n$(([string](Get-Section $text 'Outcome')).Trim())`n"
    }
}
$dir = Join-Path $Root '.specify/gates'; New-Item -ItemType Directory -Force $dir | Out-Null
$file = Join-Path $dir "$Id-$What.md"
Set-Content $file $body -Encoding utf8 -NoNewline
$hash = Get-TextHash $file
$recHash = if ($rec -and (Test-Path $rec)) { Get-TextHash $rec } else { $null }
Set-StoredGate $Root $Id $What @{ path = ".specify/gates/$Id-$What.md"; sha256 = $hash; record = $(if ($rec) { [IO.Path]::GetRelativePath((Resolve-Path $Root), $rec).Replace('\', '/') }); recordSha256 = $recHash; presentedAt = (Get-Date).ToUniversalTime().ToString('o'); verdict = $null }
if ($What -eq 'spec') { & pwsh -NoProfile -File (Join-Path $PSScriptRoot 'present-spec.ps1') -Path $rec -Id $Id; if ($LASTEXITCODE -ne 0) { exit 1 } }
"#$Id`: $What presented, sha256 $hash"
exit 0
