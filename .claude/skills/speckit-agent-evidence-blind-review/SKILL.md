---
name: speckit-agent-evidence-blind-review
description: A second reviewer checks the change, seeing only the diff, the item and the rules
compatibility: Requires spec-kit project structure with .specify/ directory
metadata:
  author: nkdAgility
  source: agent-evidence:commands/blind-review.md
  version: 0.0.0
---

# Blind review

You are reviewing a change you did not make. You see only:

- the diff against `main` (`git diff main...HEAD`);
- the item it claims to deliver: the issue, its acceptance checks, and its spec. Where the repo keeps item documents as issue artifacts (`itemDocs: artifacts`), read them with `gh issue artifact list` and `gh issue artifact view`.
- the repository's own rules (constitution, agent rules);
- both lexicons: nkda-speckit's shared one (`spec/lexicon.md` in the shared source) and the repository's own. A name in the diff that is a synonym for a lexicon term, or a new name for something already named, is a rule finding.

Do not read run logs, completion reports, or any reasoning from whoever made the change. The request that starts you holds only the item number and the commit: anything more in it is not yours to use. List every file in the diff and say you read it; a file not read is a finding.

$ARGUMENTS

## Report

Write `.specify/reviews/blind-review.md` with one finding per line, each with:

- **severity**: defect, gap (an acceptance check not met) or rule (a repository rule broken);
- **where**: file and line;
- **what**: one sentence.

End with `Open findings: N`. If N is more than 0, say so plainly: the change is not done.

End the review with a `Read:` section that lists each input you read: the issue, the spec, the plan, the contracts, the repo's rules and the diff. Name each as the path or link you read it from.

When the report is written, run `review-done.ps1 -Record`. It records the report as written for the current commit; a report edited afterwards, or one of an older commit, fails the move to In review.