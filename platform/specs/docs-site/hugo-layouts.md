# Hugo layouts

The docs site is built by Hugo from `docs/`, with templates in `docs/layouts/`. The docs job in
`.github/workflows/main.yml` installs Hugo with `hugo-version: "latest"`, so every new Hugo release
reaches the build as soon as it ships.

The layouts use no deprecated Hugo API. A build on the newest Hugo at `--logLevel info` reports no
`deprecated` line. The current forms are:

| Use | Current form | Replaced |
|---|---|---|
| Data files in `docs/data/` | `hugo.Data` | `.Site.Data` (removed in Hugo 0.171) |
| Page language code | `.Language.Locale` | `.Language.LanguageCode` |
| Text direction | `.Language.Direction` | `.Language.LanguageDirection` |
| A page's `description` front matter | `.Description` | `.Params.description` |

`.Site.Params.description` is the site's own parameter, not page front matter, and is current.

When a new Hugo release deprecates something these layouts use, the layouts are changed to the
current form; the Hugo version is not held back.

## Configuration wizard page

The `config-wizard` layout passes only the schema URL to the wizard (`window.migrationToolsData = { schemaURL }`); the wizard builds itself from the configuration schema and reads no `hugo.Data`. The page is published when `params.features.configWizard` is true, which it is in every environment.
