# Process definition processor

`ProcessDefinitionProcessor` (`src/MigrationTools.Clients.AzureDevops.Rest/Processors/ProcessDefinitionProcessor.cs`)
copies inherited processes, their behaviors and work item types from the source organisation to the target.

## Which processes are migrated (#3454)

- `Processes` and `ProcessMaps` default to empty; an explicit `null` in the configuration is treated as empty.
- `Processes` left out, empty, or with the key `*`: every custom (inherited) source process is migrated. System
  processes are skipped, because the target cannot change them. The work item type list under `*` applies to each.
- A process named in `Processes` is always migrated, with its own work item type list, which wins over the one under
  `*`. A named process missing from the source is logged as a warning.
- `ProcessMaps` gives the target name of a source process; a process with no map keeps its source name.
- The source processes are chosen first (`ProcessSelection.Select`); the target model is then read for exactly those
  processes, each found by its target name.
- Work item types, pages, groups and controls in the model are keyed by process id and name
  (`ProcessSelection.WorkItemTypeKey`), so two processes that each have a type of the same name do not overwrite each other.
