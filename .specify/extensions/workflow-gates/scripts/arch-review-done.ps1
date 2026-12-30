# The architecture check of the finished code, checked before Building > In review: .specify/reviews/arch-review-<id>.md exists, is the
# file recorded by arch.ps1 -Reviewed (same hash), reviewed the current commit, and has no open blockers.
# In escrow (escrow.ps1) open findings and an older review pass.
# Passes when the repo has no architect ("architect": false in workflow.json).
param([string]$Root = '.')
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$cfg = Get-WorkflowConfig -Root $Root
if ($cfg.ContainsKey('architect') -and $cfg.architect -eq $false) { 'no architect in this repo'; exit 0 }
$id = "$((Get-Content (Join-Path $Root '.specify/items/current.json') -Raw | ConvertFrom-Json).number)"
$file = Join-Path $Root ".specify/reviews/arch-review-$id.md"
$head = "$(git -C $Root rev-parse HEAD 2>$null)".Trim()
if (-not (Test-Path $file)) { Write-Error "no architecture review: run arch.ps1 -Reviewed -Item $id in this worktree. It gives the eight checks to start, and when they have reported it writes .specify/reviews/arch-review-$id.md"; exit 1 }
$kept = & (Get-Module Workflow) { param($r, $i) $script:StoreRoot = $r; $s = Read-BoardState; (Get-ItemRecord $s $i)['archReview'] } (Resolve-Path $Root).Path $id
$fail = [System.Collections.Generic.List[string]]::new()
if (-not $kept) { $fail.Add("the architecture review was never recorded (run arch.ps1 -Reviewed -Item $id in this worktree)") }
elseif ("$($kept['hash'])" -ne (Get-FileHash $file -Algorithm SHA256).Hash) { $fail.Add("arch-review-$id.md differs from the file the reviewer wrote: it was edited afterwards") }
elseif (-not (Get-ItemEscrow $Root $id) -and "$($kept['head'])" -ne $head -and -not (Test-NoCodeChange $Root "$($kept['head'])" $head $cfg)) { $fail.Add("the architecture review is of $("$($kept['head'])".Substring(0,7)), not the current commit $($head.Substring(0,7)): run arch.ps1 -Reviewed -Item $id again") }
if ($why = Get-ReviewProblem $file $Root $id) { $fail.Add($why) }
elseif ($why = Get-LeftoversProblem (Join-Path $Root '.specify/reviews/completion-report.md') $file $Root $id) { $fail.Add($why) }
if ($fail.Count) { Write-Error ($fail -join '; '); exit 1 }
"architecture review ok"
exit 0
