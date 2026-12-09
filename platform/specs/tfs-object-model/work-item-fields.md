# Work item fields

`TfsWorkItemMigrationProcessor` (`src/MigrationTools.Clients.TfsObjectModel/Processors/`) copies each source revision's
fields onto the target work item before it is saved.

- `System.Title` is passed through `StringManipulatorTool` like every other String field before it is set on the target.
- Every other String field that differs between source and target is passed through `StringManipulatorTool`; fields of
  other types are copied as they are.

## Embedded images and mention links

`TfsEmbededImagesTool` and `TfsWorkItemEmbededLinkTool` each run only when their own `Enabled` is `true`; `TfsWorkItemMigrationProcessor` also requires `FixHtmlAttachmentLinks: true`, and `TfsWorkItemOverwriteProcessor` checks `Enabled` only. A tool that does not run makes no REST call, and the processor logs one warning at the start of the run naming what stays pointing at the source. With the images tool off, the review log does not mark embedded images as checked.

