# Writes what a Spec Kit gate shows the operator, and records its hash before the gate, so wf-record.ps1 can refuse a
# verdict on anything that changed after he saw it. The file is .specify/gates/<id>-<what>.md.
#   -What names  : the permanent names the fix adds, from the item record
#   -What result : the merged pull request, the outcome line and the item's cause and fix
param([Parameter(Mandatory)]$Id, [Parameter(Mandatory)][ValidateSet('names', 'result')][string]$What, [string]$Root = '.')
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$Id = "$Id".TrimStart('#')
$rec = Get-ItemRecordPath $Root $Id
$text = if ($rec -and (Test-Path $rec)) { (Get-Content $rec -Raw) -replace "`r`n", "`n" } else { '' }
$body = switch ($What) {
    'names' { "# #$Id adds permanent names`n`n$((Get-Section $text 'Permanent names').Trim())`n" }
    'result' {
        $pr = (& gh pr list -R (gh repo view --json nameWithOwner --jq .nameWithOwner) --state merged --search "$Id in:title" --json number,title,url --jq '.[0] | "#\(.number) \(.title) \(.url)"' 2>$null)
        "# #$Id result`n`nPull request: $pr`n`n## Cause`n`n$(([regex]::Match($text, '(?m)^Cause:[ \t]*(.*)$')).Groups[1].Value)`n`n## Fix`n`n$(([regex]::Match($text, '(?m)^Fix:[ \t]*(.*)$')).Groups[1].Value)`n`n## Outcome`n`n$((Get-Section $text 'Outcome').Trim())`n"
    }
}
$dir = Join-Path $Root '.specify/gates'; New-Item -ItemType Directory -Force $dir | Out-Null
$file = Join-Path $dir "$Id-$What.md"
Set-Content $file $body -Encoding utf8 -NoNewline
$hash = Get-TextHash $file
Set-StoredGate $Root $Id $What @{ path = ".specify/gates/$Id-$What.md"; sha256 = $hash; presentedAt = (Get-Date).ToUniversalTime().ToString('o'); verdict = $null }
"#$Id`: $What presented, sha256 $hash"
exit 0
