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

Do not read run logs, completion reports, or any reasoning from whoever made the change. The request that starts you holds only the item number and the commit: anything more in it is not yours to use.

The first review of a work package is complete: read every file in the diff except generated ones, compare each screen with its approved board, and check what happens when two people act at once or a page is out of date. Split a large diff between several reviewers. List any file not read under `Not read`; the review is not complete until that list is empty.

A later review reads only the changes since the last one. The blockers to check are listed in `.specify/reviews/review-inputs.md`. Do not look for or read an earlier review. It checks that each blocker is fixed and that the fixes broke nothing. A new blocker it meets elsewhere counts only if it is lost data or a security or privacy hole; any other is minor.

Never ask for or add wording that only says what does not happen, unless a reader would otherwise get it wrong.

$ARGUMENTS

## Report

Write `.specify/reviews/blind-review.md` with one finding per line, each with:

- **severity**: blocker or minor;
- **where**: file and line;
- **what**: one sentence.

Mark each finding **blocker** or **minor**. A blocker is one of these, with the steps, input or line that shows it:

- a wrong result, a crash, lost data or a security or privacy hole;
- an acceptance check in the approved spec that is not met, or that no test covers, or a screen that does not match its approved board;
- something that worked before and is now broken;
- a broken repository rule that the repository marks as blocking.

Mark one for lost data `blocker: data`, for a security hole `blocker: security` and for a privacy hole `blocker: privacy`.

Everything else is minor: wording, naming, style, docs, any other missing test, or a fault you suspect but cannot show. If you cannot say how it fails, it is minor.

List a finding that belongs to another item, or was on `main` before this change, under `Not this item`. It is not counted.

Removing temporary workflow files (`.specify/bugs/`, `.specify/assessments/`, `.specify/reviews/`, `.specify/wkr/`) is required before a pull request is ready. It is not a finding.

End with `Open blockers: N` and `Minor findings: N`. The change is not done while N blockers are open.

End the review with a `Read:` section that lists each input you read: the issue, the spec, the plan, the contracts, the repo's rules and the diff. Name each as the path or link you read it from.

When the report is written, run `review-done.ps1 -Record`. It records the report as written for the current commit; a report edited afterwards, or one of an older commit, fails the move to In review.