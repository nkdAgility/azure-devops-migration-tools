# Choosing work items by ID

How `TfsWorkItemMigrationProcessor` uses `WorkItemIDs`. Code:
`src/MigrationTools.Clients.TfsObjectModel/Processors/TfsWorkItemMigrationProcessor.cs` (`SelectWorkItemsById`).

## Selection

- **`WorkItemIDs` empty or not set**: every work item `WIQLQuery` returns is migrated, as before.
- **`WorkItemIDs` set**: the result is the intersection of the IDs and the `WIQLQuery` result. The query still limits the
  project and work item types, so an ID from another project or an excluded type is not migrated. The query's order
  (`ChangedDate`) is kept.
- **A listed ID the query did not return** is logged as a warning naming the ID.
- **None of the listed IDs returned** stops the run with `MigrationRunStoppedException` and nothing is migrated, so a
  mistyped ID never looks like success.
- **A non-positive ID** is rejected by `TfsWorkItemMigrationProcessorOptionsValidator`.

The filter runs on the IDs the query returned, not on a WIQL `IN (...)` clause, so a long list does not hit WIQL length
limits.

Not covered: `TfsWorkItemBulkEditProcessor`, `TfsWorkItemDeleteProcessor` and `TfsWorkItemOverwriteProcessor` declare the
same option and still ignore it.

## Proof

Unit tests `SelectWorkItemsByIdTests` and the validator cases in `TfsWorkItemMigrationProcessorTests`. End-to-end
scenario `adapters/admt/scenarios/workitemids-3388` (see `platform/specs/e2e-harness/scenarios.md`).
