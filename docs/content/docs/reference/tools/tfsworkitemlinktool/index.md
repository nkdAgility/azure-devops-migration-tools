---
title: TFS Work Item Link Tool
description: Migrates work item links and relationships between work items, preserving hierarchical structures, dependencies, and cross-references in the target system.
dataFile: reference.tools.tfsworkitemlinktool.yaml
schemaFile: schema.tools.tfsworkitemlinktool.json
slug: tfs-work-item-link-tool
aliases:
  - /docs/Reference/Tools/TfsWorkItemLinkTool
  - /Reference/Tools/TfsWorkItemLinkTool
  - /learn/azure-devops-migration-tools/Reference/Tools/TfsWorkItemLinkTool
  - /learn/azure-devops-migration-tools/Reference/Tools/TfsWorkItemLinkTool/index.md
date: 2025-06-24T12:07:31Z
discussionId: 2801
---

## Overview

The TFS Work Item Link Tool migrates work item links and relationships between work items. This tool preserves hierarchical structures, dependencies, cross-references, and other relationship types when migrating work items to the target system.

The tool is essential for maintaining work item relationships that define project structure, dependencies, and traceability in the migrated environment.

### How It Works

The TFS Work Item Link Tool operates during work item relationship migration:

1. **Link Discovery**: Identifies all work item links and relationships in source system
2. **Link Type Check**: Keeps the source link type; a link is added only when its type exists in the target
3. **Relationship Migration**: Migrates links while preserving relationship integrity
4. **Cross-Project Links**: Handles links that span multiple projects or collections
5. **Link Validation**: Validates that migrated links maintain proper relationships

The tool integrates with work item migration processors to ensure relationship data is preserved during migration.

### Link Targets That Cannot Be Migrated

A Related link is skipped, with a warning naming both work items, when its target can't be migrated in this run:

- **The target can't be read in the source.** It was deleted, or it is in a project the migration identity cannot read, and the source returns TF26198. The warning reads `[SKIP] Link of type ... from source <id> to <id> not migrated: work item <id> does not exist in the source or the migration identity cannot read it (TF26198).`
- **The target is outside the query and has not been migrated yet.** The warning ends `as target WI has not been migrated`. Migrate the linked items too (widen `WIQLQuery`) and re-run: the link is added when both ends exist in the target. This also holds when the target item has the same id in the target collection as the source item has in the source.

A Test Case whose Shared Steps or Shared Parameter can't be read in the source (TF26198) is still migrated. The warning names the Test Case and the item: `[SKIP] Shared Steps <id> used by Test Case <id> ... not remapped`, and that reference keeps the source id. Grant the migration identity read access to the item's project, or migrate the item, and re-run.

### Children That Changed Parent

A work item can have only one parent, and when that parent is part of the migration, a child ends under the parent it has in the source now. While a parent's history is replayed, an earlier child link is skipped, with one warning, when the child has since moved to another parent:

`[SKIP] Child link from source <id> to <id> not added to target <id>: the child has since moved to another parent in the source, and a work item can have only one parent. Target child <id> keeps its parent <id>.`

The child is not moved, and the parent's revision is still saved. When the child moves to the parent it has in the source now, any other parent link is removed first, saved or not.

If the parent the child has in the source now is not part of the migration, the child keeps whichever parent it already has in the target. Include that parent in `WIQLQuery` and re-run to move the child.

A link the target rejects while it is being added (a link validation, format or unexpected server error) is skipped with one warning, and the full exception is logged at Debug. A failure when the revision itself is saved still fails the work item.

A skipped link is not a work item failure, so on its own it doesn't change the run's exit code. Work items that can't be migrated still make the run exit with code 1.

### Use Cases

Common scenarios where the TFS Work Item Link Tool is essential:

- **Hierarchical Structures**: Preserving parent-child relationships between work items
- **Dependency Management**: Maintaining predecessor-successor and dependency links
- **Traceability Links**: Preserving test-requirement and other traceability relationships
- **Cross-Project References**: Handling links between work items in different projects
- **Custom Link Types**: Migrating organization-specific relationship types, once the same link types exist in the target

## Configuration Structure

### Options

{{< class-options >}}

### Sample

{{< class-sample sample="sample" >}}

### Defaults

{{< class-sample sample="defaults" >}}

### Link Types Are Not Mapped

The tool has no setting to map, rename, filter or exclude link types. A link keeps its source link type, and it is migrated only when that link type exists in the target. Otherwise it is skipped with a warning, and the skip is recorded in the review log:

`[SKIP] Unable to migrate Link because type <name> does not exist in the target project.`

To migrate links of a custom link type, create the same link type in the target before the migration.

### Examples

Migrate links with the default settings:

```json
{
  "TfsWorkItemLinkTool": {
    "Enabled": true,
    "FilterIfLinkCountMatches": true,
    "SaveAfterEachLinkIsAdded": false
  }
}
```

Save the work item after each link is added. This makes many more saves to the target, so it is slower; it is ignored while `TfsWorkItemMigrationProcessor` replays revisions:

```json
{
  "TfsWorkItemLinkTool": {
    "Enabled": true,
    "FilterIfLinkCountMatches": true,
    "SaveAfterEachLinkIsAdded": true
  }
}
```

Check the links of every work item, even when the source and the target have the same number of links:

```json
{
  "TfsWorkItemLinkTool": {
    "Enabled": true,
    "FilterIfLinkCountMatches": false,
    "SaveAfterEachLinkIsAdded": false
  }
}
```

Which work items are migrated, and so which links can be added, is set by the processor's `WIQLQuery`, not by this tool.

## Good Practices

### Link Migration Strategy

- **Analyze Link Types**: Understand all link types used in your source system
- **Create Link Types First**: Create any custom link types in the target before the migration, because link types are not mapped
- **Hierarchy Preservation**: Ensure parent-child relationships are maintained
- **Testing Approach**: Test link migration with small batches first

### Performance Optimization

- **Batch Processing**: Consider batch size for link processing performance
- **Save Strategy**: Use `SaveAfterEachLinkIsAdded` judiciously for performance. It is ignored while `TfsWorkItemMigrationProcessor` replays revisions, because links are then saved with the revision where they were added or removed in the source.
- **Narrow the Query**: Narrow the processor's `WIQLQuery` to reduce processing scope
- **Cross-Project Impact**: Consider performance impact of cross-project link processing

### Data Integrity

- **Link Validation**: Validate that all critical links are migrated
- **Relationship Testing**: Test work item relationships in target system
- **Circular Reference Detection**: Watch for circular references in hierarchies
- **Missing Link Reporting**: Report and address missing or failed link migrations

## Troubleshooting

### Common Issues

**Links Not Migrated:**

- Verify the tool is enabled (`"Enabled": true`)
- Check the log for `[SKIP]` warnings, which name the link and the reason
- Make sure the linked work items are migrated too (widen `WIQLQuery`)
- Verify source work items have links to migrate

**Links Skipped Because of Their Link Type:**

- Look for `[SKIP] Unable to migrate Link because type <name> does not exist in the target project.`
- Create that link type in the target with the same reference name, then re-run

**Performance Issues:**

- Consider disabling `SaveAfterEachLinkIsAdded` for better performance
- Narrow the processor's `WIQLQuery` to reduce processing scope
- Monitor memory usage during link processing
- Break large link migrations into smaller batches

**Cross-Project Link Problems:**

- Links to work items outside the migration are currently skipped until those items are migrated too
- Check permissions for cross-project link creation
- Ensure referenced projects exist in target system
- Validate cross-project work item ID mappings

### Link-Specific Issues

**Hierarchy Problems:**

- Verify parent-child relationships are preserved
- Check for circular references in work item hierarchies
- Ensure hierarchy link types are supported in target
- Test hierarchy navigation after migration

**Dependency Issues:**

- Validate dependency link directions are preserved
- Check that predecessor-successor relationships are maintained
- Ensure dependency cycles are handled appropriately
- Test dependency chain integrity after migration

**Test Case Links:**

- Verify test case coverage links are preserved
- Check shared steps relationships are maintained
- Ensure test-requirement traceability is preserved
- Validate test plan structure after migration

### Data Validation

- **Link Count Verification**: Compare link counts between source and target
- **Relationship Testing**: Test work item navigation and relationships
- **Link Type Coverage**: Ensure all link types are accounted for
- **Cross-Reference Validation**: Verify cross-project links work correctly

## Schema

{{< class-schema >}}
