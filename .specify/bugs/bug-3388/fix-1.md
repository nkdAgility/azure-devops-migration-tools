# Bug Fix: TfsWorkItemMigrationProcessor ignores WorkItemIDs

- **Slug**: bug-3388
- **Fixed**: 2026-12-10
- **Assessment**: ./assessment.md
- **Status**: partial

## Summary

`WorkItemIDs` now narrows the `WIQLQuery` result (intersection). Code, validator, option description, docs and unit tests were already committed in 51e48217; this run added the e2e scenario `workitemids-3388`. Tests, the build and the e2e runs were not executed (see Local Verification).

## Changes

| File | Change | Notes |
|------|--------|-------|
| `src/MigrationTools.Clients.TfsObjectModel/Processors/TfsWorkItemMigrationProcessor.cs` | modified (51e48217) | `SelectWorkItemsById` filters the query result; warns per listed ID not returned; throws `MigrationRunStoppedException` if none found; null/empty unchanged |
| `.../TfsWorkItemMigrationProcessorOptions.cs` | modified (51e48217) | description says how it combines with `WIQLQuery` |
| `.../TfsWorkItemMigrationProcessorOptionsValidator.cs` | modified (51e48217) | rejects IDs <= 0 |
| `docs/data/classes/reference.processors.tfsworkitemmigrationprocessor.yaml`, `docs/static/schema/*` | regenerated (51e48217) | |
| `src/MigrationTools.Clients.TfsObjectModel.Tests/Processors/SelectWorkItemsByIdTests.cs`, `TfsWorkItemMigrationProcessorTests.cs` | added tests (51e48217) | selection and validator cases |
| `tools/e2e/scenarios/workitemids-3388/{config,config-notfound}.json, seed.ps1, assert.ps1` | added (this run) | happy path and not-found path |

## Tests Added or Updated

- `SelectWorkItemsByIdTests`: keeps listed IDs in query order; reports IDs the query did not return (duplicates collapsed); none found returns empty.
- `TfsWorkItemMigrationProcessorTests`: validator cases for `WorkItemIDs`.

## Local Verification

- `dotnet test` was refused by the permission layer in this non-interactive session, so the build and unit tests were **not run** in this run.
- The e2e scenario was **not run** on `main` or on the change (needs `az login`, the test orgs and a built `MigrationTools.ConsoleFull`).
- The scenario takes the seeded IDs through env vars (printed by `seed.ps1`: `MigrationTools__Processors__0__WorkItemIDs__0/1/2`), because the IDs are not known until seeding. That env-var binding of a processor array is unproven; if the tool does not honour it, the scenario must generate its config instead.

## Deviations from Assessment

None in the fix. The scenario puts the not-found check in the same `assert.ps1` (the target of `config-notfound.json` must have zero items); the exit codes (0 for `config.json`, non-zero for `config-notfound.json`) are checked by the caller.

## Follow-ups

- Build, run the unit tests, then run `seed.ps1`, `config.json` and `assert.ps1`, and `config-notfound.json`, on `main` and on this branch; report output and exit codes in the PR.
- Bulk Edit, Delete and Overwrite processors still ignore `WorkItemIDs` (outside this Purpose); Delete is the risky one.
