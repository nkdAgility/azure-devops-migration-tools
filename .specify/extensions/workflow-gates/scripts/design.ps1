# The design workflow: each design request moves Requested > Impact > Drawing > Checking > In review > Integrating >
# Handed off, and each move is checked here. Kept in board state under "designs". The repo names its design folder and
# page list in workflow.json (designCanvas, docs/design-canvas by default; designPages). "designer": false turns it off.
#   design.ps1 -Request -Item <id> -What "<what is asked>"                  any agent: a new request, printed with its number
#   design.ps1 -Impact -Id <d> -Pages a,b -Boards x,y [-PageChange "<what>" -Words "<his words>"]
#   design.ps1 -Drawn -Id <d> -Board <name> -Artifact <name>                one per board; the last moves it to Checking
#   design.ps1 -Checked -Id <d>                                             reads .specify/reviews/design-check-<d>.md and design-usability-<d>.md
#   design.ps1 -Approved -Id <d> -Words "<his words>"                       the operator's approval of that exact design
#   design.ps1 -Integrated -Id <d>                                          after the boards are committed to the design folder
#   design.ps1 -HandedOff -Id <d> -Told "WKR-1,WKR-2"
#   design.ps1 -Settled -Id <d> -Words "<his words>"                         any time before he approves the design: settled with no change to the design
#   design.ps1 -Withdrawn -Id <d> -Reason "<why>"                            from Requested or Impact: raised by mistake, before any drawing
#   design.ps1 [-Item <id>]                                               lists the requests and their states
param([switch]$Request, [switch]$Impact, [switch]$Drawn, [switch]$Checked, [switch]$Approved, [switch]$Integrated, [switch]$HandedOff, [switch]$Settled, [switch]$Withdrawn, [string]$Reason,
      [string]$Id, [string]$Item, [string]$What, [string[]]$Pages, [string[]]$Boards, [string]$PageChange, [string]$Words,
      [string]$Board, [string]$Artifact, [string[]]$Told, [string]$Root = '.')
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$cfg = Get-WorkflowConfig -Root $Root
if ($cfg.ContainsKey('designer') -and $cfg.designer -eq $false) { [Console]::Error.WriteLine('refused: this repo has no UX designer (designer is false in workflow.json)'); exit 1 }
$Item = "$Item".TrimStart('#')
function Split-List($v) { @($v | ForEach-Object { "$_" -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ }) }
function Stop-Refused([string]$Why) { [Console]::Error.WriteLine("refused: $Why"); exit 1 }
$m = Get-Module Workflow
$read = { & (Get-Module Workflow) { param($r) $script:StoreRoot = $r; $s = Read-BoardState; if (-not $s.ContainsKey('designs')) { $s['designs'] = @{} }; $s } (Resolve-Path $Root).Path }
$write = { param($s) & (Get-Module Workflow) { param($r, $x) $script:StoreRoot = $r; Write-BoardState $x } (Resolve-Path $Root).Path $s }
$s = & $read
$d = if ($Id) { $s.designs["$Id"] } else { $null }
if (($Impact -or $Drawn -or $Checked -or $Approved -or $Integrated -or $HandedOff -or $Settled -or $Withdrawn) -and -not $d) { Stop-Refused "no design request $Id (design.ps1 lists them)" }
function Assert-State([string]$Want) { if ("$($d.state)" -ne $Want) { Stop-Refused "design $Id is in $($d.state), not $Want" } }
function Set-DesignState([string]$To, [string]$Why) {
    $d.state = $To; $d.moves = @(@($d.moves) + @{ to = $To; at = (Get-Date).ToUniversalTime().ToString('o'); why = $Why })
    $s.designs["$Id"] = $d; & $write $s; "design $Id is now $To"
}
$review = Join-Path $Root ".specify/reviews/design-check-$Id.md"
$usability = Join-Path $Root ".specify/reviews/design-usability-$Id.md"

if ($Request) {
    if (-not $Item -or -not "$What".Trim()) { Stop-Refused 'a request names the item (-Item) and what is asked (-What)' }
    $n = 1 + (@($s.designs.Keys | ForEach-Object { [int]$_ }) | Measure-Object -Maximum).Maximum
    $Id = "$n"
    $d = @{ item = $Item; what = $What.Trim(); state = 'Requested'; moves = @() }
    Set-DesignState 'Requested' "requested for #$Item"
    exit 0
}
if ($Impact) {
    Assert-State 'Requested'
    $p = Split-List $Pages; $b = Split-List $Boards
    if (-not $p.Count -or -not $b.Count) { Stop-Refused 'list every page (-Pages) and every board (-Boards) the change touches' }
    $listPath = if ($cfg.ContainsKey('designPages') -and $cfg.designPages) { Join-Path $Root $cfg.designPages } else { $null }
    $listed = if ($listPath -and (Test-Path $listPath)) { Get-Content $listPath -Raw } else { '' }
    $unknown = @($p | Where-Object { $listed -notmatch [regex]::Escape($_) })
    if ($unknown.Count -and -not "$PageChange".Trim()) { Stop-Refused "not in the page list: $($unknown -join ', '). A page to add, rename or move is a page change (-PageChange, with the operator's -Words)" }
    if ("$PageChange".Trim()) {
        if (-not "$Words".Trim()) { Stop-Refused "a page change needs the operator's approval of the page list, in his words (-Words)" }
        if (-not (& (Get-Module Workflow) { param($r, $w) Test-OperatorSaid $r $w } (Resolve-Path $Root).Path $Words)) { Stop-Refused "'$Words' is not in anything the operator typed in this checkout's sessions in the last 3 days" }
        $d.pageChange = @{ what = $PageChange.Trim(); words = $Words.Trim(); at = (Get-Date).ToUniversalTime().ToString('o') }
    }
    $d.pages = $p; $d.boards = $b; $d.drawn = @{}
    Set-DesignState 'Drawing' "impact: $($p.Count) pages, $($b.Count) boards"
    exit 0
}
if ($Drawn) {
    Assert-State 'Drawing'
    if ($Board -notin @($d.boards)) { Stop-Refused "$Board is not a board listed for design $Id ($(@($d.boards) -join ', '))" }
    if (-not "$Artifact".Trim()) { Stop-Refused 'name the artifact on the item''s issue that holds the drawing (-Artifact)' }
    if (-not $d.drawn) { $d.drawn = @{} }
    $d.drawn[$Board] = $Artifact.Trim(); $s.designs["$Id"] = $d
    $left = @(@($d.boards) | Where-Object { -not $d.drawn.ContainsKey($_) })
    if ($left.Count) { & $write $s; "drawn: $Board. Still to draw: $($left -join ', ')"; exit 0 }
    Set-DesignState 'Checking' 'every listed board is drawn'
    exit 0
}
if ($Checked) {
    Assert-State 'Checking'
    if (-not (Test-Path $review)) { Stop-Refused "no check report: the independent reviewer writes $review" }
    if (-not (Test-Path $usability)) { Stop-Refused "no usability report: the usability reviewer writes $usability" }
    & pwsh -NoProfile -File (Join-Path $PSScriptRoot 'open-findings.ps1') -File $review
    if ($LASTEXITCODE -ne 0) { Set-DesignState 'Drawing' 'the check found contradictions, duplicates or inconsistencies'; exit 1 }
    & pwsh -NoProfile -File (Join-Path $PSScriptRoot 'open-findings.ps1') -File $usability
    if ($LASTEXITCODE -ne 0) { Set-DesignState 'Drawing' 'the usability check found Critical or High findings'; exit 1 }
    $d.checkHash = (Get-FileHash $review -Algorithm SHA256).Hash + (Get-FileHash $usability -Algorithm SHA256).Hash
    Set-DesignState 'In review' 'the check is clean'
    exit 0
}
if ($Approved) {
    Assert-State 'In review'
    if (-not "$Words".Trim()) { Stop-Refused "the operator's approval of this design, in his words (-Words)" }
    # A button or a bare yes counts only since this design went to In review: the same words may have answered an earlier one.
    $since = if (Test-IsFixedApprovalPhrase $Words) { @($d.moves)[-1].at } else { $null }
    if (-not (& (Get-Module Workflow) { param($r, $w, $t) Test-OperatorSaid $r $w -Since $t } (Resolve-Path $Root).Path $Words $since)) { Stop-Refused "'$Words' is not in anything the operator typed in this checkout's sessions in the last 3 days" }
    # The design's hash: its boards, the artifact each is drawn in, and the clean check of them.
    $text = (@($d.boards | ForEach-Object { "$_=$($d.drawn[$_])" }) + "check=$($d.checkHash)") -join "`n"
    $hash = [BitConverter]::ToString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($text))).Replace('-', '')
    $d.approval = @{ words = $Words.Trim(); hash = $hash; at = (Get-Date).ToUniversalTime().ToString('o'); head = "$(git -C $Root rev-parse HEAD 2>$null)".Trim() }
    Set-DesignState 'Integrating' 'the operator approved this design'
    exit 0
}
if ($Integrated) {
    Assert-State 'Integrating'
    $canvas = if ($cfg.ContainsKey('designCanvas') -and $cfg.designCanvas) { "$($cfg.designCanvas)" } else { 'docs/design-canvas' }
    $since = "$($d.approval.head)"
    $changed = if ($since) { @(git -C $Root diff --name-only "$since" HEAD -- $canvas 2>$null) } else { @() }
    if (-not $changed.Count) { Stop-Refused "nothing in $canvas has been committed since the approval: move the approved boards in and commit them" }
    if (@(git -C $Root status --porcelain -- $canvas 2>$null).Count) { Stop-Refused "$canvas has changes not committed" }
    if (-not (Test-Path $review) -or (Get-Item $review).LastWriteTimeUtc -lt $(if ($d.approval.at -is [datetime]) { $d.approval.at } else { [datetime]::Parse("$($d.approval.at)", [Globalization.CultureInfo]::InvariantCulture) }).ToUniversalTime()) { Stop-Refused "run the check again on the integrated design folder: $review is older than the approval" }
    & pwsh -NoProfile -File (Join-Path $PSScriptRoot 'open-findings.ps1') -File $review
    if ($LASTEXITCODE -ne 0) { Stop-Refused 'the check of the integrated design folder has open findings' }
    $analyze = Join-Path $Root ".specify/reviews/design-analyze-$Id.md"
    if (-not (Test-Path $analyze)) { Stop-Refused "no analyze report: write what the analyze step reported to $analyze" }
    & pwsh -NoProfile -File (Join-Path $PSScriptRoot 'open-findings.ps1') -File $analyze
    if ($LASTEXITCODE -ne 0) { Stop-Refused 'the analyze step reports a conflict' }
    Set-DesignState 'Handed off' 'integrated, checked and committed'
    "now tell each worker building a touched screen what changed, and record it: design.ps1 -HandedOff -Id $Id -Told <workers>"
    exit 0
}
if ($HandedOff) {
    Assert-State 'Handed off'
    $t = Split-List $Told
    if (-not $t.Count) { Stop-Refused 'name each worker told (-Told)' }
    $d.told = $t; $d.done = (Get-Date).ToUniversalTime().ToString('o'); $s.designs["$Id"] = $d; & $write $s
    "design $Id handed off to $($t -join ', ')"
    exit 0
}
if ($Settled) {
    # A request the operator settles with no change to the design: no drawing, nothing to integrate.
    if ("$($d.state)" -notin @('Requested', 'Drawing', 'Checking', 'In review')) { Stop-Refused "design $Id is in $($d.state): only a request in Requested, Impact, Drawing, Checking or In review can be settled" }
    if (-not "$Words".Trim()) { Stop-Refused "the operator's words settling this request (-Words)" }
    if (-not (& (Get-Module Workflow) { param($r, $w) Test-OperatorSaid $r $w } (Resolve-Path $Root).Path $Words)) { Stop-Refused "'$Words' is not in anything the operator typed in this checkout's sessions in the last 3 days" }
    $d.settled = @{ words = $Words.Trim(); at = (Get-Date).ToUniversalTime().ToString('o') }
    Set-DesignState 'Settled' 'the operator settled it with no change to the design'
    exit 0
}
if ($Withdrawn) {
    # A request raised by mistake, closed before any drawing (Impact is recorded with the move to Drawing).
    if ("$($d.state)" -ne 'Requested') { Stop-Refused "design $Id is in $($d.state): only a request in Requested or Impact, before any drawing, can be withdrawn" }
    if (-not "$Reason".Trim()) { Stop-Refused 'say why it was raised by mistake (-Reason)' }
    $d.withdrawn = @{ reason = $Reason.Trim(); at = (Get-Date).ToUniversalTime().ToString('o') }
    Set-DesignState 'Withdrawn' "withdrawn: $($Reason.Trim())"
    exit 0
}
foreach ($k in @($s.designs.Keys | Sort-Object { [int]$_ })) {
    $x = $s.designs[$k]
    if ($Item -and "$($x.item)" -ne $Item) { continue }
    $done = if ($x.ContainsKey('done') -and $x.done) { ' (told)' } else { '' }
    "design $k for #$($x.item): $($x.state)$done - $($x.what)"
}
