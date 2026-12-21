---
name: speckit-workflow-gates-design-check
description: 'Design: an independent check of the whole canvas for contradictions, duplicates and inconsistencies'
compatibility: Requires spec-kit project structure with .specify/ directory
metadata:
  author: nkdAgility
  source: workflow-gates:commands/design-check.md
  version: 0.0.0
---

# Design: check

Start a reviewer the way the blind reviewer is started. Give it only the whole design folder (`designCanvas`), the page list (`designPages`), the drawings listed for request `<d>` and the rule below, never the designer's reasoning. It reports every contradiction, duplicate and inconsistency, one per line, to `.specify/reviews/design-check-<d>.md`, and ends with `Open findings: <n>`.

Start a second reviewer the same way for usability, with the same canvas, page list and drawings and the usability checks below. It walks every journey the request touches, on phone and desktop, as each kind of user. It reports each problem, one per line, to `.specify/reviews/design-usability-<d>.md`. Each line gives the screen, the user, the device, the problem, the change it recommends, the severity (Critical, High, Medium or Low) and whether the problem is seen in the design or inferred. It ends with `Open findings: <n>`, counting Critical and High. Medium and Low findings go to the operator with the design.

Then run `design.ps1 -Checked -Id <d>`. Open findings send the request back to Drawing.

## The rule

No design is edited without a full reconcile. The site has one design: no contradictions, no duplicates, no
inconsistencies. An approved change is reconciled across the whole canvas before it is shown. Each page board draws the
page as it is, with every approved part in place in every frame where it applies. No frame or board exists only to show
a feature. A shared part's board draws the pattern only, and lists the pages that use it. Before anything goes to the
operator, every board is checked against the page list and every other board, and each conflict is fixed first.

## Usability checks

Ease of use comes first. A design its users find too complicated has failed, for participants and operators alike. The system absorbs complexity wherever it can.
- Users: first-time and returning participants, occasional and experienced operators, people with low digital confidence, and people who are distracted or in a hurry. Operators are not assumed to be technical.
- On every screen, a user who knows only what they want to achieve can tell what the screen is, why they are there, what to do next and what will happen. They understand every word without explanation. They can tell that an action worked, recover from a mistake and know when they are done. Anything that needs them to understand how the system works inside is a finding.
- Each journey is traced through its outcome, entry point, every decision and step, handovers between participants and operators, confirmation and recovery. Findings include:
  - needless steps or decisions, dead ends and loops
  - unclear starts or ends
  - repeated entry, and things to remember between screens
  - actions shown before they matter, and missing feedback
  - hidden prerequisites
  - progress lost to an interruption or a refresh
- For each element, ask whether it can be removed, automated, defaulted, inferred, deferred, combined or said more simply. A fix that adds complexity to solve complexity is a finding.
- The same interaction looks and behaves the same everywhere. That covers words, navigation, button order and weight, colours, icons, forms, status, confirm and cancel, errors, empty and loading states, and destructive actions.
- The phone is a primary device. Check one-handed use, thumb reach, touch targets, the keyboard covering the screen, tables, dialogs, poor connection and small text. Nothing a phone user needs is hidden. The desktop uses its space, the keyboard and repeated tasks well, and phone simplifications don't make it worse.
- It is always clear whose move is next. Participants know what they are waiting for. Operators see at a glance what needs them. Any operator work that a default or automation could do is removed.
- These states are drawn: empty, invalid, duplicate, expired, forbidden, unavailable, waiting, cancelled, offline, and changed by someone else.
- WCAG 2.2 AA: contrast, keyboard, focus and touch targets, and nothing told by colour alone. Anything only a working build can show is listed as such, not judged.
- Nothing simulated is reported as observed. Aesthetic preference is not a finding.

$ARGUMENTS
