# Area and iteration paths

How `TfsNodeStructureTool` decides where a revision's area or iteration path lands on the target. Code:
`src/MigrationTools.Clients.TfsObjectModel/Tools/TfsNodeStructureTool.cs` (`ResolveTargetPath`, `CheckForMissingPaths`) and
`TfsNodeStructureToolOptions.cs`.

## Options

| Option | Default | Meaning |
|---|---|---|
| `RemovedPaths` | `PlaceUnderHistorical` | `PlaceUnderHistorical` or `StopRun` (the behaviour before #3509). |
| `HistoricalPath` | `Historical` | Where on the target, below the Area and Iteration roots, removed paths go. May have several levels. Ignored with `StopRun`. |
| `CreateMissingPaths` | `false` | Was `ShouldCreateMissingRevisionPaths`. Creates mapped or project-renamed paths the target lacks. |
| `CopyAllSourceNodes` | `false` | Was `ReplicateAllExistingNodes`. |
| `IncludeRootNode` | `false` | Was `MigrateRootNodes`. |

The old names are `[Obsolete]`, still bind from JSON and environment variables, and the tool logs one warning per old
name used. The six options are `bool?` so that "not set" differs from "set to false"; the configuration binder writes
every settable property back, which a plain `bool` cannot survive. The new name wins when both are set.
`TfsNodeStructureToolOptionsValidator` checks `HistoricalPath` (Azure DevOps node name rules, at most 11 levels) only
when `RemovedPaths` is `PlaceUnderHistorical`.

**The default changed**: a path no mapping matches and that is gone from the source used to stop the run; it is now
placed under `HistoricalPath`. Set `RemovedPaths` to `StopRun` for the old stop. Release notes state this.

## Resolver

`ResolveTargetPath(sourcePath, type)` returns the target user path and a kind. It reads the mappings, the options and the
source tree, never the target, so the validation (`CheckForMissingPaths`) and the save step
(`TfsWorkItemMigrationProcessor.PopulateWorkItem`) cannot disagree. Rules, in order:

1. A mapping matches: `Mapped`.
2. `RemovedPaths` is `StopRun`: `GetNewNodeName` as before (project-rename rule, or `NodePathNotAnchoredException`).
3. The first segment is not the source project name: `Historical`, full path kept after `HistoricalPath`.
4. The path is in the source tree: `ProjectRenamed`.
5. Otherwise: `Historical`, source project name dropped.

Examples (source `SrcProj`, target `TgtProj`): `SrcProj\Team A\Old` gives `TgtProj\Historical\Team A\Old`;
`OtherProj\Area51\Team` gives `TgtProj\Historical\OtherProj\Area51\Team`; `SrcProj\Historical\X` gives
`TgtProj\Historical\Historical\X`.

The source tree is read once per structure (`GetNodesXml(root, true)`), as the target tree is (#3408), and compared
without case. `GetNewNodeName` is unchanged; team settings and test plans still use it.

## Creating the nodes

`CheckForMissingPaths` finds or creates each `Historical` node on the target with no dates, whatever
`CreateMissingPaths` and `Filters` say. A path placed under `Historical` is never added to the missing list. The nodes are
created during validation, before any work item is migrated, and stay if the run later stops; the next run reuses them.
A creation failure stops the run with `MigrationRunStoppedException` naming the source path and the derived path.
`ValidateAllNodesExistOrAreMapped` logs the counts: paths placed under `Historical`, paths resolved to an existing target
node, and nodes created.

The tool ships no clean-up. An existing `Historical` node is reused as it is; the how-to tells users to check what is
under it before they delete it, and to delete it in Azure DevOps, which asks which node to move work items to.

## Proof

L0 tests `TfsNodeStructureHistoricalPathTests`, `TfsNodeStructureHistoricalCheckTests`,
`TfsNodeStructureOptionsValidatorTests` and `TfsNodeStructureOptionsBindingTests`. End-to-end scenarios
`adapters/admt/scenarios/historical-3509*`.
