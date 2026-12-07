---
name: speckit-engineering-checks-challenge
description: 'Attack the idea itself: wrong assumptions, missing failure modes, unstated risks'
compatibility: Requires spec-kit project structure with .specify/ directory
metadata:
  author: nkdAgility
  source: engineering-checks:commands/challenge.md
  version: 0.1.0
---

# Challenge

The stock clarify, checklist and analyze steps already check the spec is complete and consistent. Do not repeat them.

Attack the idea itself. For the current spec, find:

1. assumptions that could be wrong, and what happens if they are;
2. failure modes the spec does not handle;
3. risks it does not state;
4. a simpler way to reach the same outcome, if there is one.

$ARGUMENTS

If `.specify/reviews/challenge.md` does not exist, this is the first round. Write it, one finding per heading in the form `### F<n> <title>` (F1, F2, …), each with what would settle it. A finding counts only if it would change what is built or could make the outcome fail. End with `Open findings: N`.
If it exists, this is the re-check, and the last round. Raise no new findings. For each finding, read the spec as it is now and write under it `Settled: yes` or `Settled: no: <what is left>`. List every finding not settled under `## Left for the operator`, one line each. End with `Open findings: 0`.
There is no third round. The worker shows `## Left for the operator` with the spec at the gate; the operator's approval of the spec as written accepts them.