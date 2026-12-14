# Bug Assessment: TfsWorkItemMigrationProcessor ignores WorkItemIDs

- **Slug**: bug-3388
- **Created**: 2026-12-09
- **Source**: GitHub issue #3388 (nkdAgility/azure-devops-migration-tools), host `github.com`, policy branch: allowlisted (fetched via `gh`)
- **Verdict**: valid
- **Severity**: medium

## Report (summarized)

`TfsWorkItemMigrationProcessorOptions.WorkItemIDs` is documented as "A list of work items to import" (`TfsWorkItemMigrationProcessorOptions.cs:84-89`), but nothing in `src/` reads it. The processor migrates whatever `WIQLQuery` returns. Discussion #957 tells people to use it to migrate a chosen set. Expected: either `WorkItemIDs` limits the migration, or the option is removed and docs regenerated with `GenerateDocs.ps1`. Labels: bug, WorkItem Processor. No comments.

## Symptom

Setting `WorkItemIDs` has no effect; the whole `WIQLQuery` result is migrated. Expected: only the listed work items migrate.

## Reproduction

1. Seed several work items in a scratch project in `nkdagility-adomt-source`.
2. Run `tools/e2e/Invoke-MigrationE2E.ps1 -Config <scenario.json>` with `TfsWorkItemMigrationProcessor`, the default `WIQLQuery`, and `WorkItemIDs: [<two IDs>]`.
3. Observe all seeded items migrate.

(settled in the approved spec, specs/3388-workitemids-ignored/item.md)

## Suspected Code Paths

- `src/MigrationTools.Clients.TfsObjectModel/Processors/TfsWorkItemMigrationProcessor.cs:163` — the only selection is `Source.WorkItems.GetWorkItems(Options.WIQLQuery)`; `WorkItemIDs` is never consulted.
- `src/MigrationTools.Clients.TfsObjectModel/Processors/TfsWorkItemMigrationProcessorOptions.cs:89` — declaration only.
- `src/MigrationTools/_EngineV1/Configuration/IWorkItemProcessorConfig.cs:10` — interface declaration, no consumer.
- Same dead option in `TfsWorkItemBulkEditProcessorOptions.cs:33`, `TfsWorkItemDeleteProcessorOptions.cs:33`, `TfsWorkItemOverwriteProcessorOptions.cs:17` (outside this item's Purpose).

## Root Cause Hypothesis

The option was carried over from an older config model and its consumer was removed or never wired up; the processor only ever uses the WIQL result. Confidence: high (static evidence; no reads anywhere in `src/`).

## Proposed Remediation

**Preferred**: Implement as an intersection with `WIQLQuery` (the query still defines project and type; the IDs narrow it, so IDs from another project cannot leak in). When `WorkItemIDs` is non-empty, filter the query result to those IDs, log a warning naming each listed ID the query did not return, and fail the run if none is found. Null or empty behaves as today. Preferably filter the returned IDs before work items are loaded, to avoid fetching everything and to avoid WIQL `IN (...)` size limits. Update the option description to say how it combines with `WIQLQuery`, and regenerate docs with `GenerateDocs.ps1`.

**Alternatives**:
- Remove the option: simplest, but breaks configs that set it and contradicts discussion #957.
- Append `AND [System.Id] IN (...)` to the WIQL: fragile with query parsing and `ORDER BY`, and hits query length limits.
- IDs replace the WIQL: silently discards a required query.

**Files likely to change**:
- `src/MigrationTools.Clients.TfsObjectModel/Processors/TfsWorkItemMigrationProcessor.cs`
- `src/MigrationTools.Clients.TfsObjectModel/Processors/TfsWorkItemMigrationProcessorOptions.cs`
- `src/MigrationTools.Clients.TfsObjectModel/Processors/TfsWorkItemMigrationProcessorOptionsValidator.cs` (reject non-positive IDs)
- generated docs under `docs/`; unit tests; e2e scenario `workitemids-3388`

**Tests to add or update**:
- Unit: filter keeps only listed IDs; null/empty keeps all; IDs missing from the query are warned; none found fails.
- E2E: `wicore` unchanged; `workitemids-3388` migrates exactly the listed items; failure path with a non-existent ID exits non-zero and migrates nothing. Run on `main` and on the change.

## Risks & Considerations

- Behaviour change: configs that already set `WorkItemIDs` (samples `configuration-default.json`, `configuration3-default.json`, `appsettings.json`) will start narrowing; any non-empty sample value would now take effect.
- Bulk Edit, Delete and Overwrite processors declare the same dead option; Delete is the dangerous one (narrow delete expected, whole query deleted). Propose as a follow-up, outside this Purpose.
- Ordering stays `ChangedDate`; parent/child and link handling unaffected.

## Open Questions

- (settled in the approved spec, specs/3388-workitemids-ignored/item.md)
- (settled in the approved spec, specs/3388-workitemids-ignored/item.md)
