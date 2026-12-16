---
applyTo: "docs/content/docs/reference/tools/tfsnodestructuretool/index.md,docs/content/docs/how-to/creating-iteration-and-area-maps/index.md"
---

# TFS Node Structure Tool pages

What the reference page and the area and iteration maps how-to must say, so they match
`platform/specs/tfs-object-model/area-and-iteration-paths.md`.

- Paths that are gone from the source project (deleted, renamed, or from another project) and that no mapping matches
  are placed under `HistoricalPath` (default `Historical`) by default, with a worked example for a source path and for
  another project's path.
- A path still in the source project is never placed under `Historical`; the pages say how such a path is created
  (`CreateMissingPaths`, `CopyAllSourceNodes`) or mapped.
- `"RemovedPaths": "StopRun"` restores the earlier stop.
- Deleting `Historical` is a step in Azure DevOps, which asks where to move its work items; the pages warn readers to
  check what is under an existing `Historical` node first.
- Examples use the new option names; a table lists the old names (`ShouldCreateMissingRevisionPaths`,
  `ReplicateAllExistingNodes`, `MigrateRootNodes`), which still work with a warning.
- The generated data file, `docs/data/classes/reference.tools.tfsnodestructuretool.yaml`, comes from
  `GenerateDocs.ps1` and is never edited by hand.
