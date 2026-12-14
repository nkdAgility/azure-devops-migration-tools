# Bug Fix: TfsWorkItemMigrationProcessor ignores WorkItemIDs

- **Slug**: bug-3388
- **Fixed**: 2026-12-14
- **Assessment**: ./assessment.md
- **Status**: partial

## Summary

Checked each item the done-checks listed against the tree: the processor reads `WorkItemIDs`, the validator rejects non-positive IDs, unit tests exist, the option description and generated docs are updated, and the `workitemids-3388` scenario files exist. No product code was changed this run. What is open is the commit state (the docs check sees only tracked changes) and the e2e run on the test orgs.

## Changes

| File | Change | Notes |
|------|--------|-------|
| none | none | Earlier runs (fix-1 to fix-5) made the code, test, docs and scenario changes; this run only verified them. |

## Verified in the tree

- `TfsWorkItemMigrationProcessor.cs:169-180`: intersects the query result with `WorkItemIDs`, warns per ID not returned, throws `MigrationRunStoppedException` when none is found.
- `TfsWorkItemMigrationProcessorOptionsValidator.cs:45-47`: rejects IDs `<= 0`.
- `SelectWorkItemsByIdTests.cs` and validator cases in `TfsWorkItemMigrationProcessorTests.cs`.
- Committed vs `origin/main`: option description, generated schema and yaml docs.
- `tools/e2e/scenarios/workitemids-3388/`: `config.json`, `config-notfound.json`, `seed.ps1`, `assert.ps1` (untracked).

## Tests Added or Updated

None this run.

## Local Verification

- `dotnet test src/MigrationTools.Clients.TfsObjectModel.Tests --no-build --filter "FullyQualifiedName~SelectWorkItemsById|FullyQualifiedName~TfsWorkItemMigrationProcessorTests"` → 15 passed, 0 failed.
- `docs-check.ps1` failure ("names `platform/specs/tfs-object-model/work-item-ids.md`, which this change does not change"): the script lists changes with `git diff`, which omits untracked files. `work-item-ids.md`, the `docs/content/.../index.md` edit, `reference-pages.md` and the scenario folder are uncommitted/untracked. Staging them was refused by the harness (needs approval), so the check was not re-run.
- Not run: the full-solution tests (the two `*_EnvironmentOverrideTest` failures in the done-checks run are order-dependent on a process environment variable, unrelated to this change), `GenerateDocs.ps1`, and the e2e scenarios.

## Deviations from Assessment

None.

## Follow-ups

- Approve `git add` and commit of: `docs/content/docs/reference/processors/tfs-workitem-migration-processor/index.md`, `platform/`, `tools/e2e/scenarios/workitemids-3388/`, `.specify/bugs/`, `specs/`; then re-run `docs-check.ps1` and `done-checks.ps1`.
- Run `Invoke-MigrationE2E.ps1` for `workitemids-3388` (happy and `config-notfound.json`) and `wicore`, on `main` and on the change (needs `az login`); report output and exit codes in the PR. The PR stays draft until then.
- Bulk Edit, Delete and Overwrite processors still ignore `WorkItemIDs`; Delete is the risky one (proposed follow-up, outside Purpose).
