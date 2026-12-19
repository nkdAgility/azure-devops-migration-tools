# Work item attachments

How `TfsAttachmentTool` decides that an attachment is already on the target, so it is never added twice. Code:
`src/MigrationTools.Clients.TfsObjectModel/Processors/AttachmentDiff.cs`, used by
`src/MigrationTools.Clients.TfsObjectModel/Tools/TfsAttachmentTool.cs` and by the re-run check in
`TfsWorkItemMigrationProcessor`.

## How a file is saved

- The source file is downloaded to disk under its safe name: every character Windows does not allow in a file name
  (`? : * " < > | \ /`) becomes `_`, so `notes?v1.txt` is attached to the target as `notes_v1.txt`
  (`AttachmentDiff.SafeFileName`).
- Its comment is the source comment without earlier markers, followed by this source file's `[originalId:N]` marker.
  When both do not fit in 255 characters the marker is left off (`AttachmentDiff.StoredComment`).

## Long names

- **The original name is kept.** When the export path is 260 characters or more, it is used in extended-length
  form (`\\?\<path>`, or `\\?\UNC\<server>\<share>\...` for a network share), so the file keeps its full name and
  the target attachment is uploaded under the original name. The export folder is deleted through the same form.
  The tool runs on .NET Framework without long-path support in its manifest, so a normal path that long fails (#3405).
- **A name over 255 characters** (the most the file system allows for one name) is not exported. The error names the
  attachment and the limit, and the attachment is recorded in the review log as `AttachmentNotMigrated`.
## Already on the target

A target attachment is the migrated copy of a source attachment (`AttachmentDiff.IsSameFile`, #3424) when:

1. its comment holds the source file's `[originalId:N]` marker, whatever its name; or
2. without the marker (a long comment, or a target migrated by an older version), its name is the source name or its
   safe name, ignoring case, and its comment is the source comment, as given or without earlier markers.

It is checked for each source attachment on every revision that adds one, on the last revision for all of them, and
by the tool's own save. A file found is skipped. Attachments are removed from the target only by their marker.

On a re-run the target counts as complete when it holds each source attachment by name and size, with the safe name
counting as the source name (`AttachmentDiff.FirstMissing`).

Duplicates left on a target by earlier versions are not removed.

## Proof

- Unit: `src/MigrationTools.Clients.TfsObjectModel.Tests/Processors/AttachmentMatchTests.cs`; long names: `src/MigrationTools.Clients.TfsObjectModel.Tests/Tools/TfsAttachmentToolTests.cs`.
- End to end: `adapters/admt/scenarios/attachdup-3424` (seed, then `assert.ps1`, which migrates and re-runs): each
  attachment, including `notes?v1.txt` and one with a 250-character comment, is on the target once after the first
  run and after a re-run.
