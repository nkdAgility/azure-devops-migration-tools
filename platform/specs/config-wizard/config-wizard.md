# Configuration wizard

The wizard at `/docs/config/config-wizard/` (`docs/static/js/config-wizard.js`, layout
`docs/layouts/config-wizard.html`) builds a migration configuration in the browser. It is on in every
environment (`params.features.configWizard: true`).

## Rules

- The wizard builds itself only from `docs/static/schema/configuration.schema.json`, so it always uses the
  schema's names, casing and terms. No `hugo.Data` fallback and no hard-coded type or option names.
- If the schema cannot be loaded, the wizard shows an error and offers nothing.
- Endpoint types come from `MigrationTools.Endpoints.additionalProperties.anyOf`, processors from
  `MigrationTools.Processors.items.anyOf`. Each type's `title` is written as its `EndpointType`/`ProcessorType`;
  its `properties`, `required`, `default` and enum patterns drive the form and validation.
- Presets (Work Items: `TfsTeamProjectEndpoint` + `TfsWorkItemMigrationProcessor`; Pipelines:
  `AzureDevOpsEndpoint` + `AzureDevOpsPipelineProcessor`) are offered only when both types are in the schema.
  Custom is always offered and lists every endpoint (the schema has no compatibility data).
- Field maps are not offered while the schema's field maps lack `FieldMapType`, which the tool needs.
- A generated configuration must run with `devopsmigration execute`; changes are proved end to end on the
  test organisations.
