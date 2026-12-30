# Resolves the item reference (#123) from the run's text and records which item this run is for.
# The manager has already pulled the item into Specifying; intake does not change its state.
# The workflow passes the request as -Text '<text>'. On Windows the shell does not honour those single quotes, so text
# with spaces arrives as several arguments: the first binds to -Text and the rest are joined back on.
# -Route names the route this run follows (bugfix, speckit, assess); it must match the item's type.
param([string]$Route, [Parameter(Mandatory)][string]$Text, [Parameter(ValueFromRemainingArguments)][string[]]$Rest)
$ErrorActionPreference = 'Stop'
$Text = (@($Text) + @($Rest) -join ' ').Trim().Trim("'").Trim()
if ($Text -notmatch '#(\d+)') { Write-Error 'No item reference (#123) in the request. Create the issue first.'; exit 1 }
$id = $Matches[1]
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$item = try { & (Get-BoardAdapter (Get-WorkflowConfig)).GetItem $id } catch { $null }
# The route must be the one for the item's type, checked before any of the route's work is done (a Bug run down the
# speckit route was refused only at its end, for missing the Bug sections).
$wrong = if ($Route -and $item) { Get-RouteMismatch $Route $item.type } else { $null }
if ($wrong) { Write-Error "#$($id): $wrong"; exit 1 }
# No spec is written for an item of a parent: the parent's one spec covers it.
if ($item -and $Route -in 'speckit', 'bugfix') { $one = Get-OneSpecProblem $null (Get-BoardAdapter (Get-WorkflowConfig)) $id; if ($one) { Write-Error "$one."; exit 1 } }
New-Item -ItemType Directory -Force .specify/items | Out-Null
@{ number = [int]$id } | ConvertTo-Json | Set-Content .specify/items/current.json -Encoding utf8
# The item's folder, specs/<issue>-<name>/, holds its record (item.md) and Spec Kit's spec, plan and tasks.
$title = if ($item) { "$($item.title)" } else { '' }
$folder = New-ItemFolder '.' $id $title
$wkr = Join-Path $folder 'item.md'
"item record: $([IO.Path]::GetRelativePath((Get-Location), $wkr).Replace('\', '/')); commit the item's folder"
$run = Get-ChildItem .specify/workflows/runs -Directory -ErrorAction SilentlyContinue | Sort-Object LastWriteTime | Select-Object -Last 1
if ($run -and -not (Select-String $wkr -Pattern '^Run:' -Quiet)) { Add-Content $wkr "Run: $($run.Name)" }
"item #$id"
exit 0