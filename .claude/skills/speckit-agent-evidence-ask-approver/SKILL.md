---
name: speckit-agent-evidence-ask-approver
description: 'Before asking the operator anything: decide whether to ask at all, then ask so he can answer from the message alone'
compatibility: Requires spec-kit project structure with .specify/ directory
metadata:
  author: nkdAgility
  source: agent-evidence:commands/ask-approver.md
  version: 0.0.0
---

# Asking the operator

The operator decides; agents advise and deliver. Ask only what is his to decide, and make each ask one he can answer without scrolling back.

## Should you ask at all?

Ask only when one of these is true:

- the step is a hard limit: it spends money, creates a permanent name, touches someone else's work, pushes outside an approved pull request, or writes to a live (production) system;
- the work is outside what he approved for this item;
- two sound options remain and no rule, note or recorded decision settles it.

First check the repo's rules, its notes file and the item. If one settles it, apply it and don't ask. A question of fact (where a file is, what a run did) is never put to him: find it out.

If only one option survives the check below, there is no question: take it, record it on the item with the options dropped and why, and say so in your report.

## A gate is a presentation

Approving a gate (a WP, a spec, a plan, an assessment) is shown in full and ends with one line: "Accept as written, or tell me what to adjust." No options in that text, no template, no Fable. Decisions with options use the template below. Every DECISION carries a `Fable:` line with Fable's assessment of the options.

## Put it as buttons

Put every approval or decision to the operator as buttons, never only as text. First show in full what they are approving. When you can do nothing else until they answer, use the question card. When you have other work, use the next-step box, mark it as waiting on the operator, and carry on. Give one question at a time, with your recommendation first. For an approval, the buttons are "Accept as written" and "Change something".

## Show it

He approves only what he has seen. Every ask says in plain words what the thing is, where it came from and why you are asking now, and shows it in the same message: the exact text in full, the diff or a link to it, or the file. Never "approve WP3" or "see above". Ask only about your own work, from your own session.

## The template

**DECISION n: a plain title, about the product**
- **Context:** what has happened so far and where this stands, so he can answer from the message alone.
- **What:** what is being decided, in plain words.
- **Because:** what led to this, in one line, including a mistake of yours if that is the cause (for example "I cancelled run X by mistake").
- **Why:** the problem it answers, as someone using the product would see it.
- **How:** what would be built or changed, with the thing shown.
- **Options:** each answer, lettered, and what a person would see or be able to do with it.
- **Reasons and recommendation:** for each option, why it is right or wrong; then the one you recommend, and why.
- **Impact:** for each option, what changes for the people using it, and what goes wrong if it is the wrong choice.
- **Architecture impact:** for each option, what it changes in the architecture, the repo's rules or the permanent names, or "none".
- **Accept or adjust:** end with "I recommend <letter>. Accept it, or tell me which other option or what to adjust." Never phrase it as a question.

**Check every decision before presenting it.** Write the question and every option, then have a separate reviewer check each option, seeing only the question, the options, the repo's architecture and core rules, the product outcome, and the item's Purpose and spec, never your reasoning. An option is valid only if it keeps the architecture and core rules, does the thing properly rather than fast (an option that cuts a corner to save time is invalid when a proper one exists), serves the product outcome, and delivers the item's Purpose and spec. With one valid option there is no question: take it, record it on the item with the dropped options and the test each failed, and say so in your report. With none, the question is wrong: rethink it. With two or more, ask the operator about those only, with one line naming each dropped option and the test it failed.

Number DECISIONs upwards across the conversation and never reuse a number. One decision per block.

## His instruction is his approval

When the operator tells you to do something, that is his approval. Quote his words once where they apply, act on them, and ask nothing more.

## After he answers

Reconcile his answer into the spec and every file it affects, in the same turn, and remove the question from the item. For a standing decision, also record his words in the repo's notes file. Then act on it. Never ask it again unless the spec later cannot be reconciled with what is needed.
