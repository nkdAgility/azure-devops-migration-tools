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
| no mapping rule for a path (the project name still changes, as for work items) | target project path | none | no |
| no value map configured for the field | kept | none | no |
| the node structure tool cannot resolve the path | kept | warning: query, field, literal | yes |
| value not in map, no default | kept | none | no |
| value not in map, default set, positive form | default | information | no |
| value not in map, default set, negative form (`<>`, `NOT IN`, `NOT UNDER`, or under a prefix `NOT`, which reaches only its own comparison or parenthesised group) | kept | warning | yes |
| the types the literal can select end with different values | kept | warning: maps conflict | yes |
| query cannot be tokenised | literals not mapped; project and team rewrite as before | warning | yes |

Per-type maps: each type the literal can select gets the value its maps give a work item, as `FieldMappingTool`
applies them: the `*` maps, then that type's maps, each looking up the source value, the last write winning; a type whose maps do not match keeps the value. The types
are those the query compares `System.WorkItemType` with by `=` or `IN` (not `EVER`, `WAS EVER` or a negated comparison), but only when the query is a plain AND (no `OR`, not a link
query with `MODE`), and only for a value compared by a current-value operator; a value compared by `EVER` or `WAS EVER`
can match a revision of any type, so it, like every value in any other query, is resolved against every type with its own map for the field, plus every other type (`*` maps only). The
literal is rewritten only when all those types end with the same value (#3385 review). None of these outcomes fail the
run or change the exit code.

## Ordering guarantees

1. Each original literal is resolved before the project-name swap and the project prefix.
2. `PrefixProjectToNodes` adds the project once per path.
3. Team macro handling (#2705) and `SourceToTargetFieldMappings` run as before, on text outside rewritten literals.
4. REST and object model paths call the same rewrite, so they give identical WIQL for identical stored text (team
   macro mapping stays REST only).
5. With no mappings configured, output is byte-identical to the release before this change, except for a path no
   longer in the source tree: an enabled `TfsNodeStructureTool` places it under `Historical`, as it does on the work items.

## Summary line

`Queries with unresolved paths or values: {n}` is logged with `Queries Found / Skipped / Migrated / Failed`; `n` counts
queries with at least one literal counted in the table above (unresolved, refused default or conflicting maps);
a literal kept because nothing maps it is not counted. The count is taken when the query is rewritten, before it is
saved, so a query that then fails to save is in both this count and `Failed`.
