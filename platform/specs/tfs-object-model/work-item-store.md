# Work item store setup

The TFS object model client opens a `WorkItemStore` for each endpoint (`TfsWorkItemMigrationClient.GetWorkItemStore`
and `GenericTfsEndpoint.GetWorkItemStore`). Setting it up downloads the organisation's project metadata (teams, areas,
iterations and project properties) into the local cache, `%LOCALAPPDATA%\Microsoft\Azure DevOps\<version>\Cache`.

## Setup is guarded (#3393)

If that metadata keeps changing while the store loads, the object model downloads it again and again: setup never
finishes, the run shows no message, and the cache grows until the disk is full (186 GB in 90 minutes on 2026-12-02,
while e2e pool leases were stored as teams). So both call sites set the store up through `WorkItemStoreSetupGuard`
(`src/MigrationTools.Clients.TfsObjectModel/Clients/WorkItemStoreSetupGuard.cs`):

- It logs `Work item store setup started for <organisation>` and `Work item store setup finished for <organisation> in
  <elapsed>`, so a slow setup can be seen in the log.
- It waits for setup for at most **10 minutes**, and checks every 15 seconds how much the local Azure DevOps cache
  has grown since setup began. Growth over **20 GB** stops it at once. The folder measured is the run's own cache folder
  when `MigrationTools:ObjectModelCacheDirectory` is set, else the shared `%LOCALAPPDATA%\Microsoft\Azure DevOps`.
- Either limit stops the run with a `MigrationRunStoppedException` naming the organisation and saying that its project
  metadata kept changing while it loaded, so the run exits with a failure instead of hanging. Stop whatever is changing
  the organisation's teams, areas, iterations or project properties, then run the migration again.
- The limits are fixed in the code, not configuration. A store that connects returns at once: nothing is added to a
  normal run.
- An error from the store itself surfaces as before.

Unit tests: `src/MigrationTools.Clients.TfsObjectModel.Tests/Clients/WorkItemStoreSetupGuardTests.cs`.

## A run can have its own cache folder (#3418)

By default the cache folder, `%LOCALAPPDATA%\Microsoft\Azure DevOps\11.0`, is shared by every process of the user and
never cleared: one run's growth counts against another's limit, and when the client cannot open its cache it deletes
the whole folder for everyone. The setting `MigrationTools:ObjectModelCacheDirectory` (environment variable
`MigrationTools__ObjectModelCacheDirectory`) names a folder that replaces `...\Azure DevOps\11.0` for the process
(`ObjectModelCacheLocation`, applied first in `AddMigrationToolServicesForClientAzureDevOpsObjectModel`, before any
endpoint connects: some client caches copy the path into static fields on first use). It is set once per process,
created if missing, and named in the log; a folder that cannot be created stops start-up with a message naming the
setting. Unset, nothing changes. Folders of other client libraries (`12.0`) are not moved. The tool never deletes the
folder; its owner does (the e2e harness and the test assembly do, see `platform/specs/e2e-harness/cleanup.md`).
User docs: `docs/content/docs/how-to/use-a-separate-object-model-cache/index.md`. Unit tests:
`src/MigrationTools.Clients.TfsObjectModel.Tests/Clients/ObjectModelCacheLocationTests.cs`.
