# Takes the approved docs on the local main to GitHub in one pull request of their own: the architect's 'architecture:'
# and the designer's 'design:' commits, which cover several items and so have no item to go up with.
#   docs-pr.ps1 -Words "<his words>"   the operator's words telling this chat to push the docs
# Run from the main checkout, by the ARCHITECT or the DESIGNER chat (the guard checks which chat it is). It opens the pull
# request, or updates the one already open, and has GitHub merge it when its required checks pass. There is no code in it,
# so there is no end-to-end proof, blind review or confidence to check. Words used once do not cover commits made after them.
param([string]$Words, [string]$Root = '.')
$ErrorActionPreference = 'Stop'
$env:GH_PROMPT_DISABLED = '1'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
function Stop-Refused([string]$Why) { [Console]::Error.WriteLine("refused: $Why"); exit 1 }
$Root = (Resolve-Path $Root).Path
$gd = (Resolve-Path (Join-Path $Root (git -C $Root rev-parse --git-dir)) -ErrorAction SilentlyContinue).Path
$cd = (Resolve-Path (Join-Path $Root (git -C $Root rev-parse --git-common-dir)) -ErrorAction SilentlyContinue).Path
if (-not $gd -or $gd -ne $cd) { Stop-Refused 'run this from the main checkout, not a worktree' }
if ("$(git -C $Root symbolic-ref --short -q HEAD)" -ne 'main') { Stop-Refused 'the main checkout is not on main' }
git -C $Root fetch -q origin main 2>$null
if ($LASTEXITCODE -ne 0) { Stop-Refused 'origin/main could not be read' }

$commits = @(git -C $Root rev-list --no-merges origin/main..main)
if (-not $commits.Count) { 'nothing to push: every commit on the local main is on GitHub'; exit 0 }
$other = @($commits | Where-Object { (git -C $Root log -1 --format=%s $_) -notmatch '^(architecture|design)(\([^)]*\))?!?:' })
if ($other.Count) { Stop-Refused "these commits on the local main are not architecture: or design: commits: $((@($other) | ForEach-Object { git -C $Root log -1 --format='%h %s' $_ }) -join '; ')" }
$cfgPath = Join-Path $Root '.specify/memory/workflow.json'
$c = if (Test-Path $cfgPath) { Get-Content $cfgPath -Raw | ConvertFrom-Json -AsHashtable } else { @{} }
$cross = @($commits | ForEach-Object { Get-DocCommitProblem $Root $_ $c } | Where-Object { $_ })
if ($cross.Count) { Stop-Refused ($cross -join '; ') }
$folders = @('docs', $c['docsRoot'], $c['designCanvas'] | Where-Object { "$_".Trim() } | ForEach-Object { "$_".Trim().Replace('\', '/').Trim('/') + '/' })
# Each commit's own files, and what the merges among them leave changed.
$files = @(@($commits | ForEach-Object { git -C $Root diff-tree --no-commit-id --name-only -r --root $_ }) + @(git -C $Root diff --name-only origin/main...main) | Select-Object -Unique)
$bad = @($files | Where-Object { $f = $_; $f -ne '.specify/memory/constitution.md' -and $f -notmatch '(^|/)README\.md$' -and -not @($folders | Where-Object { $f.StartsWith($_, [StringComparison]::OrdinalIgnoreCase) }).Count })
if ($bad.Count) { Stop-Refused "these files are not docs, a README, a design board or the constitution: $($bad -join ', ')" }

# The operator's word covers the commits it was given for. The same commits again need no new word.
$head = "$(git -C $Root rev-parse main)".Trim()
$store = & (Get-Module Workflow) { param($r) $script:StoreRoot = $r; Join-Path (Split-Path (Get-BoardStatePath) -Parent) 'docs-pr.json' } $Root
$used = if (Test-Path $store) { Get-Content $store -Raw | ConvertFrom-Json -AsHashtable } else { $null }
if (-not $used -or "$($used['head'])" -ne $head) {
    if (-not "$Words".Trim()) { Stop-Refused 'pushing the docs needs the operator''s word: -Words "<his words>"' }
    $since = if ($used) { $used['at'] } else { $null }
    $fixed = Test-IsFixedApprovalPhrase $Words
    if (-not (Test-OperatorSaid $Root $Words -Latest:$fixed -Since $since)) { Stop-Refused "'$Words' is not $(if ($fixed) { 'the last thing the operator said in this chat' } else { 'something the operator has said here' }) since the docs were last pushed" }
}

$branch = 'topic/approved-docs'
git -C $Root push -q origin "refs/heads/main:refs/heads/$branch"
if ($LASTEXITCODE -ne 0) { Stop-Refused "the docs could not be pushed to $branch" }
New-Item -ItemType Directory -Force (Split-Path $store) | Out-Null
@{ head = $head; words = "$(if ("$Words".Trim()) { $Words.Trim() } else { $used['words'] })"; at = (Get-Date).ToUniversalTime().ToString('o') } | ConvertTo-Json | Set-Content $store
Push-Location $Root
try {
    $open = @(gh pr list --head $branch --state open --json number 2>$null | ConvertFrom-Json) | Select-Object -First 1
    if ($LASTEXITCODE -ne 0) { Stop-Refused 'the docs are pushed, but the open pull requests could not be read: run this again' }
    if (-not $open) {
        $list = @($commits | ForEach-Object { git log -1 --format='- %s' $_ }) -join "`n"
        $body = [IO.Path]::GetTempFileName()
        try { [IO.File]::WriteAllText($body, "Approved architecture and design docs. No code.`n`n$list`n"); gh pr create --base main --head $branch --title 'Approved architecture and design docs' --body-file $body } finally { Remove-Item $body -ErrorAction SilentlyContinue }
        if ($LASTEXITCODE -ne 0) { Stop-Refused 'the docs are pushed, but the pull request could not be opened: run this again' }
    }
    # A merge commit, never a squash: the local main keeps these commits, so GitHub must keep them too.
    gh pr merge $branch --auto --merge
    if ($LASTEXITCODE -ne 0) { Stop-Refused 'the pull request is open, but GitHub did not accept the merge: run this again' }
    "docs pull request: $($commits.Count) commit(s), $(if ($open) { "added to #$($open.number)" } else { 'opened' }); GitHub merges it when its checks pass"
} finally { Pop-Location }
exit 0