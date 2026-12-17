---
name: speckit-workflow-gates-design-page
description: 'Design: a change to the page list'
compatibility: Requires spec-kit project structure with .specify/ directory
metadata:
  author: nkdAgility
  source: workflow-gates:commands/design-page.md
  version: 0.0.0
---

# Design: page

A page added, renamed or moved changes the page list (`designPages`). Show the operator the page list as it would be, and get his approval of it in his words. Record it with the impact: `design.ps1 -Impact -Id <d> -Pages <pages> -Boards <boards> -PageChange "<what changes>" -Words "<his words>"`. Change the page list itself at Integrating.

$ARGUMENTS
