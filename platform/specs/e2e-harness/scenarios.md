# End-to-end scenarios

> The harness and ADMT's scenarios live in [azure-devops-migration-e2e-scenarios](https://github.com/nkdAgility/azure-devops-migration-e2e-scenarios), loaded here by `tools/Use-E2EScenarios.ps1` at a pinned version. Paths below are in that repo.

Each folder under `adapters/admt/scenarios/` is one scenario run against the test organisations with
`adapters/admt/Invoke-MigrationE2E.ps1`. A scenario seeds its own scratch projects (`amte2e-*`), runs the built tool with
its configs, and checks the target.

Scratch projects come from the scratch project pool (`amte2e-pool-NN`, see [cleanup.md](cleanup.md)): `New-E2EProject`
takes a pool project, clears it and puts it on the process the seed asks for, and returns it under its own name,
`amte2e-pool-NN`: the seed's name is only a label in the lease (#3366), so a seed uses the name `New-E2EProject` returns, and
`Remove-E2EProject` gives it back. No scenario creates or deletes a project, except `linkscope` and `wicore-fresh` (below).

## Single-run scenarios

A scenario with `seed.ps1`, `config.json` and `assert.ps1`, whose seed takes `-Src` and `-Tgt`, is run by the
repository's proof (`.specify/memory/proof.ps1`) in pool projects renamed for that run: seed, one migration with the
config pointed at those projects, then the assert. An assert may run further migrations itself, through
`Invoke-MigrationE2E.ps1` with the same config. The proof gives back each
scenario's projects before the next scenario, and again when it ends, even after a failure, then lists the pool
projects it used and that each was released. `-Only <scenario>` runs just that scenario; a name that cannot run fails the proof before it starts. Each run's id
ends in six random hex digits and a run id already in use is refused; a run deletes only the `-fresh` target it
recorded making (`AMTE2E_CREATED_LOG`), checked by id.

Before its closing lines the proof prints how long the run and each scenario took, by phase and with its waiting shown apart, and writes the same as `proof-timings.json`: see [timings.md](timings.md).

### historical-3509

#3509: revisions on area and iteration paths deleted from the source go under `<TargetProject>\Historical\{old path}`.
The seed creates two User Stories, one on Area `Gone3509` and Iteration `Sprint Gone3509` (both then deleted, so only
the story's history uses them) and one on Area `Keep3509`, which stays. The assert checks that the removed paths are
created under `Historical`, the iteration without dates, with the story's early revisions on them; that `Keep3509` is
not placed under `Historical`; that a removed path with a mapping (`Mapped3509` to `Renamed3509`) goes where the
mapping says; that a story moved from a second source project keeps that project's name after `Historical`; that a re-run logs `nodes created under Historical: 0`; and that `RemovedPaths: StopRun`
with `CreateMissingPaths` off into a second target exits non-zero, names the missing paths and creates no `Historical` node.

### rerun-3326

Re-run repairs on already migrated items (#3326). See `platform/specs/tfs-object-model/rerun.md`.

- **Seed**: a commit pushed to the target and source repositories, and one to the source only. Items: Closed Tasks
  with an unresolved and a resolvable commit link, a Closed User Story with a parent link, a Resolved User Story with
  an unresolved commit link, a Task the assert stamps as an earlier re-run's catch-up save would have, and a Task the
  assert makes genuinely wrong.
- **Assert**: after the first run, every current state-stamped value equals the source. It removes the links, then:
  - a re-run exits 0 and every current state-stamped value equals the source again, the stamped Task included;
  - a further re-run exits 0, updates nothing and saves no revision;
  - after a ClosedDate is changed in an ordinary revision, a re-run fails that item with "stamped instead of the
    source values", exits non-zero, and logs no stack trace.
- `-BuildOutput` runs the assert's migrations with another build, for example `main`'s, for comparison.
  `AMTE2E_BUILD_OUTPUT` sets the default build for every `Invoke-MigrationE2E.ps1` run, so a whole proof can use
  another build.
- `compare-main.ps1` builds `main` in a temporary worktree and runs `proof.ps1 -Only rerun-3326` with that build,
  then with this branch's. It exits 0 only when `main`'s run fails in rerun-3326 itself (not while giving pool projects
  back) and the branch's run passes. It prints both exit codes.

### attachdup-3424

An attachment already on the target is not added again (#3424). See `platform/specs/tfs-object-model/attachments.md`.

- **Seed**: one Task whose revisions attach `notes?v1.txt` (saved on the target as `notes_v1.txt`), `plain.txt`, and
  `long.txt` with a 250-character comment, then edit its title.
- **Assert**: migrates the Task if the proof has not, then re-runs it. Each run exits 0, the re-run reports no
  attachment missing, and the target holds each attachment once after both runs. `main` before #3424 gave
  `notes_v1.txt` four times, then five.
- `-BuildOutput` runs the assert's migrations with another build, as for rerun-3326.

### rerun-3404

A re-run passes a work item whose State a field map changed (#3404). See `platform/specs/tfs-object-model/rerun.md`.

- **Seed**: 5 User Stories, each moved New then Active. `config.json` has a `FieldValueMap` on `System.State` that
  maps Active to Resolved. A second target takes `config-otherfield.json`, whose `FieldValueMap` writes State from
  another field: Priority 2 to Resolved.
- **Assert**: runs the checks below once for each config. Migrates the stories if the proof has not. Every target story is Resolved; an unchanged re-run exits 0
  and fails nothing; after one target story is set to Closed, a State no map gives, a re-run exits non-zero and names
  "State is 'Closed' but source revision N is 'Active' (mapped 'Resolved')". `main` before #3404 failed every story
  on the unchanged re-run.
- `-BuildOutput` runs the assert's migrations with another build, as for rerun-3326.

### queries

Shared queries follow the area and iteration path mappings and the field value maps (#3385). See
`platform/specs/tfs-object-model/shared-queries.md`.

- **Seed**: area `Team A`, iteration `Sprint 3` (no team uses it: team settings ignore iteration mappings, #3525) and
  a User Story in them moved to Resolved; queries "mapped area", "mapped iteration", "mapped state" and
  "conflicting state" beside the team-macro queries.
- **Config**: maps `Team A` to `Squad B` and `Sprint 3` to `Sprint Three`; a `FieldValueMap` on `System.State` for
  every type maps Resolved to Active, and two per-type maps disagree on Closed (the failure path).
- **Assert**: all 7 queries migrate; the mapped queries name the target paths and 'Active' and return the story;
  "conflicting state" keeps 'Closed' as written. `main` before #3385 failed 2 queries and kept 'Resolved'.

## Not poolable

A scenario that cannot run in a pool project is listed here with its reason (at most 3).

- `linkscope`: its X work item must be unreadable, which only a deleted project gives. Its source, target and fail-target
  projects come from the pool; its `*-gone` project is created and deleted in the source org with
  `New-E2EDisposableProject`.
- `wicore-fresh`: `wicore`'s seed and assertions, migrating into a brand-new target project (`*-fresh`, made with
  `New-E2EDisposableProject` and deleted by the proof after the scenario), so behaviour that differs on a new project is
  still caught. It is the one project a run makes in the target org; its source comes from the pool. It runs only
  with `AMTE2E_FRESH_PROJECTS=1` (the target org may have no room for a new project); without it the proof prints
  "wicore-fresh skipped: AMTE2E_FRESH_PROJECTS is not set" and `New-E2EDisposableProject` refuses any target-org project.

## Multi-step scenarios

A scenario whose behaviour shows only across several runs has one config per step (`step<n>-<what>.json`) and a seed with
`-Step`, and is run step by step. The proof lists it as not covered; its runs are reported on the pull request.

### testplans-3260

Re-running Plans and Suites into an existing target plan adds the Test Cases missing from its root suite.

- `seed.ps1 -Step 1`: projects `amte2e-3260-src`/`-tgt`; TC1 in the root suite and in static Suite A of plan
  "amte2e 3260 plan". `-Step 2`: TC2 added to the root suite and Suite A. `-Step 3`: TC3 added to the root suite only.
  `-StateDir` holds the ids between steps.
- Configs: `step2-testcases.json`, `step3-variables-configurations.json`, `step4-plans-suites.json`, the steps of the
  Migrating Plans and Suites guide.
- `assert.ps1 -Root <titles> -SuiteA <titles>`: the target plan exists once, and its root suite and Suite A hold exactly
  those Test Cases. Exits 1 otherwise.
- Order: step 1, then step 2, 3 and 4 configs, assert (TC1 / TC1); step 2, then step 2 and 4 configs, assert
  (TC1, TC2 / TC1, TC2); step 4 config again, same assert; step 3, then step 4 config (exits 1 and names TC3); step 2
  and 4 configs, assert (TC1, TC2, TC3 / TC1, TC2).

## Two-config scenarios

### stringmanip-3258

`StringManipulatorTool`'s built-in default removes only what SOAP cannot save.

- `seed.ps1`: projects `amte2e-3258-src2`, `-tgt2` and `-tgtu2`; one Bug whose Title and Found In hold letters outside
  the BMP, emoji and U+FE0F, and one Bug whose Found In is `X`, U+FFFE, `Y`.
- `config.json` (default, `Manipulators` empty) must exit 0; `assert.ps1` checks the letters, emoji and U+FE0F are
  kept and U+FFFE is removed (`XY`).
- `config-user.json` (a no-op manipulator, which replaces the default; the U+FFFE Bug is not in its query) must exit 0;
  `assert.ps1 -User` checks the letters, emoji and U+FE0F are kept.

### sharedsteps-3256

Seeds a Shared Steps, a Shared Parameter and a Test Case that uses both. `config.json` migrates only the Test Case, and `assert.ps1` (default `-Expect Unresolved`, the shape the done-check proof runs) checks that both references keep their source ids and are reported (two warnings, two `reference-left-on-source` review rows, and the summary count). `config-all.json` then migrates all three, and `assert.ps1 -Expect Resolved` checks that the re-run points both references at the target copies. `run.ps1` does all of it in one go (seed, both runs, both assertions, then deletes the scratch projects) and exits 0 only when both pass. (#3256)

### richhtml (#3273, #3427)

A Description with entities, emoji, supplementary-plane letters, links, a work item mention and an embedded image.
`seed.ps1` takes projects `Src`, `Tgt`, `TgtLinkOff` and `TgtImagesOff`, so the proof runs it in pool projects.

- `config.json` (both embedded-HTML tools on) must exit 0; `assert.ps1` checks the Description arrives exactly, apart
  from the intended rewrites, with the image a target attachment and the mention pointing at the target item.
- `config-linkoff.json` (`TfsWorkItemEmbededLinkTool` off) into `TgtLinkOff`: the run warns that mention links will
  not be fixed, logs no mention-link fixing, leaves the mention at the source and still fixes the image.
- `config-imagesoff.json` (`TfsEmbededImagesTool` off) into `TgtImagesOff`: the run warns that images will not be
  migrated, logs no image fixing, leaves the image at the source and still fixes the mention.
- `config-overwrite.json` runs `TfsWorkItemOverwriteProcessor` over `TgtImagesOff` with the images tool on and the link
  tool off: it warns only about mention links and turns the image into a target attachment.

### workitemids-3388

`seed.ps1` takes `Src`, `Tgt` and `IdsTgt` and seeds four User Stories (A to D) in `Src`.

- `config.json` (no `WorkItemIDs`) into `Tgt` must exit 0 with all four stories migrated, as before the change.
- `assert.ps1` then runs two more migrations into `IdsTgt` with `WorkItemIDs` set in a copy of the config: only an ID
  that does not exist (2147480000) must exit non-zero and migrate nothing; A, B and that ID must exit 0, migrate only A
  and B, warn about the missing ID and report a selection of 2. `-BuildOutput` runs main's build. (#3388)

## Collections outside Azure DevOps Services

A scenario may point an endpoint at a collection that is not on `dev.azure.com` (an on-premises server, or an unreachable address to prove a failure path) when `-AllowedOrganisation` names it. The harness runs such a collection as named, without a pool lookup; pool labels apply only to Azure DevOps Services endpoints, and `E2EAzDo.psm1` still refuses any Azure DevOps org outside the test orgs (#3434).

## Manual scenarios

### procdef-defaults

`ProcessDefinitionProcessor` with `Processes` or `ProcessMaps` left out (#3454). Run by hand, not by the proof:
`seed.ps1` (which creates `amt3454-scratch` and `amt3454-scratch2` in the source org), then `Invoke-MigrationE2E.ps1`
with one of its configs, then `cleanup.ps1` in the same session, or on the seed's machine with `AMTE2E_POOL_OWNER` set
to the seed's owner (a pool lease is held by machine and owner together). Cleanup releases the pool projects and
deletes `amt3454-scratch`, `amt3454-scratch2` and `amt3454-scratch-tgt` from both orgs.

- `config.json`: `Processes` names `amt3454-scratch` only, `ProcessMaps` left out. Exits 0, the process created in the target under its own name.
- `config-processes-omitted.json`: `Processes` left out. Run on `main` only, to show the crash: on a fixed build it
  would write every custom source process to the shared target.
- `config-two-processes.json`: `amt3454-scratch` and `amt3454-scratch2`, each with a customised User Story; each reaches the target with its own User Story.
- `config-both-set.json`: both set, mapping to `amt3454-scratch-tgt`; exits 0 on `main` and on the fix.
