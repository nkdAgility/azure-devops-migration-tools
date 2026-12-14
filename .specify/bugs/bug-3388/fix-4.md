# Bug Fix: TfsWorkItemMigrationProcessor ignores WorkItemIDs

- **Slug**: bug-3388
- **Fixed**: 2026-12-14
- **Assessment**: ./assessment.md
- **Status**: partial

## Summary

All five listed failures are already addressed in the tree (earlier runs: fix-1/2/3.md); nothing was changed this run. Build and the 15 relevant unit tests now pass; the e2e run on the test orgs is still not done.

## Changes

None this run. Current state:

| Failure | Where addressed |
|---|---|
| `WorkItemIDs` unread | `TfsWorkItemMigrationProcessor.cs` intersects with the WIQL result (`SelectWorkItemsById`), warns per missing ID, stops the run when none found |
| No unit tests | `SelectWorkItemsByIdTests.cs`; validator cases in `TfsWorkItemMigrationProcessorTests.cs` |
| Description and docs | Option description updated; docs reference page, YAML and schemas updated (reference page change is uncommitted) |
| No e2e scenario | `tools/e2e/scenarios/workitemids-3388/` (`seed.ps1`, `config.json`, `config-notfound.json`, `assert.ps1`), untracked |
| Non-positive IDs accepted | `TfsWorkItemMigrationProcessorOptionsValidator.cs` rejects IDs <= 0 |

## Tests Added or Updated

- `SelectWorkItemsByIdTests` — keeps listed IDs, null/empty keeps all, missing IDs warned, none found fails.
- `TfsWorkItemMigrationProcessorTests` — validator rejects non-positive IDs.

## Local Verification

- `dotnet build src/MigrationTools.Clients.TfsObjectModel.Tests` → 0 errors, 63 warnings.
- `dotnet test ... --filter SelectWorkItemsById|TfsWorkItemMigrationProcessorTests` → 15 passed, 0 failed.
- Not run: `GenerateDocs.ps1` this run, e2e scenario on `main` and on the change (needs `az login`, test orgs).

## Deviations from Assessment

None.

## Follow-ups

- Run `Invoke-MigrationE2E.ps1` for `workitemids-3388` (happy and not-found configs) and `wicore` on `main` and on the change; report output and exit codes in the PR.
- Commit the docs page, `.specify/bugs/`, `.specify/gates/` and the e2e scenario; PR stays draft until then.
- Two L1 env-override test failures noted earlier still need comparing against `main`.
- Bulk Edit, Delete and Overwrite processors still ignore `WorkItemIDs`; Delete is the risky one (proposed follow-up, outside Purpose).
