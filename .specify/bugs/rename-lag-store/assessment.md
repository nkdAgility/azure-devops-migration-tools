# Bug Assessment: e2e pool hands out a renamed project before the tool's work item store lists it

- **Slug**: rename-lag-store
- **Created**: 2026-11-29
- **Source**: https://github.com/nkdAgility/azure-devops-migration-tools/issues/3366 (host: github.com, allowlisted)
- **Verdict**: valid
- **Severity**: medium (harness only: proofs fail intermittently and must be rerun; no customer migration is affected)

## Report (summarized)

#3366: a proof migration on a freshly renamed pool project still sometimes stops at start-up with "The configured project does not exist in the collection" (FTL, exit 1), even with #3356 merged. Seen in #3258 on 3760f4f9 (16:26, longrun-3305), and earlier in identity, sharedsteps, statefields3270 and tags.

## Symptom

The harness renames a pool project, its REST and WIQL waits pass, and the migration then cannot find the project by its new name. Expected: a scenario gets the project only once the tool can open it by that name.

## Reproduction

1. Run a full parallel proof (as #3258 does) on main. → Intermittently, a scenario's migration exits 1 with the FTL above. The tool's "Valid options" log line lists old `amte2e-pool-NN` names and bare-GUID names but not the new name (longrun-3305, logs\20261129162638\migration-errors20261129.log).
2. Single takes on a quiet pool (4 tries, probe started right after New-E2EProject): the store listed the name each time. The lag shows only under load. [NEEDS CLARIFICATION: none; intermittent by nature]

## Suspected Code Paths

- `src/MigrationTools.Clients.TfsObjectModel/Clients/TfsWorkItemMigrationClient.cs:292` (GetProject): looks the name up in `Store.Projects` of the object-model `WorkItemStore`; this is the call that fails.
- `tools/e2e/E2EAzDo.psm1:186-216` (New-E2EProject, Wait-E2EProjectInHierarchy): waits on REST classification nodes and REST WIQL, neither of which reads the object model's project list.

## Root Cause Hypothesis

The object model's project list comes from the work item tracking metadata, held in a metadata cache under %LOCALAPPDATA%\Microsoft\Azure DevOps\11.0\Cache and kept in step with the server incrementally. After a rename it can trail the REST project service that WIQL resolves names against, so the harness's REST checks pass while the store still has the old list. Confidence: high that the store is what lags (the failing log shows its stale list); medium on which layer (server metadata or local cache). The fix below does not depend on which.

## Proposed Remediation

**Preferred**: wait on what the tool reads. Add `tools/e2e/StoreProbe/` with a small net472 console (outside the solution, central package versions) that opens `new WorkItemStore(collection, WorkItemStoreFlags.BypassRules)` exactly as the tool does and exits 0 if `Projects` lists the name, 3 if not, 2 on error. It signs in with `AMT_TEST_PAT` if set, else an az login token passed through an environment variable (never on the command line, never printed). The harness builds it once per machine on demand (into a short temp path, rebuilt when its source changes). `Wait-E2EProjectInHierarchy` keeps the WIQL wait and then runs the probe in a fresh process each try until it exits 0, failing with a clear message after the same limit (about two minutes). The source org is checked for source projects and the target org for target projects, as now. E2EPool.ps1 is not touched.

**Alternatives**:
- Retry the migration in the harness when it exits with this message: hides the cause and costs a full tool start each time; rejected.
- Load the object model in PowerShell: PowerShell 7 cannot (TypeLoadException on System.Diagnostics.Eventing.EventProvider), and the harness runs on PowerShell 7; rejected.
- Retry or refresh inside the tool's GetProject: changes product behaviour for a harness problem; out of scope (no production change for this).

**Files likely to change**:
- `tools/e2e/StoreProbe/StoreProbe.csproj`, `tools/e2e/StoreProbe/Program.cs` (new)
- `tools/e2e/E2EAzDo.psm1` (the probe build and call, used by Wait-E2EProjectInHierarchy)
- `tools/e2e/E2EPool.Tests.ps1` (Pester)
- `platform/specs/architecture.md` (pool paragraph: the wait on the work item store)

**Tests to add or update**:
- Pester: the wait returns once the probe exits 0; retries while it exits 3; fails with the "work item store still did not know it" message after the limit; an error exit 2 is retried then reported; the probe is never called before the WIQL wait passes. The probe call is one mocked function, so no test touches Azure DevOps.
- End to end: a full parallel proof (the #3258 scenario set) on main and on the change; the change must show no "does not exist in the collection" failure, and the harness log shows the store wait.

## Risks & Considerations

- Each take costs one store load (a few seconds; the metadata download for an org with about 60 projects).
- The probe needs the .NET Framework 4.7.2 targeting pack, which ConsoleFull already needs; CI's Pester job (windows-latest) mocks it and never builds it.
- The lag is intermittent, so the end-to-end proof shows absence of the failure over a run, not a forced reproduction.

## Open Questions

- None for the fix. Martin approves the assessment.
