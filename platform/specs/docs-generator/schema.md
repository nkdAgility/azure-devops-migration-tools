---
applyTo: "src/MigrationTools.ConsoleDataGenerator/**"
---
# Docs generator: JSON schema

`GenerateDocs.ps1` runs `MigrationTools.ConsoleDataGenerator`, which writes the reference YAML under `docs/data/classes/`
and the JSON schemas under `docs/static/schema/`.

- **Deprecated options.** An options property marked `[Obsolete]` is an old option name the tool still accepts. Its
  property schema carries `"deprecated": true`, so editors flag it, and its description names the new option (#3509).
  The flag is written to the schema only, not to the reference YAML.
- **Null.** A string, list, dictionary or object option, or a Nullable value, also accepts `null` in the schema, as the
  runtime does.
