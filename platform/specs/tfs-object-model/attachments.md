# Attachments

How `TfsAttachmentTool` moves a work item's attachments to the target. Code:
`src/MigrationTools.Clients.TfsObjectModel/Tools/TfsAttachmentTool.cs`.

## Export

Each attachment is downloaded from the source and copied to `<ExportBasePath>\<workItemId>\<attachmentId>\<name>`,
where `<name>` is the attachment's name with characters Windows does not allow replaced by `_`. The file is then
uploaded to the target from that path, so the target attachment has the same name.

## Long names

- **The original name is kept.** When the export path is 260 characters or more, it is used in extended-length
  form (`\\?\<path>`, or `\\?\UNC\<server>\<share>\...` for a network share), so the file keeps its full name and
  the target attachment is uploaded under the original name. The tool runs on .NET Framework without long-path
  support in its manifest, so a normal path that long fails (#3405).
- **A name over 255 characters** (the most the file system allows for one name) is not exported. The error names the
  attachment and the limit, and the attachment is recorded in the review log as `AttachmentNotMigrated`.
