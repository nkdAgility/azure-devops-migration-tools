---
name: speckit-engineering-checks-assess-feedback
description: Assess a Feedback item and recommend what it becomes
compatibility: Requires spec-kit project structure with .specify/ directory
metadata:
  author: nkdAgility
  source: engineering-checks:commands/assess-feedback.md
  version: 0.1.0
---

# Assess feedback

For the Feedback item in `.specify/items/current.json`: find whether it is real, what is behind it, and what already exists (the post-build docs folder, `docsRoot` in `.specify/memory/workflow.json`, default `docs/specs/`, open items, the code).

$ARGUMENTS

Write `## Assessment` to the item's record (`specs/<number>-<name>/item.md`) with what you found, then recommend exactly one of:

- **build as Feedback**: a small change to an existing feature; name the feature;
- **group under a parent** with other items; name them;
- **a Bug** or **a Product Backlog Item**: say why it is bigger than Feedback;
- **nothing**: say why.

The operator decides. Record his decision when he gives it with `record-approval.ps1 -Id <n> -Name Decision -Words "<his words>"`. For "nothing", also write `Removed because: <reason>`.