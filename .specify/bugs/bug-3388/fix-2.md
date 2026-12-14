# Bug Fix: TfsWorkItemMigrationProcessor ignores WorkItemIDs

- **Slug**: bug-3388
- **Fixed**: 2026-12-10
- **Assessment**: ./assessment.md
- **Status**: partial

## Summary

The fix is in place (51e48217, e2e scenario added in fix-1). The listed failures about unread `WorkItemIDs`, missing unit tests, missing scenario, and non-positive IDs are stale: `TfsWorkItemMigrationProcessor.cs:169-180` reads the option, `SelectWorkItemsByIdTests` and validator tests exist, `workitemids-3388` exists, and the validator rejects IDs <= 0. This run added the reference-page prose; the `platform/specs` docs are blocked (below).

## Changes

| File | Change | Notes |
|------|--------|-------|
| `docs/content/docs/reference/processors/tfs-workitem-migration-processor/index.md` | modified | new "Migrating a chosen set with WorkItemIDs" section |

## Tests Added or Updated

None this run (see fix-1.md).

## Local Verification

- `dotnet test` and `dotnet build` were refused by the permission layer in this session; nothing was run.
- The done-checks log shows two failing L1 tests, `EndpointRegistrationExtensions_EnvironmentOverrideTest` and `TfsWorkItemEndPoint_EnvironmentOverrideTest` ("Endpoint not found"). Both build endpoints from environment variables, touch no code this change edits, and were not compared against `main`.
- The e2e scenario is still unrun on `main` and on the change.

## Deviations from Assessment

None in the fix. Docs-check also requires `platform/specs/` updates for `tfs-object-model`, `e2e-harness` and `docs-site`, which the assessment did not list and which are outside the item's `paths`. The write was refused, so nothing was added there.

## Follow-ups

- Operator: add `platform/specs/**` to the item's scope, or accept "Docs unchanged" lines in the spec. Drafted text: a new `platform/specs/tfs-object-model/work-item-selection.md` (intersection, warning, stop when none, validator, other three processors still ignore it), a "Choosing work items by ID" section in `platform/specs/docs-site/reference-pages.md`, and a `workitemids-3388` entry in `platform/specs/e2e-harness/scenarios.md`. Then add the `## Docs updated` lines to `item.md`.
- Run the build and unit tests, check whether the two env-override failures also fail on `main`, then run the e2e scenario on `main` and on this branch.
- Bulk Edit, Delete and Overwrite processors still ignore `WorkItemIDs`; Delete is the risky one.
