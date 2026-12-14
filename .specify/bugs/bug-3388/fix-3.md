# Bug Fix: TfsWorkItemMigrationProcessor ignores WorkItemIDs

- **Slug**: bug-3388
- **Fixed**: 2026-12-10
- **Assessment**: ./assessment.md
- **Status**: partial

## Summary

The fix was already applied in earlier runs (fix-1.md, fix-2.md). This run re-checked the five listed failures against the tree: all five are stale. Nothing was changed. The build, unit tests and e2e run are still unproven because the permission layer refused `dotnet build` in this session.

## Changes

None this run. Current state, checked by reading the tree:

| Failure listed | Evidence it is already addressed |
|---|---|
| `WorkItemIDs` unread | `TfsWorkItemMigrationProcessor.cs:169-180` reads it, intersects with the WIQL result via `SelectWorkItemsById`, warns per missing ID, throws `MigrationRunStoppedException` when none is found |
| No unit tests for selection | `SelectWorkItemsByIdTests.cs` and validator cases in `TfsWorkItemMigrationProcessorTests.cs:50,62` |
| Option description and docs | `docs/.../tfs-workitem-migration-processor/index.md` modified (uncommitted, see below) |
| No e2e scenario | `tools/e2e/scenarios/workitemids-3388/` has `seed.ps1`, `config.json`, `config-notfound.json`, `assert.ps1` |
| Validator accepts non-positive IDs | `TfsWorkItemMigrationProcessorOptionsValidator.cs:45-47` rejects IDs <= 0 |

## Tests Added or Updated

None this run.

## Local Verification

- `dotnet build MigrationTools.sln`: refused by the permission layer; not run. The failure text supplied shows only warnings in the visible part; its tail is truncated.
- Unit tests, the e2e scenario on `main` and on the change, and `GenerateDocs.ps1`: not run.
- The uncommitted change to the docs reference page and the untracked `.specify/bugs/`, `.specify/gates/` and `tools/e2e/scenarios/workitemids-3388/` are not committed, so the draft PR is incomplete.

## Deviations from Assessment

None.

## Follow-ups

- Operator: allow `dotnet build` / `dotnet test` and the e2e harness, or run them. Then read `.specify/reviews/check-done-failures.md` past the truncated build log for the real failure.
- Commit and push the docs page, the e2e scenario and the item record; keep the PR draft until then.
- Earlier note stands: the two L1 env-override test failures need a comparison against `main`.
- Operator decision outstanding from fix-2.md: add `platform/specs/**` to the item's paths, or accept "Docs unchanged" lines.
- Bulk Edit, Delete and Overwrite processors still ignore `WorkItemIDs`; Delete is the risky one.
