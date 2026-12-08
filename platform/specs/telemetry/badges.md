# Telemetry badges

The README's Metrics badges are served by the Azure Function app `MigrationToolsTelemetery` (`src/MigrationTools.Telemetery/`). They show what the tool has reported about the work items it migrated.

## Where the data goes

1. The tool emits `work_items_processed_total`, `work_item_processing_duration`, `work_item_revisions` and `work_item_revisions_total` (`src/MigrationTools/Services/WorkItemMetrics.cs`). It exports them with the Azure Monitor exporter to a connection string hard-coded in `src/MigrationTools/Services/ActivitySourceProvider.cs`: the Application Insights resource `MigrationTool16` (app id `4dd8f684-2f91-48ac-974f-dc898b686786`).
2. `MigrationTool16` (resource group `MigrationTools`, subscription `nkdAgility-PayAsYouGo`) is workspace-based. It stores its data in the Log Analytics workspace `MigrationTools-logs`, in the same resource group.
3. The function reads it back through `https://api.applicationinsights.io/v1/apps/{APP_INSIGHTS_APP_ID}/query`, authenticated with `APP_INSIGHTS_API_KEY`. Both are app settings on the function app, set in Azure, not in the repo. `APP_INSIGHTS_APP_ID` must be `MigrationTool16`'s app id.

## What a badge means

- A value: the query succeeded and found data.
- "No Data" (HTTP 200): the query succeeded but returned no rows, a zero total, or (for a badge asked for a version) no row for that version. Check that `MigrationTool16` is still linked to a live workspace and that `APP_INSIGHTS_APP_ID` names it.
- HTTP 400: a setting is missing or the query failed, for example an invalid API key.

## Deploying

`.github/workflows/MigrationToolsTelemetery.yml` builds and deploys the function on a push to `main` that changes `src/MigrationTools.Telemetery/**` or the workflow itself. It deploys with the publish profile in the `MigrationToolsTelemetery_3736` repository secret. The app settings above are not deployed by it.
