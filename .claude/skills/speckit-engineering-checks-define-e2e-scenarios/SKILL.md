---
name: speckit-engineering-checks-define-e2e-scenarios
description: Name the repo's end-to-end scenarios that apply to the item
compatibility: Requires spec-kit project structure with .specify/ directory
metadata:
  author: nkdAgility
  source: engineering-checks:commands/define-e2e-scenarios.md
  version: 0.1.0
---

# Define end-to-end scenarios

From the item and its spec, name the repo's end-to-end scenarios that apply to this change. Write them to the item's record as `## End-to-end scenarios`, one line each: the scenario and what it shows. If none applies, write `None: <reason>`. They run in the merge queue, on the combined result.

$ARGUMENTS