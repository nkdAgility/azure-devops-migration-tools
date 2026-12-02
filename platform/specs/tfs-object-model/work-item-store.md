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
  (`%LOCALAPPDATA%\Microsoft\Azure DevOps`) has grown since setup began. Growth over **20 GB** stops it at once.
- Either limit stops the run with a `MigrationRunStoppedException` naming the organisation and saying that its project
  metadata kept changing while it loaded, so the run exits with a failure instead of hanging. Stop whatever is changing
  the organisation's teams, areas, iterations or project properties, then run the migration again.
- The limits are fixed in the code, not configuration. A store that connects returns at once: nothing is added to a
  normal run.
- An error from the store itself surfaces as before.

Unit tests: `src/MigrationTools.Clients.TfsObjectModel.Tests/Clients/WorkItemStoreSetupGuardTests.cs`.
