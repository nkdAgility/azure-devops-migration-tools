# Files new work: creates the issue with its type, sets its state to the entry state (Proposed), and reads both back.
# Usage: new-item.ps1 -Type Bug -Title "..." -BodyFile body.md
# Exits 0 with "filed #<n> (<type>, <state>)"; 1 when a step fails (the number is printed if the issue was created).
param([Parameter(Mandatory)][ValidateSet('Product Backlog Item', 'PBI', 'Bug', 'Feedback')][string]$Type,
      [Parameter(Mandatory)][string]$Title, [Parameter(Mandatory)][string]$BodyFile, [string]$Root = '.',
      # The open items found as close matches that the filer has read and judged not the same: every one must be named.
      [string[]]$NotDuplicateOf = @())
$ErrorActionPreference = 'Stop'
if ($Type -eq 'PBI') { $Type = 'Product Backlog Item' }
if (-not (Test-Path $BodyFile)) { Write-Error "no body file at $BodyFile"; exit 1 }
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$cfg = Get-WorkflowConfig -Root $Root
$ad = Get-BoardAdapter $cfg $Root
# Duplicates are never tolerated (the operator): the open items whose titles share the new title's key words are
# searched first, and a close match stops the filing unless the filer named it as read and not the same.
$open = @(& $ad.GetItems | Where-Object { -not (Test-IsFinished $cfg "$($_.state)") })
$close = @(Get-DuplicateCandidates $open $Title)
# Named as 12,34 or #12 #34: from pwsh -File the list arrives as text.
$named = @($NotDuplicateOf | ForEach-Object { [regex]::Matches("$_", '\d+') } | ForEach-Object { $_.Value })
$unnamed = @($close | Where-Object { "$($_.id)" -notin $named })
if ($unnamed) {
    Write-Error ("nothing was filed: open items match '$Title':`n" + (($close | ForEach-Object { "  #$($_.id) ($($_.type), $($_.state)): $($_.title)" }) -join "`n") +
        "`nAdd to one of them instead, or, if none is the same, file again with -NotDuplicateOf $(($close | ForEach-Object { $_.id }) -join ',').")
    exit 1
}
if ($cfg.board.adapter -ne 'github') { Write-Error "new-item.ps1 files GitHub issues; this repo's board is '$($cfg.board.adapter)'"; exit 1 }
$nwo = if ($cfg.board['repo']) { $cfg.board['repo'] } else { (gh repo view --json nameWithOwner | ConvertFrom-Json).nameWithOwner }
$owner, $name = $nwo -split '/'

$types = (gh api graphql -f query="{repository(owner:`"$owner`",name:`"$name`"){issueTypes(first:30){nodes{id name}}}}" | ConvertFrom-Json).data.repository.issueTypes.nodes
$tid = @($types | Where-Object name -eq $Type | ForEach-Object id) | Select-Object -First 1
if (-not $tid) { Write-Error "the repo has no issue type '$Type' (it has: $(($types.name) -join ', ')); nothing was filed"; exit 1 }

$url = gh issue create -R $nwo --title $Title --body-file $BodyFile
if ($LASTEXITCODE -ne 0 -or "$url" -notmatch '/issues/(\d+)') { Write-Error "creating the issue failed: $url"; exit 1 }
$num = [int]$Matches[1]
$entry = Get-EntryState $cfg
try {
    $iid = (gh api graphql -f query="{repository(owner:`"$owner`",name:`"$name`"){issue(number:$num){id}}}" | ConvertFrom-Json).data.repository.issue.id
    $res = gh api graphql -f query="mutation{updateIssueIssueType(input:{issueId:`"$iid`",issueTypeId:`"$tid`"}){clientMutationId}}"
    if ($LASTEXITCODE -ne 0 -or "$res" -match '"errors"') { throw "setting the type failed: $res" }
    & $ad.SetState @{ id = $num } $entry
    $it = & $ad.GetItem $num
    if ($it.type -ne $Type) { throw "read back: type is '$($it.type)', not '$Type'" }
    if (-not $it.stateSet -or $it.state -ne $entry) { throw "read back: state is '$($it.state)', not '$entry'" }
} catch { Write-Error "filed #$num but $_"; exit 1 }
"filed #$num ($Type, $entry)"
exit 0
