# Runs before each tool use. Reads the tool call as JSON on stdin.
# Exits 2 to block (the harness blocks only on exit 2), 0 to allow.
$ErrorActionPreference = 'Stop'
try {
    $raw = [Console]::In.ReadToEnd()
    $call = $raw | ConvertFrom-Json
} catch {
    [Console]::Error.WriteLine('guard: could not read the tool call; blocking.')
    exit 2
}
# Fails closed: any error in the guard blocks the call.
trap { [Console]::Error.WriteLine("guard: error ($_); blocking."); exit 2 }
$inputs = $call.tool_input
$text = @($inputs.command, $inputs.file_path, $inputs.path) -join ' '

# An archive of a session goes through only once archive-check.ps1 has cleared that session in the last 15 minutes:
# its item finished or handed back, and nothing on a branch, pull request or worktree that is not on main
# (the operator, 2026-12-07: never archive while work is outstanding; nkda-speckit #178).
if ("$($call.tool_name)" -match 'archive_session$') {
    $sid = "$($inputs.session_id)"
    $base = if ($call.cwd) { "$($call.cwd)" } else { (Get-Location).Path }
    $common = git -C $base rev-parse --git-common-dir 2>$null
    $main = if ($LASTEXITCODE -eq 0 -and $common) { Split-Path ([IO.Path]::GetFullPath($(if ([IO.Path]::IsPathRooted($common)) { $common } else { Join-Path $base $common }))) -Parent } else { $base }
    $ok = Join-Path $main ".specify/manager/archive-ok/$sid.json"
    $fresh = $sid -match '^[\w-]+$' -and (Test-Path $ok) -and ((Get-Date) - (Get-Item $ok).LastWriteTime).TotalMinutes -le 15
    if (-not $fresh) {
        [Console]::Error.WriteLine("guard: archiving session '$sid' is refused: archive-check.ps1 -Id <item> -Session $sid has not cleared it in the last 15 minutes. A session whose item is open or that holds work not on main is never archived, and never offered for archive.")
        exit 2
    }
    # The clearance stands for its 15 minutes: the app may refuse the archive itself (session on screen or working),
    # and the retry must not need a new check (nkda-speckit #190).
}

# Each command in a chain is checked on its own; git global options (git -C dir push) may come before push.
# A push to main is refused unless the repo's .specify/memory/workflow.json sets directToMain, for example
#   "directToMain": { "allowed": true, "never": ["specs/**"], "kinds": [
#       { "name": "fix", "prefix": "fix", "paths": ["system/**"] }, { "name": "content", "prefix": "content", "paths": ["content/**"] } ] }
# ("only" with "paths" is read as one kind), and then only a plain push of local main whose every commit is of a
# listed kind and touches only that kind's paths. A merge commit that brings origin/main into main (its second parent
# is in origin/main) may be pushed with the commits it carries; it adds no change of its own.
function ConvertTo-PushGlob([string]$g) { '^' + ([regex]::Escape($g) -replace '\\\*\\\*', '.*' -replace '\\\*', '[^/]*' -replace '\\\?', '.') + '$' }
function Get-DirectToMainRefusal([string]$dir, [string[]]$pa) {
    $cfgPath = Join-Path $dir '.specify/memory/workflow.json'
    $root = git -C $dir rev-parse --show-toplevel 2>$null
    if ($root) { $cfgPath = Join-Path $root '.specify/memory/workflow.json' }
    $d = if (Test-Path $cfgPath) { (Get-Content $cfgPath -Raw | ConvertFrom-Json).directToMain } else { $null }
    # Route 3 (spec/change-routes.md): a 'workflow:' commit that changes only the repo's own workflow and rules, each to the
    # exact text the operator approved (record-approval.ps1 -Change), goes to main directly in every repo.
    $noKinds = -not $d -or -not $d.allowed
    if ($noKinds) { $d = [pscustomobject]@{ allowed = $true; never = @(); kinds = @() } }
    $sawWorkflow = $false
    $flags = @($pa | Where-Object { $_ -like '-*' -and $_ -notin '-u', '--set-upstream', '-q', '--quiet', '-v', '--verbose' })
    $args2 = @($pa | Where-Object { $_ -notlike '-*' })
    if ($flags.Count -or $args2.Count -gt 2 -or ($args2 | Where-Object { $_ -match '[:+]' }) -or ($args2.Count -eq 2 -and $args2[1] -notin 'main', 'master')) {
        return 'push local main exactly as it is: no refspec, --all, --tags, --delete or other option.'
    }
    $branch = git -C $dir rev-parse --abbrev-ref HEAD 2>$null
    if ($branch -notin 'main', 'master') { return "only local main can be pushed to main (this is $branch)." }
    git -C $dir fetch -q origin $branch 2>$null
    $commits = @(git -C $dir rev-list "origin/$branch..HEAD" 2>$null)
    if ($LASTEXITCODE -ne 0) { return "the commits to push could not be listed (origin/$branch..HEAD)." }
    # The kinds a repo lists, each with its commit prefix and its own paths; "only" with "paths" is one kind.
    $kinds = if ($d.PSObject.Properties['kinds'] -and @($d.kinds).Count) { @($d.kinds) } else { @([pscustomobject]@{ name = $(if ($d.only) { [string]$d.only } else { 'fix' }); prefix = $(if ($d.only) { [string]$d.only } else { 'fix' }); paths = @($d.paths) }) }
    $never = @($d.never | ForEach-Object { ConvertTo-PushGlob $_ })
    foreach ($c in $commits) {
        # A merge commit that brings origin/main into main (every parent after the first is in origin/main) may be pushed
        # with the commits it carries; it adds no change of its own.
        $parents = @((git -C $dir rev-list --parents -n 1 $c) -split ' ' | Select-Object -Skip 1)
        if ($parents.Count -ge 2) {
            $fromOrigin = @($parents | Select-Object -Skip 1 | Where-Object { git -C $dir merge-base --is-ancestor $_ "origin/$branch" 2>$null; $LASTEXITCODE -eq 0 })
            if ($fromOrigin.Count -eq $parents.Count - 1) { continue }
        }
        $subject0 = git -C $dir log -1 --format=%s $c
        # Docs go to main only in the commits of the agent that owns them.
        Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
        $ownCfg = if (Test-Path $cfgPath) { try { Get-Content $cfgPath -Raw | ConvertFrom-Json -AsHashtable } catch { $null } } else { $null }
        $ownWhy = Get-DocCommitProblem $dir $c $ownCfg
        if ($ownWhy) { return $ownWhy }
        if ($subject0 -match '^workflow(\([^)]*\))?:') {
            Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
            $top = "$(git -C $dir rev-parse --show-toplevel 2>$null)".Trim()
            foreach ($f in @(git -C $dir diff-tree --no-commit-id --name-only -r --root $c)) {
                if (-not (Test-RepoRuleFile $f)) { return "commit $($c.Substring(0,8)) is a workflow change but touches $f, which is not the repo's own workflow or rules. Anything nkda-speckit syncs changes only through the sync." }
                $blob = "$(git -C $dir rev-parse "${c}:$f" 2>$null)".Trim()
                $ok = & (Get-Module Workflow) { param($r, $p, $b) $script:StoreRoot = $r; Test-ApprovedChangeBlob $p $b } $top $f $blob
                if (-not $ok) { return "commit $($c.Substring(0,8)) changes $f to text the operator has not approved. Bring him the exact wording, record it (record-approval.ps1 -Change <finding> -Files $f -Words '<his words>'), then commit exactly that text." }
            }
            $sawWorkflow = $true; continue
        }
        # A 'design:' commit (the UX designer's) goes to main directly when it touches only the design folder and the
        # documents Integrating reconciles: specs and READMEs.
        if ($subject0 -match '^design(\([^)]*\))?:') {
            $canvasP = try { $wd = Get-Content $cfgPath -Raw | ConvertFrom-Json; if ($wd.PSObject.Properties['designer'] -and $wd.designer -eq $false) { '' } elseif ($wd.PSObject.Properties['designCanvas'] -and "$($wd.designCanvas)".Trim()) { "$($wd.designCanvas)".Trim().Trim('/').Replace('\', '/') } else { 'docs/design-canvas' } } catch { '' }
            if (-not $canvasP) { return "commit $($c.Substring(0,8)) is a design change, but this repo has no UX designer (designer is false in workflow.json)." }
            foreach ($f in @(git -C $dir diff-tree --no-commit-id --name-only -r --root $c)) {
                if (-not ($f.StartsWith("$canvasP/") -or $f -like 'specs/*' -or $f -match '(^|/)README\.md$')) { return "commit $($c.Substring(0,8)) is a design change but touches $f, outside the design folder, specs and READMEs." }
            }
            $sawWorkflow = $true; continue
        }
        # An 'architecture:' commit (the architect's) goes to main directly when it touches only the architecture docs
        # and the documents Integrating reconciles: specs and READMEs.
        if ($subject0 -match '^architecture(\([^)]*\))?:') {
            $wa = try { Get-Content $cfgPath -Raw | ConvertFrom-Json } catch { $null }
            if ($wa -and $wa.PSObject.Properties['architect'] -and $wa.architect -eq $false) { return "commit $($c.Substring(0,8)) is an architecture change, but this repo has no architect (architect is false in workflow.json)." }
            Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
            $drA = if ($wa -and $wa.PSObject.Properties['docsRoot'] -and "$($wa.docsRoot)".Trim()) { "$($wa.docsRoot)".Trim().Trim('/').Replace('\', '/') } elseif ($wa -and $wa.PSObject.Properties['specRoot'] -and "$($wa.specRoot)".Trim()) { "$($wa.specRoot)".Trim().Trim('/').Replace('\', '/') } else { 'docs/specs' }
            foreach ($f in @(git -C $dir diff-tree --no-commit-id --name-only -r --root $c)) {
                if (-not ((Get-DocOwner $f $ownCfg) -eq 'architect' -or $f -like 'specs/*' -or $f -match '(^|/)README\.md$')) { return "commit $($c.Substring(0,8)) is an architecture change but touches $f, outside the docs, specs and READMEs." }
            }
            $sawWorkflow = $true; continue
        }
        if ($noKinds) { return 'pushing to main is blocked. Merge through a PR and the merge queue (only an approved workflow: change goes to main directly).' }
        # The files nkda-speckit syncs are control paths: a commit changing them goes to main only as the sync itself,
        # whatever its kind (a worker once committed a one-line edit to them as 'chore' and nothing stopped it).
        Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
        $syncWhy = Get-SyncedChangeRefusal $dir $c (Get-SharedSource (Get-Content $cfgPath -Raw | ConvertFrom-Json -AsHashtable) $dir)
        if ($syncWhy) { return $syncWhy }
        $subject = git -C $dir log -1 --format=%s $c
        $k = $kinds | Where-Object { $p = if ($_.prefix) { [string]$_.prefix } else { [string]$_.name }; $subject -match "^$([regex]::Escape($p))(\([^)]*\))?!?:" } | Select-Object -First 1
        if (-not $k) { return "commit $($c.Substring(0,8)) is not of a kind that may go to main directly ($(@($kinds | ForEach-Object { if ($_.prefix) { $_.prefix } else { $_.name } }) -join ', ')): $subject" }
        $paths = @($k.paths | ForEach-Object { ConvertTo-PushGlob $_ })
        foreach ($f in @(git -C $dir diff-tree --no-commit-id --name-only -r --root $c)) {
            if ($never | Where-Object { $f -match $_ }) { return "commit $($c.Substring(0,8)) touches $f, which never goes to main directly." }
            if (-not ($paths | Where-Object { $f -match $_ })) { return "commit $($c.Substring(0,8)) touches $f, outside the paths of a $($k.name) change." }
        }
    }
    if ($noKinds -and -not $sawWorkflow) { return 'pushing to main is blocked. Merge through a PR and the merge queue.' }
    $null
}
foreach ($seg in ($text -split '[|;&\r\n]+')) {
    $m = [regex]::Match($seg, '\bgit(?<g>(\s+-\S+(\s+(?!push\b)[^\s-]\S*)?)*)\s+push\b(?<rest>.*)$')
    if (-not $m.Success) { continue }
    $pa = @($m.Groups['rest'].Value.Trim() -split '\s+' | Where-Object { $_ } | ForEach-Object { $_.Trim('''"') })
    $force = $pa | Where-Object { $_ -match '^(--force(-with-lease)?(=.*)?|-[a-zA-Z]*f[a-zA-Z]*|\+.+)$' }
    if ($force) { [Console]::Error.WriteLine('guard: force-pushing is blocked.'); exit 2 }
    $c = [regex]::Match($m.Groups['g'].Value, '-C\s+(?<d>"[^"]+"|''[^'']+''|\S+)')
    $dir = if ($c.Success) { $c.Groups['d'].Value.Trim('''"') } elseif ($call.cwd) { "$($call.cwd)" } else { (Get-Location).Path }
    $refs = @($pa | Where-Object { $_ -notlike '-*' })
    # Pushes to main: a refspec naming it, --all or --mirror, or a plain push (no refspec) from local main.
    $toMain = ($refs | Where-Object { $_ -match '^(\+?(refs/heads/)?(main|master)|.*:(refs/heads/)?(main|master))$' }) -or ($pa | Where-Object { $_ -in '--all', '--mirror' })
    if (-not $toMain -and $refs.Count -le 1) { $toMain = (git -C $dir rev-parse --abbrev-ref HEAD 2>$null) -in 'main', 'master' }
    if ($toMain) {
        $why = Get-DirectToMainRefusal $dir $pa
        if ($why) { [Console]::Error.WriteLine("guard: $why"); exit 2 }
    }
}
# operatorOnly: commands the repo's workflow reserves for the operator. An agent never runs one; it gives it to them.
if ($call.tool_name -match '^(Bash|PowerShell)$' -and "$($inputs.command)".Trim()) {
    $opDir = if ($call.cwd) { "$($call.cwd)" } else { (Get-Location).Path }
    $opRoot = git -C $opDir rev-parse --show-toplevel 2>$null
    $opCfgPath = Join-Path $(if ($opRoot) { $opRoot } else { $opDir }) '.specify/memory/workflow.json'
    if (Test-Path $opCfgPath) {
        $opCfg = Get-Content $opCfgPath -Raw | ConvertFrom-Json -AsHashtable
        Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
        $op = Get-OperatorOnlyMatch $opCfg "$($inputs.command)"
        # An entry with allowWhenApproved lets `specify workflow resume <run>` through once board state holds the
        # operator's approval for the gate that run is paused at (approve-wp: WP; the spec review gates: Spec).
        if ($op -and $op.ContainsKey('allowWhenApproved') -and $op['allowWhenApproved'] -eq $true) {
            $rm = [regex]::Match("$($inputs.command)", '\bspecify\s+workflow\s+resume\s+(?<run>[A-Za-z0-9_.-]+)')
            $wtRoot = if ($opRoot) { $opRoot } else { $opDir }
            $curPath = Join-Path $wtRoot '.specify/items/current.json'
            if ($rm.Success -and (Test-Path $curPath)) {
                # The same check wf-run.ps1 -Resume runs (#235). Board state lives in the main checkout (git common dir),
                # found from the worktree the guard runs in.
                $gate = Get-RunGate $wtRoot $rm.Groups['run'].Value
                $itemId = (Get-Content $curPath -Raw | ConvertFrom-Json).number
                if ($gate -and $itemId -and (Test-GateApproved $wtRoot $itemId $gate.approval)) { $op = $null }
            }
        }
        if ($op) { [Console]::Error.WriteLine("guard: '$($op['name'])' is reserved for the operator$(if ($op['why']) { " ($($op['why']))" }). Give them the command to run."); exit 2 }
    }
}
if ($text -match 'gh\s+issue\s+edit\b.*--(add|remove)-label\s+[''"]?state:' -or $text -match 'gh\s+project\s+item-edit\b' -or $text -match 'setIssueStatus|setIssueFieldValue|updateIssueFieldValue') {
    [Console]::Error.WriteLine('guard: board state is changed only through move-state.ps1, which checks the policy first.')
    exit 2
}
if ($call.tool_name -match 'Write|Edit' -and $text -match '\.specify[\\/]workflows[\\/]runs[\\/]') {
    [Console]::Error.WriteLine('guard: run state is written only by the workflow.')
    exit 2
}

# The worker's Purpose decides scope. The item's record (specs/<issue>-<name>/item.md) carries front matter:
#   ---
#   purpose: <the one outcome this worker delivers>
#   paths:
#     - src/MigrationTools/**
#   ---
# An edit to a repo file that matches none of the paths, or a build, test or end-to-end command when the paths
# include no product code (productPaths in .specify/memory/workflow.json), asks the operator. No current item, or a
# record without paths, means no opinion. The workflow's own files (specs/, .specify/items, reviews, bugs) are allowed.
function ConvertTo-GlobRegex([string]$Glob) {
    $g = $Glob.Trim().Replace('\', '/').TrimStart('/')
    # "folder/**" also matches the folder itself.
    if ($g.EndsWith('/**')) { return ((ConvertTo-GlobRegex $g.Substring(0, $g.Length - 3)).TrimEnd('$') + '(?:/.*)?$') }
    $sb = [Text.StringBuilder]::new('^'); $i = 0
    while ($i -lt $g.Length) {
        $c = $g[$i]
        if ($c -eq '*') {
            if ($i + 1 -lt $g.Length -and $g[$i + 1] -eq '*') {
                if ($i + 2 -lt $g.Length -and $g[$i + 2] -eq '/') { [void]$sb.Append('(?:.*/)?'); $i += 3; continue }
                [void]$sb.Append('.*'); $i += 2; continue
            }
            [void]$sb.Append('[^/]*')
        } elseif ($c -eq '?') { [void]$sb.Append('[^/]') } else { [void]$sb.Append([regex]::Escape([string]$c)) }
        $i++
    }
    [void]$sb.Append('$'); $sb.ToString()
}
function Get-Scope([string]$Root) {
    $cur = Join-Path $Root '.specify/items/current.json'
    if (-not (Test-Path $cur)) { return $null }
    $id = (Get-Content $cur -Raw | ConvertFrom-Json).number
    # The item's record: specs/<issue>-<name>/item.md (an older .specify/wkr/<issue>.md is still read).
    $folder = Get-ChildItem (Join-Path $Root 'specs') -Directory -Filter "$id-*" -ErrorAction SilentlyContinue | Select-Object -First 1
    $wkrRel = if ($folder) { "specs/$($folder.Name)/item.md" } else { ".specify/wkr/$id.md" }
    $wkr = Join-Path $Root $wkrRel
    if (-not (Test-Path $wkr)) {
        # Where the record is kept as issue artifacts, a worktree without its local copy has a scope it cannot see:
        # that is not "no opinion". restore-item-docs.ps1 brings the copy back.
        $wfp = Join-Path $Root '.specify/memory/workflow.json'
        if ((Test-Path $wfp) -and "$((Get-Content $wfp -Raw | ConvertFrom-Json).itemDocs)" -eq 'artifacts') { return @{ id = $id; missing = $true } }
        return $null
    }
    $lines = [IO.File]::ReadAllLines($wkr)
    $start = [array]::IndexOf(($lines | ForEach-Object { $_.Trim() }), '---')
    if ($start -lt 0) { return $null }
    $purpose = ''; $paths = @(); $inPaths = $false; $closed = $false
    for ($i = $start + 1; $i -lt $lines.Count; $i++) {
        $l = $lines[$i]
        if ($l.Trim() -eq '---') { $closed = $true; break }
        if ($l -match '^purpose:\s*(?<v>.+)$') { $purpose = $Matches['v'].Trim('"', "'"); $inPaths = $false; continue }
        if ($l -match '^paths:\s*$') { $inPaths = $true; continue }
        if ($inPaths) { if ($l -match '^\s*-\s*(?<v>.+?)\s*$') { $p = ($Matches['v'] -replace '\s+#.*$', '').Trim().Trim('"', "'"); if ($p) { $paths += $p }; continue }; if ($l -match '^\S') { $inPaths = $false } }
    }
    if (-not $closed -or -not $paths) { return $null }  # a front-matter block that is not closed is not a scope
    $product = @('src/')
    $cfg = Join-Path $Root '.specify/memory/workflow.json'
    $specRoot = 'docs/specs'
    if (Test-Path $cfg) {
        $c = Get-Content $cfg -Raw | ConvertFrom-Json
        if ($c.PSObject.Properties['productPaths'] -and $c.productPaths) { $product = @($c.productPaths) }
        if ($c.PSObject.Properties['docsRoot'] -and $c.docsRoot) { $specRoot = $c.docsRoot.TrimEnd('/') } elseif ($c.PSObject.Properties['specRoot'] -and $c.specRoot) { $specRoot = $c.specRoot.TrimEnd('/') }
    }
    # The docs of every system the item's paths touch ({docsRoot}/{system}/): the item must update them, so they are
    # always within its scope. Systems come from {docsRoot}/systems.md ("- <system>: <path> <path> ...").
    $docs = @()
    $sys = Join-Path $Root "$specRoot/systems.md"
    if (Test-Path $sys) {
        foreach ($m in [regex]::Matches((Get-Content $sys -Raw), '(?m)^\s*-\s*([^:]+):\s*(.+)$')) {
            $name = $m.Groups[1].Value.Trim()
            $sysPaths = @($m.Groups[2].Value -split '[,\s]+' | Where-Object { $_ } | ForEach-Object { $_.Trim('`') })
            if ($paths | Where-Object { $g = $_; $sysPaths | Where-Object { Test-GlobsOverlap $g $_ } }) { $docs += "$specRoot/$name/**" }
        }
    }
    @{ id = $id; wkr = $wkrRel; purpose = $purpose; paths = $paths; product = $product; docs = $docs }
}
function Write-Ask([string]$Reason) {
    @{ hookSpecificOutput = @{ hookEventName = 'PreToolUse'; permissionDecision = 'ask'; permissionDecisionReason = $Reason } } | ConvertTo-Json -Depth 5 -Compress
    exit 0
}
function Get-ShellWriteTargets([string]$Command) {
    # Best effort: the files a shell command writes. Redirections (> and >>), the path arguments of the
    # PowerShell file cmdlets, and the operands of cp, mv, rm, touch, tee and sed -i.
    $t = [Collections.Generic.List[string]]::new()
    # Simple assignments in the same command ($f = 'path'), so a variable used as a path can be followed.
    $vars = @{}
    foreach ($a in [regex]::Matches($Command, '(?m)(?:^|[;{\s])\$(?<n>\w+)\s*=\s*(?:''(?<v>[^''\r\n]*)''|"(?<v>[^"\r\n]*)"|(?<v>[^\s;|&()''"]+)(?=\s*(?:[;|&\r\n]|$)))')) { $vars[$a.Groups['n'].Value] = $a.Groups['v'].Value }
    # Text in a here-string (@' ... '@) or a quoted string is text, not a command: here-strings are dropped, and each
    # quoted string is held aside as a placeholder, so nothing inside one is read as a redirection, a command or a separator.
    $strs = [Collections.Generic.List[string]]::new()
    $plain = [regex]::Replace($Command, '(?s)@''.*?''@|@".*?"@', ' @HERE@ ')
    $plain = [regex]::Replace($plain, '''[^'']*''|"[^"]*"', { param($q) $strs.Add($q.Value.Substring(1, $q.Value.Length - 2)); " @Q$($strs.Count - 1)@ " })
    $resolve = {
        param([string]$v)
        if ($v -match '^@Q(\d+)@$') { $v = $strs[[int]$Matches[1]] }
        # A variable from an assignment above is followed; $env: and the like are left for the scope check to expand.
        $v = [regex]::Replace($v, '\$\{?(?!env:)(\w+)\}?', { param($m) if ($vars.ContainsKey($m.Groups[1].Value)) { $vars[$m.Groups[1].Value] } else { $m.Value } })
        $v
    }
    $notPath = {
        param([string]$v)
        # Not a known path: empty, a variable that could not be followed, a here-string, an expression ((...), {...},
        # [type]), a flag, or a token with no letters or digits in it.
        -not $v -or $v -match '\$(?!env:|\{env:)' -or $v -match '^@|@$' -or $v -match '^[\(\)\{\}\[]|^-' -or $v -notmatch '[\w]' -or $v -match '[\r\n]'
    }
    foreach ($m in [regex]::Matches($plain, '(?<![0-9&=-])>>?\s*(?<p>[^\s|;&>]+)')) {
        $p = & $resolve $m.Groups['p'].Value
        if ($p -match '^\$?null$|^&' -or (& $notPath $p)) { continue }
        $t.Add($p)
    }
    # [IO.File]::WriteAllText(<path>, ...) and the like: the first argument, when it is a string or a variable that can be followed.
    foreach ($m in [regex]::Matches($plain, '(?i)\bFile\]::(WriteAll|AppendAll)\w+\(\s*(?<p>[^\s,()]+)\s*,')) { $p = & $resolve $m.Groups['p'].Value; if (-not (& $notPath $p)) { $t.Add($p) } }
    foreach ($seg in ($plain -split '[|;&\r\n]+')) {
        $toks = @([regex]::Matches($seg, '[^\s]+') | ForEach-Object { $_.Value })
        for ($i = 0; $i -lt $toks.Count; $i++) {
            $cmdName = $toks[$i]
            # rm, cp and the rest are commands only as a command's first word, never as `git rm`.
            if ($i -gt 0 -and $toks[$i - 1] -match '^(?i)(git|dotnet|npm|gh)$') { continue }
            if ($cmdName -match '^(?i)(Set-Content|Add-Content|Out-File|New-Item|Copy-Item|Move-Item|Remove-Item|Rename-Item|Clear-Content|cp|mv|rm|touch|tee|truncate)$') {
                # Only what the command writes: the destination of a copy or move; the path of every other cmdlet
                # (never the text being written, nor the source being read); every operand of rm, touch, tee, truncate.
                $named = $null; $positional = [Collections.Generic.List[string]]::new(); $takeNext = $null
                for ($j = $i + 1; $j -lt $toks.Count; $j++) {
                    $v = $toks[$j]
                    if ($takeNext) { if ($takeNext -eq 'target') { $named = $v }; $takeNext = $null; continue }
                    if ($cmdName -match '^(?i)(Copy-Item|Move-Item)$' -and $v -match '^(?i)-Destination$') { $takeNext = 'target'; continue }
                    if ($cmdName -notmatch '^(?i)(Copy-Item|Move-Item|cp|mv|rm|touch|tee|truncate)$' -and $v -match '^(?i)-(Path|LiteralPath|FilePath)$') { $takeNext = 'target'; continue }
                    if ($v -match '^--?$') { continue }
                    if ($v -match '^--?[A-Za-z]') { if ($v -match '^(?i)-(Value|Encoding|ItemType|Name|NewName|Filter|Include|Exclude|InputObject|Width|Path|LiteralPath)$') { $takeNext = 'skip' }; continue }
                    $positional.Add($v)
                }
                $cands = if ($named) { @($named) }
                         elseif ($cmdName -match '^(?i)(Copy-Item|Move-Item|cp|mv)$') { @($positional | Select-Object -Last 1) }
                         elseif ($cmdName -match '^(?i)(rm|touch|tee|truncate)$') { @($positional) }
                         else { @($positional | Select-Object -First 1) }
                foreach ($v in $cands) {
                    $v = & $resolve $v
                    if (& $notPath $v) { continue }
                    $t.Add($v)
                }
            }
            if ($toks[$i] -eq 'sed' -and ($toks -contains '-i')) { $v = & $resolve $toks[-1]; if (-not (& $notPath $v)) { $t.Add($v) } }
        }
    }
    # Environment variables in a path ($env:TEMP, ${env:TEMP}, %TEMP%, $HOME, ~) are expanded here, for every caller,
    # so a file the command writes outside the repo (a folder in the temp folder, say) is not taken for one inside it.
    $x = [Collections.Generic.List[string]]::new()
    foreach ($p in $t) {
        $p = [regex]::Replace($p, '\$\{?env:(\w+)\}?|%(\w+)%', { param($v) $n = if ($v.Groups[1].Success) { $v.Groups[1].Value } else { $v.Groups[2].Value }; $e = [Environment]::GetEnvironmentVariable($n); if ($null -ne $e) { $e } else { $v.Value } })
        $x.Add([regex]::Replace($p, '^(\$HOME|~)(?=[\\/]|$)', { param($v) $HOME }))
    }
    , $x
}
# No worker starts while a finished item's worktree still exists (the operator, 2026-12-30).
if ("$($call.tool_name)" -match 'start_session$' -and "$($inputs.prompt) $($inputs.title)" -match '(?i)\bwkr\s+#\d') {
    $topW = "$(git -C $(if ($call.cwd) { "$($call.cwd)" } else { '.' }) rev-parse --show-toplevel 2>$null)".Trim()
    if ($topW -and (Test-Path (Join-Path $topW '.specify/memory/workflow.json'))) {
        Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
        $cfgW = Get-WorkflowConfig -Root $topW
        $oldW = @(Get-FinishedWorktrees $cfgW (Get-BoardAdapter $cfgW $topW) $topW)
        if ($oldW.Count) { [Console]::Error.WriteLine("guard: no worker starts while a finished item's worktree still exists: $(@($oldW | ForEach-Object { "$($_.path) (#$($_.id), $($_.state))" }) -join '; '). Run manager.ps1: it deletes them, or says what holds one."); exit 2 }
    }
}
# A worktree is never used for another item: in one left by a finished item, nothing is edited, committed or pushed. Read once
# per chat, as it asks the board. The chat that finished the item there is not a new worker.
if ("$($call.tool_name)" -match '^(Write|Edit|MultiEdit|NotebookEdit)$' -or ("$($call.tool_name)" -match '^(Bash|PowerShell)$' -and "$($inputs.command)" -match '(?i)\bgit(\.exe)?\b[^|;&\r\n]*\s(commit|push)\b')) {
    $topU = "$(git -C $(if ($call.cwd) { "$($call.cwd)" } else { '.' }) rev-parse --show-toplevel 2>$null)".Trim()
    $gdU = if ($topU) { "$(git -C $topU rev-parse --absolute-git-dir 2>$null)".Trim() }
    if ($topU -and $gdU -match '[\\/]worktrees[\\/]' -and (Test-Path (Join-Path $topU '.specify/items/current.json')) -and (Test-Path (Join-Path $topU '.specify/memory/workflow.json'))) {
        $seenU = Join-Path $gdU 'nkda-own-worktree'; $sidU = "$($call.session_id)"
        if (-not $sidU -or -not (Test-Path $seenU) -or "$(Get-Content $seenU -Raw)".Trim() -ne $sidU) {
            Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
            $cfgU = Get-WorkflowConfig -Root $topU; $adU = Get-BoardAdapter $cfgU $topU
            $mineU = "$((Get-Content (Join-Path $topU '.specify/items/current.json') -Raw | ConvertFrom-Json).number)"
            $itU = if ($mineU) { & $adU.GetItem $mineU } else { $null }
            $whoU = try { "$((Get-Content (Join-Path $topU '.specify/items/worker.json') -Raw -ErrorAction Stop | ConvertFrom-Json).session)" } catch { '' }
            $usedU = @(if ($itU -and (Test-IsFinished $cfgU $itU.state) -and $whoU -ne $sidU) { "#$mineU ($($itU.state))" }; if ($itU) { Get-WorktreeLeftovers $topU $mineU $cfgU $adU })
            if ($usedU.Count) { [Console]::Error.WriteLine("guard: a worktree is never used for another item, and this one was used for $($usedU -join ', '). Do no work here; ask the manager to start you in a fresh worktree."); exit 2 }
            if ($itU -and $sidU) { Set-Content $seenU $sidU }
        }
    }
}
# Each item is separate: in a worktree with a work item, no command brings another item's unmerged work into its branch,
# or pushes it.
if ("$($call.tool_name)" -match '^(Bash|PowerShell)$' -and "$($inputs.command)" -match '(?i)\bgit(\.exe)?\b.*\b(merge|pull|rebase|cherry-pick|checkout|switch|restore|push)\b|\bgh(\.exe)?\s+pr\s+create\b') {
    $topI = "$(git -C $(if ($call.cwd) { "$($call.cwd)" } else { '.' }) rev-parse --show-toplevel 2>$null)".Trim()
    if ($topI -and (Test-Path (Join-Path $topI '.specify/items/current.json')) -and (Test-Path (Join-Path $topI '.specify/memory/workflow.json'))) {
        Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
        $mineI = "$((Get-Content (Join-Path $topI '.specify/items/current.json') -Raw | ConvertFrom-Json).number)"
        $adI = Get-BoardAdapter (Get-WorkflowConfig -Root $topI) $topI
        $whyI = if ($mineI) { Get-OtherItemWork $topI $mineI "$($inputs.command)" $adI } else { $null }
        if ($whyI) { [Console]::Error.WriteLine("guard: $whyI. Each item is separate: take in only origin/main."); exit 2 }
    }
}
# In a worktree with a work item, the repo's full tests (its e2eProof command) are started only by run-proof.ps1, which
# holds them until no review has an open blocker. Naming some tests with a filter is not the full run.
if ("$($call.tool_name)" -match '^(Bash|PowerShell)$') {
    $topP = "$(git -C $(if ($call.cwd) { "$($call.cwd)" } else { '.' }) rev-parse --show-toplevel 2>$null)".Trim()
    if ($topP -and (Test-Path (Join-Path $topP '.specify/items/current.json')) -and (Test-Path (Join-Path $topP '.specify/memory/workflow.json'))) {
        $full = try { "$((Get-Content (Join-Path $topP '.specify/memory/workflow.json') -Raw | ConvertFrom-Json -AsHashtable)['e2eProof'])" } catch { '' }
        $pm = [regex]::Match($full, '(?<file>[\w.-]+\.ps1)["'']?\s*(?<args>.*)$')
        if ($pm.Success -and $pm.Groups['file'].Value -ne 'run-proof.ps1') {
            $startsIt = '(?i)^\s*(&\s*)?((pwsh|powershell)(\.exe)?\s+(-(?!File)\w+\s+)*(-File\s+)?)?["'']?([^\s"'']*[\\/])?' + [regex]::Escape($pm.Groups['file'].Value) + '["'']?(\s|$)'
            $needs = @($pm.Groups['args'].Value -split '\s+(?=-)' | Where-Object { $_ } | ForEach-Object { '(?i)(^|\s)' + (([regex]::Escape($_.Trim()) -replace '(\\ )+', '\s+')) + '(\s|$)' })
            foreach ($seg in ("$($inputs.command)" -split '[|;&\r\n]+')) {
                if ($seg -match $startsIt -and $seg -notmatch '(?i)\s-(Filter|Scenarios?)\b' -and -not @($needs | Where-Object { $seg -notmatch $_ }).Count) {
                    [Console]::Error.WriteLine("guard: start the full tests with run-proof.ps1. They run once, at the end, when no review has an open blocker. Until then run only the tests for what you changed."); exit 2
                }
            }
        }
    }
}
# The control files are written only by their scripts (move-state, record-approval, the nkda-speckit sync), never by
# hand: the workflow's definition, the board's own records, and the agent's permissions (settings.json in the agent's
# dot folder at the repo root) (#182). A change the operator approved goes to the operator to make, or through the sync.
$controlFiles = '(^|[\\/])(\.specify[\\/]memory[\\/]workflow\.json|\.specify[\\/]manager[\\/]board-state\.json|\.specify[\\/]manager[\\/]arch-gate[\\/].+|\.[A-Za-z]+[\\/]settings(\.local)?\.json)$'
$hand = if ($call.tool_name -match '^(Write|Edit|MultiEdit|NotebookEdit)$') { @("$($inputs.file_path)$($inputs.notebook_path)") } elseif ($call.tool_name -match '^(Bash|PowerShell)$') { @(Get-ShellWriteTargets "$($inputs.command)") } else { @() }
# A script the command runs is read too, for the files it writes. One that git tracks, or that nkda-speckit syncs, is not.
if ($call.tool_name -match '^(Bash|PowerShell)$') {
    $baseS = if ($call.cwd) { "$($call.cwd)" } else { (Get-Location).Path }
    foreach ($m in [regex]::Matches("$($inputs.command)", '(?i)"(?<p>[^"\r\n]+\.(ps1|sh))"|''(?<p>[^''\r\n]+\.(ps1|sh))''|(?<p>[^\s"'';|&()]+\.(ps1|sh))(?=[\s;|&)]|$)')) {
        $sp = [regex]::Replace($m.Groups['p'].Value, '\$\{?env:(\w+)\}?', { param($v) [Environment]::GetEnvironmentVariable($v.Groups[1].Value) })
        try { $sp = if ([IO.Path]::IsPathRooted($sp)) { $sp } else { Join-Path $baseS $sp }; if (-not (Test-Path -LiteralPath $sp -PathType Leaf) -or (Get-Item -LiteralPath $sp).Length -gt 1MB) { continue } } catch { continue }
        if ($sp -match '[\\/]\.specify[\\/]extensions[\\/]') { continue }
        git -C (Split-Path $sp) ls-files --error-unmatch -- (Split-Path $sp -Leaf) 2>$null | Out-Null
        if ($LASTEXITCODE -eq 0) { continue }
        $hand += @(Get-ShellWriteTargets (Get-Content -LiteralPath $sp -Raw))
    }
}
# Route 3: the manager edits its repo's workflow.json in the main checkout (never a worker's worktree); the push checks
# the text against the operator's recorded approval.
$base3 = if ($call.cwd) { "$($call.cwd)" } else { (Get-Location).Path }
$gd3 = "$(git -C $base3 rev-parse --git-dir 2>$null)".Trim(); $cd3 = "$(git -C $base3 rev-parse --git-common-dir 2>$null)".Trim()
$inMain = $gd3 -and $cd3 -and ([IO.Path]::GetFullPath($(if ([IO.Path]::IsPathRooted($gd3)) { $gd3 } else { Join-Path $base3 $gd3 })) -eq [IO.Path]::GetFullPath($(if ([IO.Path]::IsPathRooted($cd3)) { $cd3 } else { Join-Path $base3 $cd3 })))
$top3 = "$(git -C $base3 rev-parse --show-toplevel 2>$null)".Trim()
$hit = @($hand | Where-Object { $n = "$_" -replace '\\', '/'; $n -match $controlFiles -and "$_" -notmatch '[\\/]\.vscode[\\/]' -and -not ($inMain -and $n -match '(^|/)\.specify/memory/workflow\.json$' -and $(if ([IO.Path]::IsPathRooted($n)) { $top3 -and [IO.Path]::GetFullPath($n).StartsWith([IO.Path]::GetFullPath($top3), [StringComparison]::OrdinalIgnoreCase) } else { $true })) }) | Select-Object -First 1
if ($hit) { [Console]::Error.WriteLine("guard: $hit is a control file, written only by its own script (move-state.ps1, record-approval.ps1, the nkda-speckit sync). Never give the operator the change: tell your manager what was refused and why you need it, and wait."); exit 2 }
# No workflow step edits the spec the operator approved (NKDA_STEP marks every agent a workflow run starts). A version
# presented to him since and not yet approved is not the approved one, so a step may still write to it.
if ($env:NKDA_STEP -and $top3 -and $hand.Count -and (Test-Path (Join-Path $top3 '.specify/items/current.json'))) {
    Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
    $idS = (Get-Content (Join-Path $top3 '.specify/items/current.json') -Raw | ConvertFrom-Json).number
    $recS = Get-ItemRecordPath $top3 $idS
    $txtS = if ($recS -and (Test-Path $recS)) { (Get-Content $recS -Raw) -replace "`r`n", "`n" } else { '' }
    $okS = Get-SpecApproval $txtS $top3 $idS
    $fileS = if ($okS -and $okS.path -and -not ($okS.presented -and -not $okS.accepted.Contains($okS.presented))) { Resolve-SpecPath $top3 $okS.path } else { $null }
    if ($fileS) {
        $fileS = [IO.Path]::GetFullPath($fileS)
        $sHit = @($hand | Where-Object { $_ } | Where-Object { [IO.Path]::GetFullPath($(if ([IO.Path]::IsPathRooted("$_")) { "$_" } else { Join-Path $base3 "$_" })) -ieq $fileS }) | Select-Object -First 1
        if ($sHit) { [Console]::Error.WriteLine("guard: $sHit is the approved spec, and no workflow step changes it. List what needs it changed as a remaining finding."); exit 2 }
    }
}
# Only the UX designer and the architect change docs: the design folder is the designer's, every other doc the architect's
# (Get-DocOwner). Each is the chat of that name, in the main checkout. Any other agent sends them a request instead. An
# edit, what a command or script writes, and what a commit holds are all checked.
$titleD = $null
if ($call.transcript_path -and (Test-Path "$($call.transcript_path)")) { $tl = Select-String -Path "$($call.transcript_path)" -Pattern '"type":"custom-title"' | Select-Object -Last 1; if ($tl) { $titleD = "$(($tl.Line | ConvertFrom-Json).customTitle)" } }
$isDesigner = $inMain -and "$titleD" -match '^\s*DESIGNER\b'
$isArchitect = $inMain -and "$titleD" -match '^\s*ARCHITECT\b'
$docHits = [Collections.Generic.List[object]]::new()   # what is written: @{ root; rel }
$rootOf = { param([string]$p) $d = Split-Path $p; while ($d) { if (Test-Path -LiteralPath (Join-Path $d '.git')) { return $d }; $up = Split-Path $d; if ($up -eq $d) { break }; $d = $up }; $null }
foreach ($h in @($hand | Where-Object { $_ })) {
    $full = try { [IO.Path]::GetFullPath($(if ([IO.Path]::IsPathRooted("$h")) { "$h" } else { Join-Path $base3 "$h" })) } catch { continue }
    $r = & $rootOf $full
    if ($r) { $docHits.Add(@{ root = $r; rel = [IO.Path]::GetRelativePath($r, $full) }) }
}
if ("$($call.tool_name)" -match '^(Bash|PowerShell)$') {
    foreach ($m in [regex]::Matches("$($inputs.command)", '(?im)\bgit(\.exe)?(?<g>(\s+-[cC]\s+("[^"]+"|''[^'']+''|\S+))*)\s+commit\b(?<rest>[^\r\n;|&]*)')) {
        $gc = [regex]::Match($m.Groups['g'].Value, '-C\s+(?<d>"[^"]+"|''[^'']+''|\S+)')
        $dirC = if ($gc.Success) { $dc = $gc.Groups['d'].Value.Trim('''"'); if ([IO.Path]::IsPathRooted($dc)) { $dc } else { Join-Path $base3 $dc } } else { $base3 }
        $r = "$(git -C $dirC rev-parse --show-toplevel 2>$null)".Trim(); if (-not $r) { continue }
        $files = @(git -C $r diff --cached --name-only 2>$null)
        # What the same command stages first (git add, git commit -a) is not staged yet: the changed docs it could take in count.
        $adds = @([regex]::Matches("$($inputs.command)", '(?im)\bgit(\.exe)?(\s+-[cC]\s+("[^"]+"|''[^'']+''|\S+))*\s+add\b(?<a>[^\r\n;|&]*)') | ForEach-Object { $_.Groups['a'].Value })
        $opts = [regex]::Replace($m.Groups['rest'].Value, '"[^"]*"|''[^'']*''', '')
        $all = $opts -match '(^|\s)(--all\b|-[a-zA-Z]*a[a-zA-Z]*(\s|$))' -or @($adds | Where-Object { $_ -match '(^|\s)(-A|--all|-u|--update|\.|:/)(\s|$)' -or $_ -match '[$@(*]' }).Count
        if ($all -or $adds.Count) {
            $dirty = @(@(git -C $r diff --name-only 2>$null) + @(git -C $r ls-files --others --exclude-standard 2>$null))
            $named = @($adds | ForEach-Object { [regex]::Matches($_, '"[^"]+"|''[^'']+''|\S+') | ForEach-Object { $_.Value.Trim('''"') } } | Where-Object { $_ -notlike '-*' } | ForEach-Object { try { [IO.Path]::GetRelativePath($r, [IO.Path]::GetFullPath($(if ([IO.Path]::IsPathRooted($_)) { $_ } else { Join-Path $dirC $_ }))).Replace('\', '/').TrimEnd('/') } catch { } })
            $scoped = @($adds | Where-Object { $_ -match '(^|\s)(-u|-A|--all|--update)\s+[^-\s]' }).Count -and $named.Count -and $opts -notmatch '(^|\s)(--all\b|-[a-zA-Z]*a[a-zA-Z]*(\s|$))' -and -not @($adds | Where-Object { $_ -match '[$@(*]' }).Count
            $files += @($dirty | Where-Object { $f = $_; ($all -and -not $scoped) -or @($named | Where-Object { $_ -eq '.' -or $f -ieq $_ -or $f.StartsWith("$_/", [StringComparison]::OrdinalIgnoreCase) }).Count })
        }
        # A merge brings in docs as the other side has them, or as git itself merges the two: only a file that is neither is this chat's.
        if (git -C $r rev-parse -q --verify MERGE_HEAD 2>$null) {
            $theirs = @(git -C $r diff --name-only MERGE_HEAD 2>$null); $files = @($files | Where-Object { $_ -in $theirs })
            $auto = "$(@(git -C $r merge-tree --write-tree HEAD MERGE_HEAD 2>$null)[0])".Trim()
            if ($files.Count -and $auto -match '^[0-9a-f]{40,64}$') { $byHand = @(git -C $r diff --name-only $auto 2>$null); $files = @($files | Where-Object { $_ -in $byHand }) }
        }
        foreach ($f in @($files | Where-Object { $_ } | Select-Object -Unique)) { $docHits.Add(@{ root = $r; rel = $f }) }
    }
}
if ($docHits.Count) {
    Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
    $cfgs = @{}
    foreach ($h in $docHits) {
        if (-not $cfgs.ContainsKey($h.root)) { $wjD = Join-Path $h.root '.specify/memory/workflow.json'; $cfgs[$h.root] = if (Test-Path $wjD) { try { Get-Content $wjD -Raw | ConvertFrom-Json -AsHashtable } catch { $null } } else { $null } }
        $owner = Get-DocOwner $h.rel $cfgs[$h.root]
        if (-not $owner) { continue }
        # The two chats change the docs of their own repo only.
        $home3 = $top3 -and [IO.Path]::GetFullPath($h.root).TrimEnd('\', '/') -ieq [IO.Path]::GetFullPath($top3).TrimEnd('\', '/')
        if ($owner -eq 'designer' -and -not ($isDesigner -and $home3)) { [Console]::Error.WriteLine("guard: $($h.rel) is in the design folder, which only the UX designer changes: the chat named DESIGNER - <repo> in the main checkout (/speckit-workflow-gates-designer names it). Otherwise send it a design request: design.ps1 -Request -Item <id> -What `"<what is needed>`"."); exit 2 }
        if ($owner -eq 'architect' -and -not ($isArchitect -and $home3)) { [Console]::Error.WriteLine("guard: $($h.rel) is in the docs, which only the architect changes: the chat named ARCHITECT - <repo> in the main checkout (/speckit-workflow-gates-architect names it; start one if none is running). Otherwise send it a request: arch.ps1 -Request -Item <id> -What `"<what is needed>`"."); exit 2 }
    }
}
# Draft until ready: a pull request is marked ready only through pr-ready.ps1, is always opened as a draft,
# and is marked draft before any edit on its branch. This runs before the scope check below, so an edit that is
# then approved outside the paths never lands while the pull request is ready.
$isShell = $call.tool_name -match '^(Bash|PowerShell)$'
$cmd = "$($inputs.command)"
$segs = @($cmd -split '[|;&\r\n]+')
if ($isShell) {
    if (($segs | Where-Object { $_ -match '\bgh\s+pr\s+ready\b' -and $_ -notmatch '--undo\b' }) -or $cmd -match 'markPullRequestReadyForReview') {
        [Console]::Error.WriteLine('guard: a pull request is marked ready only through pr-ready.ps1, which checks it is complete first.')
        exit 2
    }
    # One item, one pull request: it is opened only through open-pr.ps1, on the workflow's branch, as a draft, and
    # only when the item has no open one elsewhere (a second PR was once opened by hand on a branch a brief named).
    if (($segs | Where-Object { $_ -match '\bgh\s+pr\s+create\b' }) -or $cmd -match '\bcreatePullRequest\b' -or ($segs | Where-Object { $_ -match '\bgh\s+api\b' -and $_ -match '/pulls\s*(["'']|\s|$)' -and $_ -match '(-X\s*|--method[\s=]+)POST\b' })) {
        [Console]::Error.WriteLine('guard: a pull request is opened only through open-pr.ps1, which opens it as a draft on the item''s own branch and refuses a second one for the item. Approved docs that belong to no single item go up with docs-pr.ps1, which the architect and the designer run.')
        exit 2
    }
    # A deviation from the design is answered only by the designer's chat, and one from the docs only by the architect's.
    foreach ($seg in @($segs | Where-Object { $_ -match '\bdeviation\.ps1\b' -and $_ -match '(?i)\s-(Ap\w*|Rej\w*)\b' })) {
        $as = [regex]::Match($seg, '(?i)\s-As[\s:]+["'']?(designer|architect)\b').Groups[1].Value
        if (-not (($as -ieq 'designer' -and $isDesigner) -or ($as -ieq 'architect' -and $isArchitect))) { [Console]::Error.WriteLine('guard: a deviation is approved or rejected only by the designer (from the design) or the architect (from the docs), in their own chat in the main checkout. When all of the work is finished, ask them.'); exit 2 }
    }
    # The approved docs have their own pull request, which only the two chats that commit them open.
    if (-not $isArchitect -and -not $isDesigner -and ($segs | Where-Object { $_ -match '\bdocs-pr\.ps1\b' -and $_ -match '^\s*(&|\.\s|pwsh\b|powershell\b|["'']?[^\s"'']*docs-pr\.ps1)' })) {
        [Console]::Error.WriteLine('guard: docs-pr.ps1 is run only by the architect and the designer, in the main checkout.')
        exit 2
    }
}
# The branch's pull request, read through REST (the GraphQL limit is shared with everything else gh does), and kept
# for 5 minutes per branch in the worktree's git dir (nkda-guard-pr.json). Returns kind: 'none' (no branch or no GitHub
# remote), 'ok' or 'cached' (with pr: number and draft, or $null for no open pull request), 'rate-limited' (with the
# last answer read, whatever its age, or $null), or 'error'.
function Get-PrCachePath([string]$Dir) {
    $g = git -C $Dir rev-parse --absolute-git-dir 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $g) { return $null }
    Join-Path $g 'nkda-guard-pr.json'
}
function Read-PrCache([string]$Dir, [string]$Branch) {
    $p = Get-PrCachePath $Dir
    if (-not $p -or -not (Test-Path $p)) { return $null }
    try { $all = Get-Content $p -Raw | ConvertFrom-Json -AsHashtable; if ($all -and $all.ContainsKey($Branch)) { $all[$Branch] } else { $null } } catch { $null }
}
function Save-PrCache([string]$Dir, [string]$Branch, $Entry, [switch]$Unverified) {
    $p = Get-PrCachePath $Dir
    if (-not $p) { return }
    $all = @{}
    if (Test-Path $p) { try { $r = Get-Content $p -Raw | ConvertFrom-Json -AsHashtable; if ($r) { $all = $r } } catch { } }
    $e = if ($Entry) { @{} + $Entry } else { @{ found = $null } }
    if ($Unverified) { $e['unverified'] = $true; if (-not $e.ContainsKey('at')) { $e['at'] = $null } }
    else { $e['at'] = (Get-Date).ToUniversalTime().ToString('o'); $e.Remove('unverified') }
    $all[$Branch] = $e
    try { $all | ConvertTo-Json -Depth 4 | Set-Content $p -Encoding utf8 } catch { }
}
function Get-BranchPr([string]$Dir, [switch]$Fresh) {
    $branch = git -C $Dir symbolic-ref --short -q HEAD 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $branch) { return @{ kind = 'none' } }
    # No GitHub remote: there is no pull request to mark draft, so gh is not asked (it fails when not signed in).
    if (-not ((git -C $Dir remote -v 2>$null) -match 'github\.com')) { return @{ kind = 'none' } }
    $cached = Read-PrCache $Dir $branch
    if (-not $Fresh -and $cached -and -not $cached['unverified'] -and $cached['at'] -and ([datetime]::UtcNow - ([datetime]$cached['at']).ToUniversalTime()).TotalMinutes -lt 5) {
        return @{ kind = 'cached'; branch = $branch; cached = $cached; pr = $(if ($cached['found']) { @{ number = $cached['number']; draft = [bool]$cached['draft'] } } else { $null }) }
    }
    Push-Location $Dir
    try { $all = gh api -X GET 'repos/{owner}/{repo}/pulls' -f state=open -f per_page=100 2>&1; $code = $LASTEXITCODE } finally { Pop-Location }
    # Only stdout is JSON; gh's error text is kept for the checks below when it fails.
    $out = ($all | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] }) -join "`n"
    if ($code -ne 0) {
        $err = ($all | ForEach-Object { "$_" }) -join ' '
        # No GitHub remote at all, or not a repo: there is no pull request to mark draft.
        if ($err -match '(?i)no git remotes|none of the git remotes|not a git repository') { return @{ kind = 'none' } }
        if ($err -match '(?i)rate limit|HTTP 429') { return @{ kind = 'rate-limited'; branch = $branch; cached = $cached } }
        return @{ kind = 'error'; error = $err }
    }
    $pulls = try { @($out | ConvertFrom-Json) } catch { return @{ kind = 'error'; error = "unreadable answer from GitHub: $out" } }
    $mine = @($pulls | Where-Object { $_ -and $_.head -and "$($_.head.ref)" -eq $branch }) | Select-Object -First 1
    $pr = if ($mine) { @{ number = $mine.number; draft = [bool]$mine.draft } } else { $null }
    Save-PrCache $Dir $branch @{ found = [bool]$pr; number = $(if ($pr) { $pr.number } else { $null }); draft = $(if ($pr) { $pr.draft } else { $null }) }
    @{ kind = 'ok'; branch = $branch; pr = $pr }
}

$writePattern = '(?i)\b(Set-Content|Add-Content|Out-File|Copy-Item|Move-Item|Remove-Item|New-Item|Rename-Item|Clear-Content|tee|cp|mv|rm|touch|truncate)\b|\bsed\s+-i|(?<![0-9&=-])>(?!\s*\$?null\b|&)|\bgit\b(\s+-\S+(\s+[^\s-]\S*)?)*\s+(add|commit|mv|rm|checkout|switch|reset|restore|merge|rebase|cherry-pick|revert|stash|apply|am|pull)\b|\bdotnet\s+(format|new|add)\b|\bnpm\s+(install|i|ci)\b'
$writes = ($call.tool_name -match '^(Write|Edit|MultiEdit|NotebookEdit)$') -or ($isShell -and $cmd -match $writePattern)
if ($writes) {
    # The branch being edited is the one the write lands in. A shell command that only writes files elsewhere (temp
    # files, say) leaves this branch's pull request alone; git, dotnet and npm commands change the repo they run in.
    # A git command that only reads (git status, git worktree list) does not make the command one that changes this repo (#145).
    $repoCmd = $isShell -and $cmd -match '(?i)\bgit\s+(commit|push|merge|rebase|reset|cherry-pick|revert|am|apply|checkout|switch|restore|rm|mv|stash|pull|add|clean|worktree\s+(add|remove|move|prune))\b|\bdotnet\s+(format|new|add)\b|\bnpm\s+(install|i|ci)\b|\bsed\s+-i'
    $shellTargets = if ($isShell -and -not $repoCmd) { @(Get-ShellWriteTargets $cmd | Where-Object { $_ }) } else { @() }
    $dir = if ($inputs.file_path) { Split-Path ([string]$inputs.file_path) -Parent } elseif ($inputs.notebook_path) { Split-Path ([string]$inputs.notebook_path) -Parent } else { "$($call.cwd)" }
    if ($shellTargets.Count) {
        $inside = @($shellTargets | ForEach-Object {
            $full = [IO.Path]::GetFullPath($(if ([IO.Path]::IsPathRooted($_)) { $_ } else { Join-Path "$($call.cwd)" $_ }))
            $d = Split-Path $full -Parent
            while ($d -and -not (Test-Path $d)) { $d = Split-Path $d -Parent }
            if ($d) { $top = git -C $d rev-parse --show-toplevel 2>$null; if ($LASTEXITCODE -eq 0 -and $top) { $d } }
        })
        $dir = if ($inside.Count) { $inside[0] } else { $null }
    }
    while ($dir -and -not (Test-Path $dir)) { $dir = Split-Path $dir -Parent }
    $inRepo = $false
    if ($dir) { git -C $dir rev-parse --is-inside-work-tree 2>$null | Out-Null; $inRepo = $LASTEXITCODE -eq 0 }
    # A file git ignores (an item's working copy kept as issue artifacts, say) is not a change to the branch.
    $editTarget = if ($inputs.file_path) { [string]$inputs.file_path } elseif ($inputs.notebook_path) { [string]$inputs.notebook_path } else { $null }
    if ($inRepo -and $editTarget -and -not $isShell) { git -C $dir check-ignore -q -- $editTarget 2>$null; if ($LASTEXITCODE -eq 0) { $inRepo = $false } }
    # A shell command that only reads (git status, gh pr view, Get-Content) changes nothing on the branch: the PR stays
    # ready. Only one that can change files or the branch marks it draft.
    if ($inRepo -and $isShell -and "$($inputs.command)" -notmatch '(?i)\bgit\s+(commit|push|merge|rebase|reset|cherry-pick|revert|am|apply|checkout|switch|restore|rm|mv|stash|pull)\b|Set-Content|Add-Content|Out-File|New-Item|Remove-Item|Copy-Item|Move-Item|Rename-Item|\[IO\.File\]::Write|(^|[^2&])>{1,2}(?!\s*\$null)|\bsed\s+-i|\btee\b|\b(dotnet|npm|pnpm|yarn|hugo|pwsh|powershell|python3?|node)\b') { $inRepo = $false }
    if ($inRepo) {
        Push-Location $dir
        try {
            $look = Get-BranchPr '.'
            if ($look.kind -eq 'error') {
                [Console]::Error.WriteLine("guard: could not check whether this branch has a pull request ready for review ($($look.error)); blocking the edit.")
                exit 2
            }
            if ($look.kind -eq 'rate-limited') {
                # A rate limit is not a guard failure: the edit goes through on the state last read. If that was ready, or
                # nothing was ever read, the branch's next push is blocked until the state can be read again.
                $c = $look.cached
                if (-not $c -or $null -eq $c['found'] -or ($c['found'] -and -not $c['draft'])) {
                    Save-PrCache '.' $look.branch $c -Unverified
                    [Console]::Error.WriteLine("guard: GitHub's rate limit stops the pull request check; this local edit goes through, and git push is blocked until the pull request's state can be read again.")
                }
            }
            elseif ($look.pr -and -not $look.pr.draft) {
                gh pr ready $look.pr.number --undo 2>&1 | Out-Null
                if ($LASTEXITCODE -ne 0) {
                    [Console]::Error.WriteLine("guard: PR #$($look.pr.number) is ready for review and could not be marked draft; blocking the edit.")
                    exit 2
                }
                Save-PrCache '.' $look.branch @{ found = $true; number = $look.pr.number; draft = $true }
                [Console]::Error.WriteLine("guard: PR #$($look.pr.number) marked draft before this edit; mark it ready only through pr-ready.ps1.")
            }
        } finally { Pop-Location }
    }
}

# A push after an edit the rate limit let through unchecked waits until the pull request's state can be read again:
# a ready pull request is marked draft first, as the edit would have done.
if ($isShell -and $cmd -match '(?i)\bgit\b(\s+-\S+(\s+[^\s-]\S*)?)*\s+push\b' -and "$($call.cwd)" -and (Test-Path "$($call.cwd)")) {
    $pdir = "$($call.cwd)"
    $pbranch = git -C $pdir symbolic-ref --short -q HEAD 2>$null
    $pc = if ($LASTEXITCODE -eq 0 -and $pbranch) { Read-PrCache $pdir $pbranch } else { $null }
    if ($pc -and $pc['unverified']) {
        $look = Get-BranchPr $pdir -Fresh
        if ($look.kind -in 'rate-limited', 'error') {
            [Console]::Error.WriteLine("guard: this branch was edited while GitHub's rate limit hid its pull request's state, and the state still cannot be read$(if ($look.kind -eq 'error') { " ($($look.error))" }); the push is blocked until it can.")
            exit 2
        }
        if ($look.pr -and -not $look.pr.draft) {
            Push-Location $pdir
            try { gh pr ready $look.pr.number --undo 2>&1 | Out-Null; $undone = $LASTEXITCODE -eq 0 } finally { Pop-Location }
            if (-not $undone) { [Console]::Error.WriteLine("guard: PR #$($look.pr.number) is ready for review and could not be marked draft; blocking the push."); exit 2 }
            Save-PrCache $pdir $look.branch @{ found = $true; number = $look.pr.number; draft = $true }
            [Console]::Error.WriteLine("guard: PR #$($look.pr.number) marked draft before this push; mark it ready only through pr-ready.ps1.")
        }
    }
}

# The worker's Purpose decides scope (after the draft step).
function Test-GlobsOverlap([string]$Glob, [string]$Prefix) {
    # Whether a paths glob can match a file under a product path: the glob's literal start and the prefix agree as
    # far as both go (so **/*.cs overlaps src/, and docs/** does not).
    $g = $Glob.Replace('\', '/').TrimStart('/'); $p = $Prefix.Replace('\', '/').TrimStart('/')
    $lit = ($g -split '[*?\[]', 2)[0]
    $n = [Math]::Min($lit.Length, $p.Length)
    $lit.Substring(0, $n).Equals($p.Substring(0, $n), [StringComparison]::OrdinalIgnoreCase)
}
$scopeDir = if ($inputs.file_path) { Split-Path ([string]$inputs.file_path) -Parent } elseif ($inputs.notebook_path) { Split-Path ([string]$inputs.notebook_path) -Parent } else { "$($call.cwd)" }
while ($scopeDir -and -not (Test-Path $scopeDir)) { $scopeDir = Split-Path $scopeDir -Parent }
$scopeRoot = if ($scopeDir) { git -C $scopeDir rev-parse --show-toplevel 2>$null } else { $null }
if ($LASTEXITCODE -ne 0) { $scopeRoot = $null }
$scope = if ($scopeRoot) { Get-Scope $scopeRoot } else { $null }

# Product code is changed only for an item in a state flagged editsCode: an item gets there only through
# Refining, an approved spec and the Ready gate. No item, or an item in any other state, blocks the edit.
if ($scopeRoot -and (Test-Path (Join-Path $scopeRoot '.specify/memory/workflow.json'))) {
    $productTargets = @()
    $writeTargets = if ($call.tool_name -match '^(Write|Edit|MultiEdit|NotebookEdit)$') { @(if ($inputs.file_path) { [string]$inputs.file_path } elseif ($inputs.notebook_path) { [string]$inputs.notebook_path }) } elseif ($isShell) { @(Get-ShellWriteTargets $cmd) } else { @() }
    $wf = Get-Content (Join-Path $scopeRoot '.specify/memory/workflow.json') -Raw | ConvertFrom-Json
    $productPaths = if ($wf.PSObject.Properties['productPaths'] -and $wf.productPaths) { @($wf.productPaths) } else { @('src/') }
    $rootFull = [IO.Path]::GetFullPath($scopeRoot).TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
    foreach ($t in $writeTargets) {
        if (-not $t) { continue }
        $full = [IO.Path]::GetFullPath($(if ([IO.Path]::IsPathRooted($t)) { $t } else { Join-Path "$($call.cwd)" $t }))
        if (-not $full.StartsWith($rootFull, [StringComparison]::OrdinalIgnoreCase)) { continue }
        $rel = $full.Substring($rootFull.Length).Replace('\', '/')
        if ($productPaths | Where-Object { $p = $_.Replace('\', '/').TrimStart('/'); if ($p.EndsWith('/')) { $rel.StartsWith($p, [StringComparison]::OrdinalIgnoreCase) } else { $rel -ieq $p -or $rel.StartsWith("$p/", [StringComparison]::OrdinalIgnoreCase) } }) { $productTargets += $rel }
    }
    if ($productTargets) {
        $cur = Join-Path $scopeRoot '.specify/items/current.json'
        if (-not (Test-Path $cur)) {
            # On main, a change of a kind directToMain lists may be made without an item: every file inside one kind's
            # paths and none under "never". The commit's kind is checked again when it is pushed.
            $onMain = (git -C $scopeRoot rev-parse --abbrev-ref HEAD 2>$null) -in 'main', 'master'
            $dtm = if ($wf.PSObject.Properties['directToMain']) { $wf.directToMain } else { $null }
            $fits = $false
            if ($onMain -and $dtm -and $dtm.allowed) {
                $dkinds = if ($dtm.PSObject.Properties['kinds'] -and @($dtm.kinds).Count) { @($dtm.kinds) } else { @([pscustomobject]@{ paths = @($dtm.paths) }) }
                $dnever = @($dtm.never | ForEach-Object { ConvertTo-PushGlob $_ })
                $fits = -not ($productTargets | Where-Object { $f = $_
                    ($dnever | Where-Object { $f -match $_ }) -or -not ($dkinds | Where-Object { @($_.paths | ForEach-Object { ConvertTo-PushGlob $_ }) | Where-Object { $f -match $_ } }) })
            }
            if (-not $fits) {
                [Console]::Error.WriteLine("guard: $($productTargets[0]) is product code, and this branch has no item. Product code is changed only by the worker for an item in a state that edits code, or on main as a change of a kind directToMain lists.")
                exit 2
            }
        } else {
            $itemId = (Get-Content $cur -Raw | ConvertFrom-Json).number
            Import-Module (Join-Path $scopeRoot '.specify/extensions/workflow-gates/workflow/Workflow.psm1') -Force
            $wcfg = Get-WorkflowConfig -Root $scopeRoot
            $gItem = & (Get-BoardAdapter $wcfg $scopeRoot).GetItem $itemId
            $state = $gItem.state
            # The states that may change product code are the repo's own: each is flagged "editsCode" in its workflow.json.
            if (-not (Test-StateFlag $wcfg $state 'editsCode')) {
                $codeStates = @($wcfg.states | Where-Object { $_.ContainsKey('editsCode') -and $_.editsCode } | ForEach-Object { $_.name }) -join ', '
                [Console]::Error.WriteLine("guard: $($productTargets[0]) is product code, and #$itemId is in $state. Product code is changed only in $($codeStates): through Refining, the operator's approval of the spec, and the Ready gate.")
                exit 2
            }
            # Only the product code the revision affects is held (set-blocked.ps1 -Holds); with none named, all of it.
            $heldTargets = @($productTargets | Where-Object { Test-PathHeld $scopeRoot $itemId $_ })
            if ($heldTargets.Count -and @($gItem.tags) -contains 'spec-reconcile-required') {
                [Console]::Error.WriteLine("guard: $($heldTargets[0]) is product code, and #$itemId is tagged spec-reconcile-required. Revise the spec and get the operator's approval of the new version first; then clear the tag with set-blocked.ps1 -Clear.")
                exit 2
            }
            # While a wait on the operator is recorded for the item, no product code changes: his answer comes first (#296).
            # A wait whose condition is gone (the item moved on, his approval recorded since) does not hold the edit.
            $opWait = Get-StoredWait $itemId
            if ($heldTargets.Count -and $opWait -and "$($opWait['on'])" -eq 'operator' -and -not (Get-WaitGone $wcfg $gItem $opWait (Get-BoardAdapter $wcfg $scopeRoot) $scopeRoot)) {
                [Console]::Error.WriteLine("guard: $($heldTargets[0]) is product code, and #$itemId waits on the operator ($($opWait['what'])). Get his answer first; then clear the wait with wait.ps1 -Clear.")
                exit 2
            }
        }
    }
}

# The files nkda-speckit syncs into a repo (.specify/extensions/** and the skills generated from them) are control
# paths: only the nkda-speckit sync (sync-to-repo.ps1) changes them. An edit here is lost at the next sync, or drifts.
if ($scopeRoot -and (Test-Path (Join-Path $scopeRoot '.specify/memory/workflow.json'))) {
    $syncTargets = if ($call.tool_name -match '^(Write|Edit|MultiEdit|NotebookEdit)$') { @(if ($inputs.file_path) { [string]$inputs.file_path } elseif ($inputs.notebook_path) { [string]$inputs.notebook_path }) } elseif ($isShell) { @(Get-ShellWriteTargets $cmd) } else { @() }
    $syncRoot = [IO.Path]::GetFullPath($scopeRoot).TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
    Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
    foreach ($t in $syncTargets) {
        if (-not $t) { continue }
        $full = [IO.Path]::GetFullPath($(if ([IO.Path]::IsPathRooted($t)) { $t } else { Join-Path "$($call.cwd)" $t }))
        if (-not $full.StartsWith($syncRoot, [StringComparison]::OrdinalIgnoreCase)) { continue }
        $rel = $full.Substring($syncRoot.Length).Replace('\', '/')
        if (Test-IsSyncedPath $rel) {
            [Console]::Error.WriteLine("guard: $rel is a file nkda-speckit syncs into this repo; only the nkda-speckit sync changes it. Raise the change with nkda-speckit instead.")
            exit 2
        }
    }
}

# A worker never moves or deletes a file it did not make (#93): an untracked file that is not its own goes to the manager.
# What the worker makes is noted here as it is written (nkda-made.json in the worktree's git dir). A file counts as its
# own when it was noted, added on the branch since main, is one of the workflow's own files for the item, or is a
# tracked file inside the item's paths (which the agreed spec names). A file it may move or rename stays its own under the new name.
function Get-ShellMoveDeleteSources([string]$Command) {
    $t = [Collections.Generic.List[string]]::new()
    $plain = [regex]::Replace($Command, '(?s)@''.*?''@|@".*?"@', ' ')
    foreach ($seg in ($plain -split '[|;&\r\n]+')) {
        $toks = @([regex]::Matches($seg, '"[^"]*"|''[^'']*''|[^\s]+') | ForEach-Object { $_.Value.Trim('"', "'") })
        for ($i = 0; $i -lt $toks.Count; $i++) {
            $c = $toks[$i]; $git = $false
            if ($c -match '^(?i)git$') { $j = $i + 1; while ($j -lt $toks.Count -and $toks[$j] -match '^-') { if ($toks[$j] -eq '-C') { $j++ }; $j++ }; if ($j -lt $toks.Count -and $toks[$j] -match '^(rm|mv)$') { $c = "git-$($toks[$j])"; $i = $j; $git = $true } else { continue } }
            elseif ($i -gt 0 -and $toks[$i - 1] -match '^(?i)(git|dotnet|npm|gh)$') { continue }
            if ($c -notmatch '^(?i)(Remove-Item|ri|rm|del|erase|rmdir|rd|Move-Item|mi|mv|move|Rename-Item|rni|ren|git-rm|git-mv)$') { continue }
            $named = @(); $pos = [Collections.Generic.List[string]]::new(); $take = $null; $dest = $null
            for ($j = $i + 1; $j -lt $toks.Count; $j++) {
                $v = $toks[$j]
                if ($take) { if ($take -eq 'path') { $named += $v } elseif ($take -eq 'dest') { $dest = $v }; $take = $null; continue }
                if ($v -match '^(?i)-(Path|LiteralPath)$') { $take = 'path'; continue }
                if ($v -match '^(?i)-(Destination|NewName)$') { $take = 'dest'; continue }
                if ($v -match '^(?i)-(Filter|Include|Exclude)$') { $take = 'skip'; continue }
                if ($v -match '^-') { continue }
                $pos.Add($v)
            }
            $isMove = $c -match '^(?i)(Move-Item|mi|mv|move|Rename-Item|rni|ren|git-mv)$'
            $src = if ($named.Count) { $named } elseif ($isMove -and -not $dest) { @($pos | Select-Object -SkipLast 1) } else { @($pos) }
            if ($isMove -and -not $dest -and $pos.Count) { $dest = $pos[$pos.Count - 1] }
            if ($isMove -and $dest -and $dest -notmatch '[$*?]') { foreach ($s in $src) { if ($s -and $s -notmatch '[$*?]') { $script:guardMoves += @{ from = $s; to = $dest; rename = ($c -match '^(?i)(Rename-Item|rni|ren)$') } } } }
            foreach ($s in $src) { if ($s -and $s -notmatch '\$' -and $s -match '[\w]') { $t.Add($s) } }
        }
    }
    , $t
}
if ($scope -and -not $scope.missing) {
    $madeGit = "$(git -C $scopeRoot rev-parse --absolute-git-dir 2>$null)".Trim()
    $madePath = if ($madeGit) { Join-Path $madeGit 'nkda-made.json' } else { $null }
    $made = @(if ($madePath -and (Test-Path $madePath)) { try { @(Get-Content $madePath -Raw | ConvertFrom-Json) } catch { } })
    $mRoot = [IO.Path]::GetFullPath($scopeRoot).TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
    $toRel = { param($p) $f = [IO.Path]::GetFullPath($(if ([IO.Path]::IsPathRooted($p)) { $p } else { Join-Path "$($call.cwd)" $p })); if ($f.StartsWith($mRoot, [StringComparison]::OrdinalIgnoreCase)) { $f.Substring($mRoot.Length).Replace('\', '/').TrimEnd('/') } else { $null } }
    # What this call creates is the worker's own.
    $newOnes = @(@($hand) + @(if ($isShell -and $cmd -match '(?i)\bNew-Item\b|\bmkdir\b|\bmd\b') { [regex]::Matches($cmd, '(?i)\b(?:New-Item|mkdir|md)\b(?:\s+-\w+(?:\s+(?!-)\S+)?)*\s+(?<p>"[^"]+"|''[^'']+''|[^\s;|&-]\S*)') | ForEach-Object { $_.Groups['p'].Value.Trim('"', "'") } }) | Where-Object { $_ -and "$_" -notmatch '\$' } | ForEach-Object { $r = & $toRel $_; if ($r -and -not (Test-Path (Join-Path $scopeRoot $r))) { $r } })
    $script:guardMoves = @()
    $sources = if ($isShell) { @(Get-ShellMoveDeleteSources $cmd) } else { @() }
    if ($isShell -and $cmd -match '(?i)\bgit\b(\s+-\S+(\s+[^\s-]\S*)?)*\s+clean\b' -and $cmd -match '(?i)\s-\w*f') { $sources += @(git -C $scopeRoot ls-files --others --exclude-standard 2>$null) }
    if ($sources.Count) {
        $mb = "$(git -C $scopeRoot merge-base HEAD origin/main 2>$null)".Trim(); if (-not $mb) { $mb = "$(git -C $scopeRoot merge-base HEAD main 2>$null)".Trim() }
        $added = @(if ($mb) { git -C $scopeRoot diff --name-only --diff-filter=A $mb HEAD 2>$null }) + @(git -C $scopeRoot diff --cached --name-only --diff-filter=A 2>$null)
        foreach ($s in $sources) {
            $rel = & $toRel $s
            if (-not $rel) { continue }
            $files = @(if (Test-Path -LiteralPath (Join-Path $scopeRoot $rel) -PathType Container) { @(git -C $scopeRoot ls-files -- $rel 2>$null) + @(git -C $scopeRoot ls-files --others --exclude-standard -- $rel 2>$null) } elseif (Test-Path (Join-Path $scopeRoot $rel)) { $rel } else { @() })
            foreach ($f in $files) {
                git -C $scopeRoot check-ignore -q -- $f 2>$null; if ($LASTEXITCODE -eq 0) { continue }
                if ($f -match '^/?(\.specify/(wkr|items|reviews|bugs|assessments)(/|$)|specs(/|$)|\.specify/(feature|step-setup|step-baseline)\.json$)') { continue }
                if ($made | Where-Object { $f -eq $_ -or $f.StartsWith("$_/") }) { continue }
                if ($added -contains $f) { continue }
                git -C $scopeRoot ls-files --error-unmatch -- $f 2>$null | Out-Null
                $tracked = $LASTEXITCODE -eq 0
                if ($tracked -and ($scope.paths | Where-Object { $f -match (ConvertTo-GlobRegex $_) })) { continue }
                [Console]::Error.WriteLine("guard: $f was not made by #$($scope.id)'s worker, so it is not moved or deleted here: tell the manager in one line.")
                exit 2
            }
        }
        # Every file moved here is the worker's to move, so its new name is noted; a name already taken is not claimed.
        $kept = @(foreach ($m in $script:guardMoves) {
            $from = & $toRel $m.from; if (-not $from -or -not (Test-Path -LiteralPath (Join-Path $scopeRoot $from))) { continue }
            $to = if ($m.rename) { & $toRel (Join-Path (Split-Path (Join-Path $scopeRoot $from)) (Split-Path $m.to -Leaf)) } else { & $toRel $m.to }
            if ($to -and -not $m.rename -and (Test-Path -LiteralPath (Join-Path $scopeRoot $to) -PathType Container)) { $to = "$to/$(Split-Path $from -Leaf)" }
            if ($to -and -not (Test-Path -LiteralPath (Join-Path $scopeRoot $to))) { $to }
        })
        $newOnes += $kept
    }
    # Noted only once the call is not refused here: a refused call makes nothing.
    if ($newOnes.Count -and $madePath) { try { ConvertTo-Json -InputObject @(@($made) + $newOnes | Where-Object { $_ } | Select-Object -Unique) | Set-Content $madePath -Encoding utf8 } catch { } }
}
if ($scope) {
    $outside ="This is outside the Purpose of #$($scope.id): $($scope.purpose) (paths: $($scope.paths -join ', '))."
    $how = " If your item needs it, add it to paths: in $($scope.wkr) and show the operator the revised spec for approval. If it is too large for this item, tell the manager in one line; the operator decides."
    $targets = @()
    if ($call.tool_name -match '^(Write|Edit|MultiEdit|NotebookEdit)$') { $targets = @(if ($inputs.file_path) { [string]$inputs.file_path } elseif ($inputs.notebook_path) { [string]$inputs.notebook_path }) }
    elseif ($isShell) { $targets = @(Get-ShellWriteTargets $cmd) }
    # A commit is checked too: every staged file must be in the paths when it is committed, not only when edited (#167).
    if ($isShell -and $cmd -match '(?i)\bgit\s+commit\b') { $targets += @(git -C $scopeRoot diff --cached --name-only 2>$null | Where-Object { $_ } | ForEach-Object { Join-Path $scopeRoot $_ }) }
    $rootFull = [IO.Path]::GetFullPath($scopeRoot).TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
    $restore = "#$($scope.id)'s record is kept on its issue and there is no local copy here, so its scope cannot be checked. Run .specify/extensions/workflow-gates/scripts/restore-item-docs.ps1 first."
    # The common build and test commands, and the repo's own (buildCommands in its workflow.json: a list of patterns).
    $buildCmd = '(?i)\bdotnet\s+(build|test|run|publish|pack)\b|\bmsbuild\b|\bInvoke-Pester\b|\bnpm\s+(run|test)\b|\bBuild\.ps1\b'
    $wfPath = Join-Path $scopeRoot '.specify/memory/workflow.json'
    if (Test-Path $wfPath) {
        $ownBuild = try { $bw = Get-Content $wfPath -Raw | ConvertFrom-Json; if ($bw.PSObject.Properties['buildCommands']) { @($bw.buildCommands | Where-Object { $_ -is [string] -and $_.Trim() }) } else { @() } } catch { @() }
        foreach ($b in $ownBuild) { $buildCmd += "|(?:$b)" }
    }
    if ($scope.missing -and $isShell -and $cmd -match $buildCmd) { Write-Ask $restore }
    foreach ($target in $targets) {
        if (-not $target) { continue }
        $abs = if ([IO.Path]::IsPathRooted($target)) { $target } else { Join-Path "$($call.cwd)" $target }
        $full = [IO.Path]::GetFullPath($abs)
        if (-not $full.StartsWith($rootFull, [StringComparison]::OrdinalIgnoreCase)) { continue }
        $rel = $full.Substring($rootFull.Length).Replace('\', '/')
        # A file git ignores (test output, say) is not a change to the branch, by a shell command as by an edit.
        git -C $scopeRoot check-ignore -q -- $rel 2>$null; if ($LASTEXITCODE -eq 0) { continue }
        # The workflow's own files are never outside an item's scope: its record, reviews, bug assessments,
        # idea assessments, working spec folders, and Spec Kit's pointer to the current feature (.specify/feature.json).
        # The folders themselves count too: creating .specify/reviews is not outside the paths.
        $own = $rel -match '^/?(\.specify/(wkr|items|reviews|bugs|assessments)(/|$)|specs(/|$)|\.specify/feature\.json$)'
        # So are the docs of the systems its paths touch, which it must update.
        if (-not $own -and $scope.missing) { Write-Ask "$rel cannot be checked against the paths. $restore" }
        if (-not $own -and ($scope.docs | Where-Object { $rel -match (ConvertTo-GlobRegex $_) })) { $own = $true }
        if (-not $own -and -not ($scope.paths | Where-Object { $rel -match (ConvertTo-GlobRegex $_) })) { Write-Ask "$rel is not in the paths. $outside$how" }
    }
    if ($isShell -and $cmd -match $buildCmd) {
        $touchesProduct = $scope.paths | Where-Object { $g = $_; $scope.product | Where-Object { Test-GlobsOverlap $g $_ } }
        if (-not $touchesProduct) { Write-Ask "A build, test or end-to-end run, but the paths include no product code ($($scope.product -join ', ')). $outside$how" }
    }
}
exit 0