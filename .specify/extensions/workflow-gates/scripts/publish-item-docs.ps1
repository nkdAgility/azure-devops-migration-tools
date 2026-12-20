# Publishes the current item's own documents to its own issue, in "artifacts" mode. It needs no permission: it writes
# only to the item's issue, and only the files in the item's folder. With "files" it does nothing.
#   pwsh .specify/extensions/workflow-gates/scripts/publish-item-docs.ps1 [-Id <issue>]
param($Id)
$ErrorActionPreference = 'Stop'
$id = if ($Id) { "$Id".TrimStart('#') } else { (Get-Content .specify/items/current.json -Raw | ConvertFrom-Json).number }
Import-Module (Join-Path $PSScriptRoot '..\workflow\Workflow.psm1') -Force
if ((Get-ItemDocsMode '.') -ne 'artifacts') { "publish-item-docs: itemDocs is 'files'; nothing to publish."; exit 0 }
# No folder means nothing was compared: say so, never "already match".
if (-not (Get-ItemFolder '.' $id)) { Write-Error "publish-item-docs: no item folder for #$id (looked for specs/$id-<name>/); nothing was published."; exit 1 }
# Who approved what lives in board state only (#397): a document that says it is not published.
$said = @(Get-ApprovalWordingProblems '.' $id)
if ($said.Count) { Write-Error "publish-item-docs: nothing was published: approvals live in board state only, so remove the approval wording from $($said -join '; ')."; exit 1 }
$pub = @(Publish-ItemDocs '.' $id)
$drift = @(Get-ItemDocsDrift '.' $id)
if ($drift.Count) { Write-Error "#$id's artifacts still differ from the local copy: $($drift -join ', ')"; exit 1 }
if ($pub.Count) { "publish-item-docs: published to #${id}: $($pub -join ', ')" } else { "publish-item-docs: #$id's artifacts already match the local copy." }
exit 0
