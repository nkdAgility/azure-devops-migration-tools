# The worker's own merge: marks the PR ready through pr-ready.ps1 (and stops if that fails), then hands it to the merge
# queue, but only when the Output Done confidence kept in board state meets the repo's merge threshold
# (mergeMinConfidence in .specify/memory/workflow.json; default minConfidence, then 85), the automated reviewers have
# reviewed the latest push (or 10 minutes have passed since it with no review), and no review thread is still open.
# Below the threshold, auto-merge is turned off and the step fails,
# so the PR stays open until its worker raises the confidence. In escrow (escrow.ps1) the confidence and open threads do not hold it.
# The merge method is the repo's mergeMethod (squash, the default; merge; or rebase). Idempotent.
param([int]$ReviewWaitMinutes = 10, [int]$PollSeconds = 30)
$ErrorActionPreference = 'Stop'
$min = 85; $method = 'squash'
if (Test-Path .specify/memory/workflow.json) {
    $c = Get-Content .specify/memory/workflow.json -Raw | ConvertFrom-Json
    if ($c.PSObject.Properties['minConfidence'] -and $c.minConfidence) { $min = [int]$c.minConfidence }
    if ($c.PSObject.Properties['mergeMinConfidence'] -and $c.mergeMinConfidence) { $min = [int]$c.mergeMinConfidence }
    if ($c.PSObject.Properties['mergeMethod'] -and $c.mergeMethod) { $method = "$($c.mergeMethod)".ToLower() }
}
if ($method -notin 'squash', 'merge', 'rebase') { Write-Error "mergeMethod '$method' is not squash, merge or rebase."; exit 1 }

# Ready first: pr-ready.ps1 runs every check for ready and marks the PR ready; if it refuses, nothing is merged.
& pwsh -NoProfile -File (Join-Path $PSScriptRoot 'pr-ready.ps1')
if ($LASTEXITCODE -ne 0) { Write-Error 'pr-ready.ps1 refused: the pull request is not ready, so it is not merged.'; exit 1 }

# The Output Done confidence is read from board state (gate-done.ps1 keeps it there), never from the reviews file.
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$id = if (Test-Path .specify/items/current.json) { (Get-Content .specify/items/current.json -Raw | ConvertFrom-Json).number } else { $null }
$stored = if ($id) { Get-StoredConfidence $id 'output' } else { $null }
# The item's pull request is the one on its topic branch, whatever the local branch is called (#278); a PR on the local
# branch is the fallback. Every gh pr call below names it.
$ref = $null
if ($id) { $t = Get-TopicBranch '.' $id; if ((gh pr view $t --json number 2>$null | ConvertFrom-Json -ErrorAction SilentlyContinue).number) { $ref = $t } }
if (-not $ref) { $ref = "$((gh pr view --json number 2>$null | ConvertFrom-Json -ErrorAction SilentlyContinue).number)" }
if (-not $ref) { Write-Error "no pull request found for #$id (its topic branch or this branch): run open-pr.ps1 first."; exit 1 }
$escrow = if ($id) { Get-ItemEscrow '.' $id } else { $null }
if (-not $escrow -and (-not $stored -or $null -eq $stored['value'])) { gh pr merge $ref --disable-auto 2>$null; Write-Error "no Output Done confidence is recorded in board state for #${id} (gate-done.ps1 records it); auto-merge is off."; exit 1 }
if (-not $escrow -and [int]$stored['value'] -lt $min) { gh pr merge $ref --disable-auto 2>$null; Write-Error "#${id}: Output Done confidence $($stored['value'])% is below this repo's merge threshold of $min%; auto-merge is off."; exit 1 }
# The end-to-end proof is checked again here, against the head the queue would merge (#266).
$mcfg = @{ e2eProof = $(if ($c -and $c.PSObject.Properties['e2eProof']) { "$($c.e2eProof)" } else { '' }) }
if ($mcfg.e2eProof) {
    $mhead = "$(gh pr view $ref --json headRefOid --jq .headRefOid 2>$null)".Trim()
    $why = if ($mhead) { Get-E2EProofProblem $mcfg $id $mhead } else { 'the pull request head could not be read' }
    if ($why) { gh pr merge $ref --disable-auto 2>$null; Write-Error "${why}; auto-merge is off."; exit 1 }
}
# Wait for the automated reviewers: a review by a bot after the latest push, or ReviewWaitMinutes since that push.
$pr = gh pr view $ref --json number,url,commits | ConvertFrom-Json
$pushed = [datetime](@($pr.commits)[-1].committedDate)
while ($true) {
    $reviews = @((gh pr view $ref --json reviews | ConvertFrom-Json).reviews)
    $botReviewed = @($reviews | Where-Object { "$($_.author.login)" -match '\[bot\]$|^copilot' -and [datetime]$_.submittedAt -ge $pushed }).Count -gt 0
    if ($botReviewed -or ([datetime]::UtcNow - $pushed.ToUniversalTime()).TotalMinutes -ge $ReviewWaitMinutes) { break }
    Start-Sleep -Seconds $PollSeconds
}

# Every finding fixed: no review thread left unresolved.
$owner, $name = (gh repo view --json nameWithOwner -q .nameWithOwner) -split '/'
$q = 'query($o:String!,$n:String!,$p:Int!){repository(owner:$o,name:$n){pullRequest(number:$p){reviewThreads(first:100){nodes{isResolved path}}}}}'
# "p=$($pr.number)" in quotes: a bare p=$pr.number in a native argument passes the whole object, not the number.
$raw = gh api graphql -f query=$q -f o=$owner -f n=$name -F "p=$($pr.number)"
if ($LASTEXITCODE -ne 0) { Write-Error "the review threads of PR #$($pr.number) could not be read: $raw"; exit 1 }
$threads = @(($raw | ConvertFrom-Json).data.repository.pullRequest.reviewThreads.nodes | Where-Object { $_ })
$open = @($threads | Where-Object { -not $_.isResolved })
if ($open.Count -and -not $escrow) { gh pr merge $ref --disable-auto 2>$null; Write-Error "$($open.Count) review thread(s) still open ($((@($open | ForEach-Object path) | Select-Object -Unique) -join ', ')): fix each finding, reply with the commit and resolve it; auto-merge is off."; exit 1 }

gh pr merge $ref --auto "--$method"
exit $LASTEXITCODE
