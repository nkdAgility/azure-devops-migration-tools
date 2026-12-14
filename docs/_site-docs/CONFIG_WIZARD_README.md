# Configuration Wizard

The wizard at `/docs/config/config-wizard/` builds a migration configuration in the browser. It is on in
every environment (`params.features.configWizard: true` in `docs/hugo*.yaml`).

## Source of truth: the schema

The wizard builds itself only from `docs/static/schema/configuration.schema.json`, so it always uses
the schema's names, casing and terms. There is no `hugo.Data` fallback and no hard-coded list of
endpoints, processors or options. If the schema cannot be loaded, the wizard shows an error and stops.

- Endpoint types: `MigrationTools.Endpoints.additionalProperties.anyOf`
- Processor types: `MigrationTools.Processors.items.anyOf`
- Each type's `title`, `properties`, `required`, `default` and `description` drive its form; the
  discriminator (`EndpointType`/`ProcessorType`) is written from the title.
- Enum patterns (e.g. `AuthenticationMode`) become selects; booleans checkboxes; numbers number inputs;
  arrays and dictionaries JSON text areas; `IEndpoint` references a select of your endpoint names.

Code: `docs/static/js/config-wizard.js`; page layout: `docs/layouts/config-wizard.html`.

## Steps

1. **Migration type**: Work Items (`TfsTeamProjectEndpoint` + `TfsWorkItemMigrationProcessor`),
   Pipelines (`AzureDevOpsEndpoint` + `AzureDevOpsPipelineProcessor`) or Custom. A preset is offered
   only when both its types are in the schema; endpoint names come from the processor's
   `SourceName`/`TargetName` defaults.
2. **Endpoints**: required fields first, optional ones under "More options". Custom adds any number
   of named endpoints of any type.
3. **Processors**: options for each processor; Custom adds any processor.
4. **Field mapping**: not offered. The schema's field maps lack `FieldMapType`, which the tool needs,
   so users add field maps to the file themselves.
5. **Advanced**: log level, `Version`, `UserAgentLabel`.
6. **Review**: copy or download the JSON.

Each step is validated against the schema's `required` lists before moving on.

## Known limits

- The schema has no endpoint–processor compatibility data, so Custom lists every endpoint; the tool
  reports an unsuitable one when it runs.
- Field maps return when the schema generator writes `FieldMapType`.
