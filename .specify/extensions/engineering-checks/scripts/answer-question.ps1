# Closes one of the item's questions with the operator's answer, given in a session of this checkout (#279). The
# operator answers in chat, never on the issue: the worker quotes his words exactly, and they are checked against
# what he typed (Test-OperatorSaid) before the question's line is closed with them. Words he did not type close nothing.
# A question already marked answered in other wording (an older record) is rewritten the same way. -Days looks further back
# than the default 3 days for an answer he gave earlier (at most 30).
#   pwsh .specify/extensions/engineering-checks/scripts/answer-question.ps1 -Q Q-3 -Words "<his words>" [-Id <n>] [-Days 14]
param([Parameter(Mandatory)][string]$Q, [Parameter(Mandatory)][string]$Words, [int]$Id, [string]$Root = '.', [ValidateRange(1, 30)][int]$Days = 3)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
if (-not $Id) { $Id = (Get-Content (Join-Path $Root '.specify/items/current.json') -Raw | ConvertFrom-Json).number }
$rec = Get-ItemRecordPath $Root $Id
if (-not $rec -or -not (Test-Path $rec)) { Write-Error "#$Id has no item record."; exit 1 }
$words = $Words.Trim()
if ($words.Length -lt 2) { Write-Error "No answer given: quote the operator's words exactly."; exit 1 }
$said = Test-OperatorSaid $Root $words -Days $Days
if ($null -eq $said) { Write-Error "no session transcript of this checkout was found, so the operator's words cannot be checked; nothing was recorded."; exit 1 }
if (-not $said) { Write-Error "'$words' is not in anything the operator typed in this checkout's sessions in the last $Days days; quote his words exactly. Nothing was recorded."; exit 1 }
$text = (Get-Content $rec -Raw) -replace "`r`n", "`n"
$qid = [regex]::Escape($Q.Trim())
$m = [regex]::Match($text, "(?im)^(\s*-\s*$qid\b.*?)(?:\bopen|\banswered\b.*)\s*$")
if (-not $m.Success) { Write-Error "$Q is not a question on #$Id's record (a '- $Q ... open' or '... answered ...' line)."; exit 1 }
$quoted = $words -replace '"', "'"
$line = "$($m.Groups[1].Value.TrimEnd()) answered: `"$quoted`" (operator in session, $((Get-Date).ToUniversalTime().ToString('yyyy-MM-dd')))"
$text = $text.Substring(0, $m.Index) + $line + $text.Substring($m.Index + $m.Length)
Set-Content $rec $text -Encoding utf8 -NoNewline
"#${Id}: $Q answered by the operator in session"
exit 0
