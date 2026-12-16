# Shared queries

How `TfsSharedQueryProcessor` rewrites the WIQL of each shared query for the target. Code:
`src/MigrationTools.Clients.TfsObjectModel/Processors/TfsSharedQueryProcessor.cs` and
`Processors/Infrastructure/` (`SharedQueryWiqlRewriter`, `WiqlLiteralTokenizer`, `QueryLiteralResolver`).

There is no query-specific mapping option. Paths follow `TfsNodeStructureTool` through `ResolveTargetPath`, the same
resolver work items use (see [area-and-iteration-paths.md](area-and-iteration-paths.md)); values follow the
`FieldValueMap` entries of `FieldMappingTool`. Before the first query the processor calls
`TfsNodeStructureTool.PrepareForQueries`, so it works when run without a work item processor; state set by an earlier
work item processor is kept.

## Forms rewritten

Field names bracketed or bare, keywords in any case. Only quoted string literals are sites.

| Form | Example | With area map `Team A`→`Squad A` / state map `Doing`→`Active` |
|---|---|---|
| `=` | `[System.AreaPath] = 'Src\Team A'` | `= 'Tgt\Squad A'` |
| `<>` | `[System.AreaPath] <> 'Src\Team A'` | `<> 'Tgt\Squad A'` |
| `UNDER` / `NOT UNDER` | `[System.AreaPath] UNDER 'Src\Team A'` | `UNDER 'Tgt\Squad A'` |
| `IN` / `NOT IN` | `System.State IN ('Doing','Done')` | each entry mapped; duplicates removed, first position kept |
| `EVER` / `WAS EVER` | `[System.State] WAS EVER 'Doing'` | `WAS EVER 'Active'` |

`System.AreaPath` and `System.IterationPath` use the node structure mappings; every other field uses a `FieldValueMap`
whose `sourceField` is that field. Value lookup is case-sensitive, as for work items; field names are not. When
`targetField` differs from `sourceField`, only the literal is mapped and an information line says so.

## Never changed

`@Me`, `@Today`, `@CurrentIteration`, `@TeamAreas` and other macros; `[A] = [B]` field references; unquoted literals;
`ORDER BY`, `ASOF`, `MODE`; the field names themselves (except through `SourceToTargetFieldMappings`).

## Per-literal outcomes

| Situation | Literal | Log | Counts toward summary |
|---|---|---|---|
| mapped | replaced | debug | no |
| path the work items place under `Historical` | the same target path as work items | warning: query, source and target path | no |
| no mapping / resolver cannot resolve | kept | warning: query, field, literal | yes |
| value not in map, no default | kept | none | no |
| value not in map, default set, positive form | default | information | no |
| value not in map, default set, negative form (`<>`, `NOT IN`, `NOT UNDER`) | kept | warning | yes |
| per-type maps disagree, query names no type | kept | warning: maps conflict | yes |
| query cannot be tokenised | literals not mapped; project and team rewrite as before | warning | yes |

Per-type maps: a query that compares `System.WorkItemType` with one or more types uses the maps for those types and
`*`; otherwise all maps for the field must agree. None of these outcomes fail the run or change the exit code.

## Ordering guarantees

1. Each original literal is resolved before the project-name swap and the project prefix.
2. `PrefixProjectToNodes` adds the project once per path.
3. Team macro handling (#2705) and `SourceToTargetFieldMappings` run as before, on text outside rewritten literals.
4. REST and object model paths call the same rewrite, so they give identical WIQL for identical stored text (team
   macro mapping stays REST only).
5. With no mappings configured, output is byte-identical to the release before this change.

## Summary line

`Queries with unresolved paths or values: {n}` is logged with `Queries Found / Skipped / Migrated / Failed`; `n` counts
queries that kept at least one literal.
