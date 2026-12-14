# Bug Fix: TfsWorkItemMigrationProcessor ignores WorkItemIDs

- **Slug**: bug-3388
- **Fixed**: 2026-12-14
- **Assessment**: ./assessment.md
- **Status**: partial

## Summary

The code, tests, option description and generated docs for `WorkItemIDs` were already in the tree (fix-1 to fix-4). This run added the platform specs that `docs-check.ps1` asked for and named them on the item. The e2e run on the test orgs is still not done.

## Changes

| File | Change | Notes |
|------|--------|-------|
| `platform/specs/tfs-object-model/work-item-ids.md` | added | Describes the intersection with `WIQLQuery`, warning per missing ID, stop when none found, non-positive IDs rejected. |
| `platform/specs/docs-site/reference-pages.md` | modified | New "Work item IDs" section pointing at the reference page and option description. |
| `specs/3388-workitemids-ignored/item.md` | modified | Added `## Docs updated` naming both docs (an addition the docs check requires; the approved spec text is unchanged). |

## Tests Added or Updated

None this run. Existing: `SelectWorkItemsByIdTests`, validator cases in `TfsWorkItemMigrationProcessorTests`.

## Local Verification

- `dotnet test src/MigrationTools.Tests --no-build --filter Name~EnvironmentOverrideTest` → 1 passed in isolation. The two `*_EnvironmentOverrideTest` failures in the done-checks run are order-dependent (they set `MigrationTools__Endpoints__Source__Token` in the process environment) and not touched by this change. Not yet compared against `main` in a full run.
- Not run: `docs-check.ps1` (the harness refused it without approval), `GenerateDocs.ps1`, the e2e scenarios.

## Deviations from Assessment

None.

## Follow-ups

- Run `docs-check.ps1` and `done-checks.ps1` again.
- Run `Invoke-MigrationE2E.ps1` for `workitemids-3388` (happy and `config-notfound.json`) and `wicore` on `main` and on the change (needs `az login`); report output and exit codes in the PR.
- Commit the docs page, platform specs, `.specify/bugs/`, `.specify/gates/` and `tools/e2e/scenarios/workitemids-3388/`; the PR stays draft until then.
- Bulk Edit, Delete and Overwrite processors still ignore `WorkItemIDs`; Delete is the risky one (proposed follow-up, outside Purpose).
