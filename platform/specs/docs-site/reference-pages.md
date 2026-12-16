# Reference pages

The reference pages under `docs/content/docs/reference/` describe each processor and tool. Their option tables and
samples come from `docs/data/` and `docs/static/schema/`, which `GenerateDocs.ps1` writes from the option classes; the
prose is written by hand and changes with the behaviour it describes.

## Re-runs and Git links

- `reference/processors/tfs-workitem-migration-processor/index.md` describes re-running against migrated work items:
  what a repair save does, that every catch-up save sets the state-stamped fields to the source values, and which
  stamped values a re-run corrects and which fail the item (#3326).
- `reference/tools/tfsgitrepositorytool/index.md` describes links left pointing at the source when the target lacks
  the commit or branch, and that a re-run counts such a link as present until the commit or branch is in the target
  (#3326).

The behaviour behind these pages is in `platform/specs/tfs-object-model/rerun.md`.

## Work item IDs

- `reference/processors/tfs-workitem-migration-processor/index.md` and the `WorkItemIDs` option description in
  `docs/data/` and `docs/static/schema/` (from `TfsWorkItemMigrationProcessorOptions`) say that
  the IDs narrow the `WIQLQuery` result, that a listed ID the query did not return is warned about, and that the run stops when none is
  returned (#3388).

The behaviour behind this page is in `platform/specs/tfs-object-model/work-item-ids.md`.

## Embedded images and mention links

- `reference/tools/tfsembededimagestool/index.md` and `reference/tools/tfsworkitemembededlinktool/index.md` each have a
  "Turning It Off" section: the tool runs only when its own `Enabled` is true and, in `TfsWorkItemMigrationProcessor`,
  `FixHtmlAttachmentLinks` is also true; when it is off it makes no REST call and the run starts with a warning naming
  what stays pointing at the source (#3427).

The behaviour behind these pages is in `platform/specs/tfs-object-model/work-item-fields.md`.

## Process definition processor

- `reference/processors/process-definition-processor/index.md` describes which processes are migrated when
  `Processes` is left out, empty or `*` (every custom process, system processes skipped) and that a process with no
  `ProcessMaps` entry keeps its source name (#3454). The option descriptions in `docs/data/` and
  `docs/static/schema/` come from `ProcessDefinitionProcessorOptions`.

The behaviour behind this page is in `platform/specs/rest-client/process-definition-processor.md`.

## Shared query processor

- `reference/processors/tfs-shared-query-processor/index.md` says that quoted area and iteration paths in a query go
  through `TfsNodeStructureTool`'s mappings and other compared values through `FieldMappingTool`'s `FieldValueMap`
  entries, and that a value it cannot resolve is kept and warned about (#3385). The option descriptions in
  `docs/data/` and `docs/static/schema/` come from `TfsSharedQueryProcessorOptions`.

The behaviour behind this page is in `platform/specs/tfs-object-model/shared-queries.md`.
