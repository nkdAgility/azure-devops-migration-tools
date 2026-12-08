# Fetches what a headless agent step reads, as a shell step before it (#270, #271): the item's issue with its comments,
# and each Spec Kit template as resolved for this repo, into .specify/runs/<id>/. The agent step then reads them there
# and runs no gh and no script. Prints {"id": "<n>"} so the prompts can name the folder.
#   pwsh .specify/extensions/engineering-checks/scripts/wf-inputs.ps1 [-Id <n>|#<n>] [-Root .]
param([string]$Id = '', [string]$Root = '.')
$ErrorActionPreference = 'Stop'
$Id = "$Id".Trim().TrimStart('#'); if ($Id -match '/issues/(\d+)') { $Id = $Matches[1] }; if ($Id -notmatch '^\d+$') { $Id = '' }
if (-not $Id) {
    $cur = Join-Path $Root '.specify/items/current.json'
    if (Test-Path $cur) { $Id = "$((Get-Content $cur -Raw | ConvertFrom-Json).number)" }
}
if ($Id -notmatch '^\d+$') { Write-Error "no item: pass -Id, or run after intake has written .specify/items/current.json"; exit 1 }
$runs = Join-Path $Root '.specify/runs'
$dir = Join-Path $runs $Id
Remove-Item -Recurse -Force (Join-Path $dir 'templates') -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force (Join-Path $dir 'templates') | Out-Null
# Fetched copies, never committed.
$ign = Join-Path $runs '.gitignore'
if (-not (Test-Path $ign)) { Set-Content $ign '*' }

Push-Location $Root
try {
    $errFile = [IO.Path]::GetTempFileName()
    $raw = gh issue view $Id --json number,title,body,labels,comments 2>$errFile
    $ghErr = Get-Content $errFile -Raw; Remove-Item $errFile -ErrorAction SilentlyContinue
    if ($LASTEXITCODE -ne 0) { Write-Error "gh issue view $Id failed: $ghErr"; exit 1 }
    $i = "$raw" | ConvertFrom-Json
    $md = @("# #$($i.number) $($i.title)", '', "Labels: $(@($i.labels | ForEach-Object name) -join ', ')", '', "$($i.body)")
    foreach ($c in @($i.comments)) { $md += @('', "## Comment by $($c.author.login) at $($c.createdAt)", '', "$($c.body)") }
    Set-Content (Join-Path $dir 'issue.md') ($md -join "`n")

    $resolver = '.specify/scripts/powershell/resolve-template.ps1'
    foreach ($t in @(Get-ChildItem '.specify/templates' -Filter '*-template.md' -File -ErrorAction SilentlyContinue)) {
        $name = $t.BaseName
        $text = $null
        if (Test-Path $resolver) {
            $o = & pwsh -NoProfile -File $resolver $name -Json 2>$null
            if ($LASTEXITCODE -eq 0 -and $o) { try { $text = ("$o" | ConvertFrom-Json).TEMPLATE_CONTENT } catch { $text = $null } }
        }
        if ($null -eq $text) { $text = Get-Content $t.FullName -Raw }
        Set-Content (Join-Path $dir "templates/$name.md") $text -NoNewline
    }
}
finally { Pop-Location }
@{ id = $Id } | ConvertTo-Json -Compress
exit 0
