# The architecture workflow: each architecture request moves Requested > Impact > Drafting > Checking > In review >
# Integrating > Handed off, and each move is checked here. Kept in board state under "archs". The architecture docs are
# under docsRoot in workflow.json (docs/specs by default): lexicon, architecture, rules and seams at its top, and each
# system's architecture, rules and contracts. "architect": false turns it off.
#   arch.ps1 -Request -Item <id> -What "<what is needed>"                  any agent: a new request, printed with its number
#   arch.ps1 -Impact -Id <a> -Parts a,b -Code x,y                         every part the change touches, and the code using them
#   arch.ps1 -Drafted -Id <a> -Artifact <name>                            the proposal on the item's issue; moves it to Checking
#   arch.ps1 -Checked -Id <a>                                             reads .specify/reviews/arch-check-<a>.md
#   arch.ps1 -Approved -Id <a> -Words "<his words>"                       the operator's approval of that exact proposal
#   arch.ps1 -Integrated -Id <a>                                          after the architecture docs are committed
#   arch.ps1 -HandedOff -Id <a> -Told "WKR-1,WKR-2" -Items "12,13"        -Items none when no code is left behind the docs
#   arch.ps1 -Replaced -Id <old> -By <new>                                closes a request that a later one, handed off for the same item, takes the place of
#   arch.ps1 -Reviewed [-Item <id>]                                       in the worker's worktree: records the blind check at Done
#   arch.ps1 [-Item <id>]                                                 lists the requests and their states
param([switch]$Request, [switch]$Impact, [switch]$Drafted, [switch]$Checked, [switch]$Approved, [switch]$Integrated, [switch]$HandedOff, [switch]$Replaced, [string]$By,
      [switch]$Reviewed, [string]$Id, [string]$Item, [string]$What, [string[]]$Parts, [string[]]$Code, [string]$Artifact,
      [string]$Words, [string[]]$Told, [string[]]$Items, [string]$Root = '.')
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$cfg = Get-WorkflowConfig -Root $Root
if ($cfg.ContainsKey('architect') -and $cfg.architect -eq $false) { [Console]::Error.WriteLine('refused: this repo has no architect (architect is false in workflow.json)'); exit 1 }
$Item = "$Item".TrimStart('#')
function Split-List($v) { @($v | ForEach-Object { "$_" -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ }) }
function Stop-Refused([string]$Why) { [Console]::Error.WriteLine("refused: $Why"); exit 1 }
$docsRoot = if ($cfg.ContainsKey('docsRoot') -and $cfg.docsRoot) { "$($cfg.docsRoot)".Trim().Trim('/').Replace('\', '/') } elseif ($cfg.ContainsKey('specRoot') -and $cfg.specRoot) { "$($cfg.specRoot)".Trim().Trim('/').Replace('\', '/') } else { 'docs/specs' }
$read = { & (Get-Module Workflow) { param($r) $script:StoreRoot = $r; $s = Read-BoardState; if (-not $s.ContainsKey('archs')) { $s['archs'] = @{} }; $s } (Resolve-Path $Root).Path }
$write = { param($s) & (Get-Module Workflow) { param($r, $x) $script:StoreRoot = $r; Write-BoardState $x } (Resolve-Path $Root).Path $s }

# The gate (arch_gate.py) leaves a record of each report it wrote from the eight steps: for this move, this text and this
# commit. It is used once. Without it the report is not taken: it is an old one, or one written by hand.
function Assert-GateWrote([string]$File, [string]$Move, [string]$Commit = '', $Since = $null) {
    $proof = Join-Path $Root ".specify/manager/arch-gate/$([IO.Path]::GetFileNameWithoutExtension($File)).pass"
    $why = "$File was not written by the architecture gate for this move. In the architect's chat, run arch.ps1 by its full path, as a command of its own, so that the gate sees it"
    if (-not (Test-Path $proof)) { Stop-Refused $why }
    $p = Get-Content $proof -Raw | ConvertFrom-Json -AsHashtable
    Remove-Item $proof -Force
    $at = ([datetime]$p.at).ToUniversalTime()
    if ("$($p.move)" -ne $Move -or "$($p.hash)" -ne (Get-FileHash $File -Algorithm SHA256).Hash -or ($Commit -and "$($p.head)" -ne $Commit) -or ($Since -and $at -lt ([datetime]$Since).ToUniversalTime())) { Stop-Refused $why }
}

if ($Reviewed) {
    # The blind check at Done, run by the architect from the worker's worktree: keeps the file's hash and the commit.
    if (-not $Item) { $Item = "$((Get-Content (Join-Path $Root '.specify/items/current.json') -Raw | ConvertFrom-Json).number)" }
    $file = Join-Path $Root ".specify/reviews/arch-review-$Item.md"
    if (-not (Test-Path $file)) { Stop-Refused "no architecture review: the reviewer writes $file" }
    if (-not (@(Get-Content $file) | Where-Object { $_ -match '^\s*\**Open blockers:?\**:?\s*\d+\s*\.?\s*$' })) { Stop-Refused "the architecture review has no 'Open blockers: N' line, so it is not a review" }
    $head = "$(git -C $Root rev-parse HEAD 2>$null)".Trim()
    Assert-GateWrote $file 'reviewed' $head
    $hash = (Get-FileHash $file -Algorithm SHA256).Hash
    # With the rounds before it: from the second round on, a finding in code unchanged since the last round is a leftover.
    & (Get-Module Workflow) { param($r, $i, $h, $c, $b) $script:StoreRoot = $r; $s = Read-BoardState; $x = Get-ItemRecord $s $i; $old = $x['archReview']
        $new = @{ hash = $h; head = $c; at = (Get-Date).ToUniversalTime().ToString('o'); blocked = @($b) }
        $earlier = @(if ($old -and $old.ContainsKey('earlier')) { $old['earlier'] } elseif ($old -and $old['previous']) { $old['previous'] })
        if ($old -and "$($old['head'])" -ne $c -and $old.ContainsKey('blocked')) { $earlier += @{ head = $old['head']; blocked = @($old['blocked']) } }
        if ($earlier.Count) { $new['earlier'] = $earlier }
        $x['archReview'] = $new; Write-BoardState $s } (Resolve-Path $Root).Path $Item $hash $head @((Get-ReviewCount $file).marked)
    "architecture review of $($head.Substring(0, [Math]::Min(7, $head.Length))) recorded for #$Item"
    if ($why = Get-ReviewProblem $file $Root $Item) { Stop-Refused $why }
    'no open blockers'
    exit 0
}

$s = & $read
$a = if ($Id) { $s.archs["$Id"] } else { $null }
if (($Impact -or $Drafted -or $Checked -or $Approved -or $Integrated -or $HandedOff -or $Replaced) -and -not $a) { Stop-Refused "no architecture request $Id (arch.ps1 lists them)" }
function Assert-State([string]$Want) { if ("$($a.state)" -ne $Want) { Stop-Refused "architecture request $Id is in $($a.state), not $Want" } }
function Set-ArchState([string]$To, [string]$Why) {
    $a.state = $To; $a.moves = @(@($a.moves) + @{ to = $To; at = (Get-Date).ToUniversalTime().ToString('o'); why = $Why })
    $s.archs["$Id"] = $a; & $write $s; "architecture request $Id is now $To"
}
function Get-ArchDocs([string]$Since) {
    @(git -C $Root diff --name-only "$Since" HEAD -- $docsRoot 2>$null | Where-Object { Test-ArchitectureDoc $_ $docsRoot })
}
$review = Join-Path $Root ".specify/reviews/arch-check-$Id.md"

if ($Request) {
    if (-not $Item -or -not "$What".Trim()) { Stop-Refused 'a request names the item (-Item) and what is needed (-What)' }
    $n = 1 + (@($s.archs.Keys | ForEach-Object { [int]$_ }) | Measure-Object -Maximum).Maximum
    $Id = "$n"
    $a = @{ item = $Item; what = $What.Trim(); state = 'Requested'; moves = @() }
    Set-ArchState 'Requested' "requested for #$Item"
    exit 0
}
if ($Impact) {
    Assert-State 'Requested'
    $p = Split-List $Parts; $c = Split-List $Code
    if (-not $p.Count) { Stop-Refused 'list every part the change touches (-Parts): systems, modules, seams, interactions, data contracts, storage, authentication and access, ports, adapters, API routes, MCP tools, names' }
    if (-not $c.Count) { Stop-Refused 'list the code that uses them (-Code), or -Code none' }
    $a.parts = $p; $a.code = $c
    Set-ArchState 'Drafting' "impact: $($p.Count) parts"
    exit 0
}
if ($Drafted) {
    Assert-State 'Drafting'
    if (-not "$Artifact".Trim()) { Stop-Refused 'name the artifact on the item''s issue that holds the proposal (-Artifact)' }
    $a.artifact = $Artifact.Trim()
    Set-ArchState 'Checking' 'the proposal is drafted'
    exit 0
}
if ($Checked) {
    Assert-State 'Checking'
    if (-not (Test-Path $review)) { Stop-Refused "no check report: the independent reviewer writes $review" }
    Assert-GateWrote $review 'checked' -Since @($a.moves)[-1].at
    & pwsh -NoProfile -File (Join-Path $PSScriptRoot 'open-findings.ps1') -File $review
    if ($LASTEXITCODE -ne 0) { Set-ArchState 'Drafting' 'the check found contradictions, duplicates, leaks or gaps'; exit 1 }
    $a.checkHash = (Get-FileHash $review -Algorithm SHA256).Hash
    Set-ArchState 'In review' 'the check is clean'
    exit 0
}
if ($Approved) {
    Assert-State 'In review'
    if (-not "$Words".Trim()) { Stop-Refused "the operator's approval of this proposal, in his words (-Words)" }
    # A button or a bare yes counts only since this proposal went to In review: the same words may have answered an earlier one.
    $since = if (Test-IsFixedApprovalPhrase $Words) { @($a.moves)[-1].at } else { $null }
    if (-not (& (Get-Module Workflow) { param($r, $w, $t) Test-OperatorSaid $r $w -Since $t } (Resolve-Path $Root).Path $Words $since)) { Stop-Refused "'$Words' is not in anything the operator typed in this checkout's sessions in the last 3 days" }
    # The proposal's hash: its parts, the artifact that holds it, and the clean check of it.
    $text = (@($a.parts) + "artifact=$($a.artifact)" + "check=$($a.checkHash)") -join "`n"
    $hash = [BitConverter]::ToString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($text))).Replace('-', '')
    $a.approval = @{ words = $Words.Trim(); hash = $hash; at = (Get-Date).ToUniversalTime().ToString('o'); head = "$(git -C $Root rev-parse HEAD 2>$null)".Trim() }
    Set-ArchState 'Integrating' 'the operator approved this proposal'
    exit 0
}
if ($Integrated) {
    Assert-State 'Integrating'
    $since = "$($a.approval.head)"
    $changed = if ($since) { Get-ArchDocs $since } else { @() }
    if (-not $changed.Count) { Stop-Refused "no architecture doc under $docsRoot has been committed since the approval: integrate the proposal and commit it" }
    if (@(git -C $Root status --porcelain -- $docsRoot 2>$null).Count) { Stop-Refused "$docsRoot has changes not committed" }
    $at = $(if ($a.approval.at -is [datetime]) { $a.approval.at } else { [datetime]::Parse("$($a.approval.at)", [Globalization.CultureInfo]::InvariantCulture) }).ToUniversalTime()
    if (-not (Test-Path $review) -or (Get-Item $review).LastWriteTimeUtc -lt $at) { Stop-Refused "run the check again on the integrated docs: $review is older than the approval" }
    Assert-GateWrote $review 'integrated' -Since $a.approval.at
    & pwsh -NoProfile -File (Join-Path $PSScriptRoot 'open-findings.ps1') -File $review
    if ($LASTEXITCODE -ne 0) { Stop-Refused 'the check of the integrated docs has open findings' }
    # The docs read as if the change had always been there: none of them describes it as a change.
    $asChange = '(?i)\b(previously|formerly|used to|no longer|changed to|renamed (from|to)|was renamed|now (called|named|uses))\b'
    $told = @(foreach ($f in $changed) { $p = Join-Path $Root $f; if (Test-Path $p) { $m = Select-String -Path $p -Pattern $asChange | Select-Object -First 1; if ($m) { "${f}:$($m.LineNumber): $($m.Line.Trim())" } } })
    if ($told.Count) { Stop-Refused "a doc describes the change as a change; write it as if it had always been so:`n$($told -join "`n")" }
    Set-ArchState 'Handed off' 'integrated, checked and committed'
    $m = [regex]::Match((Get-Content $review -Raw), '(?ms)^## Leftovers\s*$(.*?)^Open findings:')
    if ($m.Success) { "faults only in the code, which do not hold the request. Show the operator this list once, to decide:`n$($m.Groups[1].Value.Trim())" }
    "now tell each worker whose item touches a changed part, raise an item for code that no longer meets the docs, and record it: arch.ps1 -HandedOff -Id $Id -Told <workers> -Items <items or none>"
    exit 0
}
if ($HandedOff) {
    Assert-State 'Handed off'
    $t = Split-List $Told; $i = Split-List $Items
    if (-not $t.Count) { Stop-Refused 'name each worker told (-Told), or -Told none' }
    if (-not $i.Count) { Stop-Refused 'name the item for each gap between the code and the docs (-Items), or -Items none' }
    $a.told = $t; $a.items = $i; $a.done = (Get-Date).ToUniversalTime().ToString('o'); $s.archs["$Id"] = $a; & $write $s
    "architecture request $Id handed off to $($t -join ', '); items for the code: $($i -join ', ')"
    exit 0
}
if ($Replaced) {
    # An earlier request whose place was taken by a later one: the later one's docs are in, so nothing is left to integrate.
    if ("$($a.state)" -in 'Handed off', 'Replaced') { Stop-Refused "architecture request $Id is in $($a.state): only an open request can be replaced" }
    $b = if ($By) { $s.archs["$By"] } else { $null }
    if (-not $b) { Stop-Refused 'name the request that takes its place (-By); arch.ps1 lists them' }
    if ("$($b.item)" -ne "$($a.item)") { Stop-Refused "architecture request $By is for #$($b.item), not #$($a.item)" }
    if ("$($b.state)" -ne 'Handed off') { Stop-Refused "architecture request $By is in $($b.state), not Handed off" }
    $utc = { param($v) $(if ($v -is [datetime]) { $v } else { [datetime]::Parse("$v", [Globalization.CultureInfo]::InvariantCulture) }).ToUniversalTime() }
    $raised = @($a.moves)[0]
    if (-not $raised -or -not $b.approval -or -not $b.approval.at -or (& $utc $b.approval.at) -le (& $utc $raised.at)) { Stop-Refused "architecture request $By was not approved after request $Id was raised, so it does not take its place" }
    $a.replacedBy = "$By"
    Set-ArchState 'Replaced' "replaced by architecture request $By"
    exit 0
}
foreach ($k in @($s.archs.Keys | Sort-Object { [int]$_ })) {
    $x = $s.archs[$k]
    if ($Item -and "$($x.item)" -ne $Item) { continue }
    $done = if ($x.ContainsKey('done') -and $x.done) { ' (told)' } elseif ($x.ContainsKey('replacedBy')) { " by $($x.replacedBy)" } else { '' }
    "architecture request $k for #$($x.item): $($x.state)$done - $($x.what)"
}
