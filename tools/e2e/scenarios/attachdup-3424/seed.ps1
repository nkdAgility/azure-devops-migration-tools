#Requires -Version 7.0
# attachdup-3424: #3424. An attachment whose name has a character Windows does not allow in a file name is saved on
# the target under its safe name (notes?v1.txt -> notes_v1.txt), so main never recognised it and added it again on each
# later revision and each re-run (TF237137 when the save refuses the duplicate). Seeds one Task whose revisions add:
# notes?v1.txt, then plain.txt, then long.txt with a comment too long to keep the [originalId:N] marker; then a title
# edit, so the last-revision re-check runs.
param([string]$Src = "amt3424-asrc", [string]$Tgt = "amt3424-atgt", [string]$Process = "amte2e-agile")
$ErrorActionPreference = "Stop"
Import-Module (Join-Path $PSScriptRoot "..\..\E2EAzDo.psm1") -Force
Import-Module (Join-Path $PSScriptRoot "..\..\E2ESeed.psm1") -Force
# Pool projects keep their own names (#3366): -Name is only a label, so use the name each project comes back with.
Set-E2EOrg "nkdagility-adomt-target"; $Tgt = (New-E2EProject -Name $Tgt -Process $Process).name
Set-E2EOrg "nkdagility-adomt-source"; $Src = (New-E2EProject -Name $Src -Process $Process).name
function New-File([string]$Name, [string]$Text) { New-E2EAttachment -FileName $Name -Bytes ([Text.Encoding]::UTF8.GetBytes($Text)) }
$unsafe = New-File "notes?v1.txt" "first file 3424"
$plain = New-File "plain.txt" "second file 3424"
$long = New-File "long.txt" "third file 3424"
$wi = Set-E2EWorkItem $Src "Task" -Fields ([ordered]@{ "System.Title" = "3424 attachments" })
Start-Sleep 1; Set-E2EWorkItem -Id $wi.id -Ops @(Add-E2EAttachmentOp $unsafe.url "") | Out-Null
Start-Sleep 1; Set-E2EWorkItem -Id $wi.id -Ops @(Add-E2EAttachmentOp $plain.url "") | Out-Null
Start-Sleep 1; Set-E2EWorkItem -Id $wi.id -Ops @(Add-E2EAttachmentOp $long.url ("L" * 250)) | Out-Null
Start-Sleep 1; Set-E2EWorkItem -Id $wi.id -Fields ([ordered]@{ "System.Title" = "3424 attachments (edited)" }) | Out-Null
Save-E2EState $PSScriptRoot @{ Src = $Src; Tgt = $Tgt; Item = $wi.id }
"seeded attachdup-3424 in ${Src}: Task $($wi.id); target $Tgt"
