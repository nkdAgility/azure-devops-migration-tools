---
name: speckit-workflow-gates-refine
description: 'Refining: gather what is needed to understand the item before any spec is written'
compatibility: Requires spec-kit project structure with .specify/ directory
metadata:
  author: nkdAgility
  source: workflow-gates:commands/refine.md
  version: 0.0.0
---

# Refine

For the item in `.specify/items/current.json`:

1. Read both lexicons: nkda-speckit's shared one (`spec/lexicon.md` in the shared source) and the repo's own (`lexicon.md` in the source-of-truth docs folder). Use their terms, never a synonym; a term the two define differently is a question for the operator.
2. Read the source-of-truth docs for the area it touches (the source-of-truth docs folder, `docsRoot` in `.specify/memory/workflow.json`, default `docs/specs/`, by the repo's list of systems and their paths).
3. When the item replaces an existing tool, list how that tool behaves, from the tool itself, before the spec is written.
4. Work out the paths it will touch and what is out of scope.
5. For a Bug, reproduce it on `main` and record the exact steps and the result.
6. Rubber duck it: explain the item plainly, start to end — what it changes, for whom, and what it touches — and write down every gap that explaining it shows.
7. Check the approach and the paths it touches against each of the repo's architecture rules (its constitution and `platform/specs/` rules). One finding per rule it breaks.

$ARGUMENTS

A small item does every step the same, just smaller: each section is as long as the item needs, and a one-line change can have a one-line section.

Write these to the item's record (`specs/<number>-<name>/item.md`). It opens with front matter: the Purpose (the worker outcome: the one outcome this worker exists to deliver, in one or two sentences) and the `paths` (globs) the item may edit. The operator agrees both at Ready; the item is not Ready without them. The guard asks the operator before any edit outside the paths, and before any build, test or end-to-end run when the paths include no product code.

```
---
purpose: <the outcome this worker delivers>
paths:
  - <glob, for example src/MigrationTools/**>
---

## Sources read
- <doc path>: <what it says that matters here>

## Scope
- In: <paths and behaviour>
- Out: <what is not part of this item>

## Reproduction        (Bugs only)
1. <step> → <result on main>

## Rubber duck
<the item explained plainly, and the gaps it showed>

## Intent and outcome   (Product Backlog Items)
What a customer can do afterwards that they cannot today, the hypothesis, and the signal that would show it.

## Feature changed      (Feedback)
The existing feature it changes, and what changes.

## Vertical slice
### Step 1: <what a customer can do once it is done>
- Shows: <where a user sees or uses it>
- <each of the repo's layers>: <what>, or not needed: <reason>
List every outcome a user could use on its own. One outcome is one work package. With more than one, write a `### WP<n>: <what a customer can do>` section for each, in the order that is useful soonest, each with its own `Shows:` and layers. Never split by layer. When outcomes that could be split are kept together, give the reason.

## Permanent names
Every name this item creates that cannot easily be changed later without a lot of work: Azure resource names, database tables and columns, API routes, MCP tool names, package IDs, configuration keys, public URLs, issue types and fields. One line each: the name, what it names, and why it is right. Write "None" if there are none. The operator approves them with the spec.

## Architecture check
- <rule>: <what in the approach breaks it, and what would settle it>
Open findings: N
```

Put each open question through the check in `ask-approver` first. A question the check settles goes under `## Decisions` with the answer and who settled it. Any other goes under `## Questions` as `- Q-n <question> open`, with the line `  Reviewed: <reviewer>, <date>` under it. Do not write the spec (spec.md, plan.md) or change any code.