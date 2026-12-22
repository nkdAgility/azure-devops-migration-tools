---
name: speckit-workflow-gates-arch-propose
description: 'Architecture: Impact and Drafting for one architecture request'
compatibility: Requires spec-kit project structure with .specify/ directory
metadata:
  author: nkdAgility
  source: workflow-gates:commands/arch-propose.md
  version: 0.0.0
---

# Architecture: propose

For architecture request `<a>` (`arch.ps1` lists them):

1. **Impact.** List every system, module, seam, interaction, data contract, storage location, authentication or access rule, port, adapter, API route, MCP tool and name the change touches, and the code that uses them. Record it: `arch.ps1 -Impact -Id <a> -Parts <parts> -Code <paths>`.
2. **Drafting.** Write the change as the architecture docs will read once it is integrated, as a proposal on the item's issue: the names, the systems and module boundaries, the seams and interactions, the data contracts, the storage locations, and authentication and access. List the code that will no longer meet them. Record it: `arch.ps1 -Drafted -Id <a> -Artifact <artifact>`. That moves the request to Checking.

$ARGUMENTS
