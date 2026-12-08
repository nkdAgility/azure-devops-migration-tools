# Waits, as a workflow step, until the item's pull request (head topic/<id>-*) is merged by the merge queue. Fails if
# it is closed unmerged, leaves the queue, or is not merged within -Minutes.
#   pwsh .specify/extensions/engineering-checks/scripts/wf-wait-merged.ps1 -Id <n> [-Minutes 120]
param([Parameter(Mandatory)]$Id, [int]$Minutes = 120, [int]$PollSeconds = 60)
$ErrorActionPreference = 'Stop'
$Id = "$Id".TrimStart('#')
$until = (Get-Date).AddMinutes($Minutes)
while ((Get-Date) -lt $until) {
    $raw = gh pr list --state all --json number,state,headRefName 2>$null
    if ($LASTEXITCODE -eq 0) {
        $pr = @("$raw" | ConvertFrom-Json | Where-Object { "$($_.headRefName)" -match "^topic/$Id(-|$)" }) | Select-Object -First 1
        if (-not $pr) { Write-Error "#$Id has no pull request on a topic/$Id-* branch"; exit 1 }
        if ($pr.state -eq 'MERGED') { "#$Id's pull request #$($pr.number) is merged"; exit 0 }
        if ($pr.state -eq 'CLOSED') { Write-Error "#$Id's pull request #$($pr.number) was closed without merging"; exit 1 }
    }
    Start-Sleep -Seconds $PollSeconds
}
Write-Error "#$Id's pull request was not merged within $Minutes minutes; resume the run once it is"
exit 1
