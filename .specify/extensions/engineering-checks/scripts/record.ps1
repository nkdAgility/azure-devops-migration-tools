# Records evidence on the item's record, specs/<issue>-<name>/item.md: a line (-Line "Spec agreed: ...") or a section
# (-Section "Output done evidence" -Body "..."). A section already on the record is replaced, never added twice, so a
# step that runs again (a re-run workflow) leaves one copy.
param([string]$Line, [string]$Section, [string]$Body = '', [int]$Id)
$ErrorActionPreference = 'Stop'
$id = if ($Id) { $Id } else { (Get-Content .specify/items/current.json -Raw | ConvertFrom-Json).number }
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
$wkr = Get-ItemRecordPath '.' $id
New-Item -ItemType Directory -Force (Split-Path $wkr) | Out-Null
if ($Line) { Add-Content $wkr $Line }
if ($Section) {
    $text = if (Test-Path $wkr) { (Get-Content $wkr -Raw) -replace "`r`n", "`n" } else { '' }
    $block = "## $Section`n`n$Body`n"
    $re = [regex]"(?ms)^## $([regex]::Escape($Section))[ \t]*\n.*?(?=^## |\z)"
    $found = $re.Matches($text)
    if ($found.Count) {
        # The first copy is replaced; any later copies (left by an older re-run) are removed.
        for ($i = $found.Count - 1; $i -ge 1; $i--) { $text = $text.Remove($found[$i].Index, $found[$i].Length) }
        $text = $text.Remove($found[0].Index, $found[0].Length).Insert($found[0].Index, "$block`n")
        Set-Content $wkr ($text.TrimEnd("`n") + "`n") -NoNewline
    }
    else { Add-Content $wkr "`n$block" }
}
# In "artifacts" mode the record and the rest of the item's folder reach the issue now: publishing is never a separate step.
try { Publish-ItemDocs '.' $id | Out-Null } catch { [Console]::Error.WriteLine("record: could not publish #$id's documents to its issue ($_); run publish-item-docs.ps1."); exit 1 }
exit 0