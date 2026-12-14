---
name: speckit-engineering-checks-complete-spec
description: 'Complete the item''s spec before it is presented: Assumptions, and any other gap the spec check reports'
compatibility: Requires spec-kit project structure with .specify/ directory
metadata:
  author: nkdAgility
  source: engineering-checks:commands/complete-spec.md
  version: 0.1.0
---

# Complete the spec

The item's spec is about to be presented to the operator for approval. His approval cannot be recorded for a spec that fails a check, so close every gap first.

1. Write `## Assumptions` in the item's record if it is missing or incomplete. List each assumption the spec and the proposed fix rest on, one line each, ending `Validated: <how you checked it>` or `Not validated: <why it cannot be checked before the build>`. Check each one you can now, against the code or by running something. If the spec rests on none, write `None`.
2. Fix each other gap listed below, in the item's record only. Change no product code.

Never change a section the operator has already approved (the work package), other than to add what is missing.

$ARGUMENTS
