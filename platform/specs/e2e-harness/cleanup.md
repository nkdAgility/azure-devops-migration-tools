# e2e harness: cleaning up scratch objects

> The harness and ADMT's scenarios live in [azure-devops-migration-e2e-scenarios](https://github.com/nkdAgility/azure-devops-migration-e2e-scenarios), loaded here by `tools/Use-E2EScenarios.ps1` at a pinned version. Paths below are in that repo.

`src/AzureDevOpsMigration.E2EScenarios/Remove-E2EObjects.ps1` cleans up e2e scratch objects in the test organisations: it gives back the pool
projects first, then deletes the inherited processes they used, then `Custom.amte2e*` fields. Processes in use and
fields in use can't be deleted, which is why it works in that order. It lists whatever is left. With
`-Prefix amte2e-<issue>-` (or `amt<issue>-`) it gives back the pool projects named with the prefix, those whose
lease label starts with it (pool projects keep their own names, #3366), and those whose lease records that issue: a take that fails part-way leaves its lease on a project still named `amte2e-pool-NN`, and
while that lease stays the processes it used can't be deleted (`VS1300700`).

A process is deleted only when no project is on it and no leased pool project is on it. Otherwise it prints
`kept process <org>/<name>: in use by <projects>` and leaves it for a later clean-up; that is not a leftover. Deleting a
process that another run's project has just come off would leave that project's work items with a type Azure DevOps
cannot find (`VS402805`), and fail the other run's proof (#3362). If Azure DevOps is unavailable during the clean-up, it
stops with the one line and sends no delete again.

It never deletes a project. A deleted project stays in the organisation's recycle bin for about 28 days and counts
toward the 1,000-project limit all that time (hard delete is refused with `VS800076`), which is how the target org
filled up (#3342). Projects come from the scratch project pool instead.

## The scratch project pool

Each test org keeps a fixed set of projects named `amte2e-pool-NN`, on `amte2e-agile` while free. They live in
`src/AzureDevOpsMigration.E2EScenarios/E2EPool.ps1`, used through `New-E2EProject` and `Remove-E2EProject` in `src/AzureDevOpsMigration.E2EScenarios/E2EAzDo.psm1`.

- **Take.** `New-E2EProject -Name <name> -Process <process>` claims a free pool project by creating its lease (see Lease).
  The lease store refuses a second lease for a slot, so exactly one run gets the project, on
  any machine. It then clears the project and switches it to the process (`projectprocessmigration`), and returns it
  under its own name, `amte2e-pool-NN`. It never renames it (#3366): the migration tool's work item store can trail a
  rename by many minutes. `<name>` is recorded in the lease as its label; the seed uses the returned name, and asking
  again for a label the run holds returns the same project, switched to the process asked for. Before it claims a slot,
  a take frees every other run's Expired or Orphaned lease under the same label, in either test org (only the lease:
  the slot is cleared by whichever take gets it next); a Held lease is never touched, so two runs of one scenario can
  each hold the label (#3472). `Resolve-E2EPoolName` finds the pool project for a label in either test org. Given no
  run, it takes this run's lease for the label, otherwise the label's only lease whatever its state (a seed run as its
  own process), and otherwise refuses with "Label '<label>' is held twice", naming each holder's state, run and pid and
  the remedy: set `AMTE2E_POOL_OWNER` to the seed's `<pid>:<run>`, or give the dead one back with
  `Remove-E2EObjects.ps1 -Prefix <label>`. It never picks by liveness: a seed's lease reads Orphaned as soon as its
  process exits (#3472). Free slots are taken oldest change first, so a slot another run has just renamed (an older harness, a give-back of a project from before #3366, or Initialize-E2EPool.ps1) is taken last; this orders the slots and adds no wait. If no project can be claimed, it fails and names every lease's
  holder and expiry; it never creates a project. A slot that fails part-way has its lease freed and the next slot is
  tried, at most three; if the lease cannot be freed, it is kept until it expires. A crashed run's project from before
  #3366, still under an old scenario name, is not taken: clean-up renames it back first. The switch is confirmed by the process and by the project offering
  every work item type of that process. Azure DevOps moves the work items in the background, after the project reports
  its new process, so a take and a give-back also wait (up to about a minute) until every work item in the project,
  leftovers included, reads with a type the process defines. A read that answers `VS402805` counts as not moved yet. If
  they never move, it stops with one line naming the project and the types left, and the lease is kept.
- **Give back.** `Remove-E2EProject <name or label>` clears the project, switches it back to `amte2e-agile` and deletes
  the lease last; it renames only a crashed run's project from before #3366 back to `amte2e-pool-NN`. If that fails part-way the lease is kept, so a half-cleared project
  is never handed out; the next take after the lease expires clears it first. The process switch is a background job:
  each request is waited on for up to 2 minutes and is made at most 3 times; after that the give-back stops with one
  line, "did not switch to process '<process>' after 3 attempts; the lease is kept.". A repeat request that Azure
  DevOps refuses (the earlier job is still running) is not an error: that job is waited on instead. A proof gives back again before
  each scenario and at its end, so a project that failed once and was given back later does not fail the proof; it
  fails only for a project still not given back at the end, with its last failure.
- **Lease.** Leases are not teams (#3393): a team change changes the org's project-tree metadata, which every
  migration's work item store then downloads again, and on 2026-12-02 that filled 186 GB of cache in 90 minutes. Each
  test org keeps one Git repo, `amte2e-pool-leases`, in the pool project `amte2e-pool-01`, which is reserved for it:
  it is never listed, taken or cleared. Each slot has at most one branch, `lease/<NN>`, whose tip commit message holds
  `slot`, `project`, `machine`, `pid`, `run`, `item`, `label`, `claimed` and `expires` (UTC). Every write is a
  compare-and-swap the service enforces: a take creates the branch (refused if it exists), a renewal and a give-back
  update or delete it only if it is still the commit that was read. The lease lasts two hours and is renewed on every
  take and give-back. The holder is the proof (`AMTE2E_POOL_OWNER`, `<pid>:<run>`), so seeds it starts share its
  leases; it renews them before each migration and assertion, only while at least 15 minutes are left. An expired lease,
  or one whose holder is a process on this machine that has exited (Orphaned), may be taken over: the taker deletes it
  only if it is still the commit it read. The holder re-reads its lease before every destructive step and stops if it is
  no longer its own. A lease whose text cannot be read matches no project, so it blocks nothing; `-ClearPool` removes
  it. A process that takes a project without `AMTE2E_POOL_OWNER` is the owner itself, with its own pid, so its leases
  read as Orphaned once it exits. A clean-up started while a stopped run is still exiting finds its lease Held: it
  keeps that project and the process it uses, and prints "its run (pid N) is still running here; run the clean-up
  again once it has exited". The pool logic in `E2EPool.ps1` calls only the store in
  `E2EPoolLeaseStore.GitRef.ps1`, so another store, such as an Azure
  Blob lease, can replace it. `Initialize-E2EPool.ps1` creates the lease repo once; `Remove-E2EObjects.ps1 -ClearPool`
  also deletes stray lease records and lease teams left by earlier harness versions, and
  `Test-E2EPool.ps1 -CheckLeaseStore` checks the store live, including two processes racing for one slot.
- **Unavailable Azure DevOps.** Azure DevOps sometimes answers with an HTML page (a throttle or sign-in page) instead
  of JSON, or with HTTP 429 or 503. A read that gets one waits 15, 30, 60, 60 and then 60 seconds and reads again,
  6 tries and about 3¾ minutes in all, so a short outage is ridden out; JSON that comes back as text is still a good answer. A write is not sent again, since it may have been applied.
  If it keeps happening, the run stops with one line naming the call and the organisation, and every lease is kept, so
  a later run can take it over once it expires. An unreadable reply is never read as an empty list or as "no lease".
  A proof stopped this way names the held projects first, one line per project and org (or says it could not list them),
  then gives the `Remove-E2EObjects.ps1 -Prefix amte2e-<item>-` line and the stop line (`Get-E2EPoolKeptReport`).
- **Tokens.** Each scenario's run gets its own token (#3362): `proof.ps1` fetches one at the start of every scenario, and the
  seed, the migration and the assert are separate processes that fetch their own; scenario scripts that send requests
  themselves (git, a web page) use `Get-E2EAuthHeader`, never their own `az` call. `az` cannot be made to issue a new
  token: `--resource` and every `--scope` spelling return its cached one until about 5 minutes before it expires. So
  before every request a token with under 5 minutes left is fetched again, which is when `az` issues a new one, and no
  run outlives its token, however long it takes; a proof needs no wait for a long-lived token before it starts.
- **Another run's process change.** While another run switches one of its projects between processes in the same org,
  the org's process metadata is briefly inconsistent, and a migration reading it can fail a work item with `VS402805`
  naming that other run's process. When every work item a proof's migration failed failed only that way, and the
  process named is not one of the scenario's own, the proof says so and runs the migration once more after a minute
  (#3362); the tool skips what it already migrated. `VS402805` on the scenario's own process still fails it.
- **Renamed projects.** REST answers to a renamed project before the work item store does, and the migration tool
  finds its project in the work item store. So a project is handed out only once a WIQL query naming it is accepted;
  until then Azure DevOps answers "not found in hierarchy", and the pool waits up to 2 minutes.
- **Clear.** Work items are destroyed (not left in the recycle bin; Test Cases through the test case API). Shared
  Steps and Shared Parameters can't be deleted by any REST API (only in the web portal), so they are kept as
  leftovers: retitled `amte2e-pool leftover`, moved to the area `pool-leftovers`, every link removed. Every harness
  query leaves them out (`Get-E2EPoolLeftoverFilter`, used by `Get-E2EAllWorkItems` and by the `sharedsteps` and
  `testplans` source queries). A migration copies the leftover title, so after the work items are cleared every
  leftover-titled item is made a leftover too (moved, links removed). Test plans and runs, build and release
  definitions, variable groups, service connections, environments, wikis, extra dashboards, queries, extra teams, area
  and iteration children and tags are deleted, and the Overview dashboards kept but emptied of widgets; the repos are
  replaced by one new empty repo. Azure DevOps can keep listing a deleted repo for a while, so the clear waits, polling
  every 5 seconds for up to 5 minutes, until the listing is the new repo by id and nothing else, three reads in a row (the listing can show the deleted repo again after one good read). Past that it stops and
  names each stale repo (name and id) and the seconds waited, and the lease is kept. "Cleared" is checked by
  an inventory of those surfaces read from the service (`Get-E2EPoolInventory`), not by the clearing code's own list.
  A repo it cannot read still counts as `-1`, and the failure says which repo and why.
- **Adding projects.** `src/AzureDevOpsMigration.E2EScenarios/Initialize-E2EPool.ps1` renames idle scratch projects (no lease, nothing changed in
  24 hours, or named with `-Include` by their owner) to `amte2e-pool-NN`. It never touches `migrationSource1` or
  `migrationTarget1`, skips any project whose process is not Agile or inherited from Agile (a take could never switch
  it), creates nothing, supports `-WhatIf`, and changes nothing on a second run.
- **The two exceptions.** `linkscope` needs a work item that can't be read, which only a deleted project gives (deleting
  the work item removes its links too). Its `*-gone` project is created and deleted with `New-E2EDisposableProject` /
  `Remove-E2EDisposableProject`, which allow only `*-gone` in `nkdagility-adomt-source` and `*-fresh` in
  `nkdagility-adomt-target`. The `*-fresh` project is `wicore-fresh`'s brand-new migration target, deleted by the proof
  after the scenario: the one project a run makes in the target org, and only with `AMTE2E_FRESH_PROJECTS=1`.

## Who owns which objects

Every scratch process name starts with a prefix, and a leased pool project's lease carries the name its run asked for, as its label. Every
field a scenario creates is named `amte2e<issue>…` (reference `Custom.amte2e<issue>…`), carrying the number of the issue
it belongs to. For example, the `fields` and `procdef` scenarios came from #3227, so their fields are
`amte2e3227IssueOnly`, `amte2e3227Legacy` and `amte2e3227Ticket#`. A pool project belongs to whoever holds its lease.

| Run | Pool projects | Processes | Fields | Exit |
|---|---|---|---|---|
| `-Prefix amt<issue>-` or `-Prefix amte2e-<issue>-` | given back if leased under the prefix and its run has expired or exited | those starting with the prefix | `Custom.amte2e<issue>…`, but not a longer number that starts with it | 0 |
| any other `-Prefix`, such as `amte2e-fields-` | given back if leased under the prefix and its run has expired or exited | those starting with the prefix | none, with the warning "Cannot map prefix" | 1 |
| `-Prefix amte2e-`, `amte2e` or empty | refused before anything is changed | none | none | error |
| no `-Prefix`, `-All` or `-ClearPool` | refused before anything is changed | none | none | error |
| `-All` | every leased one given back whose run has expired or exited, whatever its harness name (`amte2e-*` or `amt<issue>-*`); the lease is checked again at the reset, so one claimed since the listing is kept | every `amte2e-*` | every `Custom.amte2e*` | 0 |
| `-ClearPool` | every leased one given back, whoever holds it (each holder is printed first) | none | none | 0, or 1 if one could not be given back |
| `-OlderThanHours 36 -SkipFields` | given back if its lease names a proof run at least 36 hours old, at most 3 per sweep | `amte2e-<item>-p<run>-…` whose run id starts with a `MMddHHmm` date at least 36 hours old in any time zone (62 by this machine's clock), deleted by the id checked for users; `-fresh` projects of such runs are deleted and destroyed first, unless their run still holds a pool lease | none | 0, or 1 if something could not be removed |

## What each proof run deletes (#3389)

Each proof run (`.specify/memory/proof.ps1`) cleans up after itself and before itself:

- **Before it creates anything**, it runs `Remove-E2EObjects.ps1 -OlderThanHours 36 -SkipFields` on both test orgs. Only
  names matching `^amte2e-<item>-p<MMddHHmm>` count. The date is the creating machine's local time and has no year:
  it is read in the latest year that puts it no more than 26 hours ahead (so `0101…` read on 31 December is next
  year's). Machines' clocks can differ by up to 26 hours, so a run counts as old only when it started at least
  36 + 26 hours ago by this machine's clock; younger runs are kept as too young. A `-fresh` project is also kept while
  its run still holds a pool lease in either org. Leases the sweep takes over are its own, not the proof's, so a
  failed give-back never fails the proof. A process deleted by another run since it was listed counts as removed.
  Undated run ids, pool slots, the lease-store project and guarded projects are never touched. A process a project
  still uses is kept as in use. The sweep stops after 50 deletes or 5 minutes and lists what it left for the next
  run. Its errors never fail the proof, except Azure DevOps being unavailable.
- **After each scenario's give-back, and again in its `finally`**, it deletes that run's `-fresh` project (destroyed
  where Azure DevOps allows) and then its scratch processes, retrying "in use". A `-fresh` project it cannot delete
  is reported under "NOT RELEASED" and fails the run, like any project the run could not give back. A process it
  cannot delete is listed under "NOT DELETED" and does not fail the run. On an outage the STOPPED line still prints
  last.

A run id given with `-RunId` that starts with 8 digits must be a `MMddHHmm` within an hour of now, so its date always
says when the run started. A hard-killed run leaves at most its current scenario's objects, for up to 36 hours.

A scratch project that is not in the pool is left and reported ("kept project …"); add it with `Initialize-E2EPool.ps1`.
The mapping is `Get-E2EFieldFilter` in `src/AzureDevOpsMigration.E2EScenarios/E2EAzDo.psm1`, next to `Assert-E2EName`, which decides which names the
harness may touch at all.

## Dry run

`-WhatIf` lists every pool project it would give back ("would release …"), and every recycled project, process and
field it would delete ("would delete …"), and changes nothing. Every run first prints its field filter.

```powershell
./src/AzureDevOpsMigration.E2EScenarios/Remove-E2EObjects.ps1 -Prefix amte2e-3278- -WhatIf
./src/AzureDevOpsMigration.E2EScenarios/Remove-E2EObjects.ps1 -Prefix amte2e-3278-
./src/AzureDevOpsMigration.E2EScenarios/Remove-E2EObjects.ps1 -All
./src/AzureDevOpsMigration.E2EScenarios/Remove-E2EObjects.ps1 -ClearPool -WhatIf
```

Projects deleted before the pool existed stay in the recycle bin until the service purges them. They are reported as
leftovers.

## Local run folders and the object-model cache (#3418)

Every run of `adapters/admt/Invoke-MigrationE2E.ps1` gets its own folder, `<root>\<item>\<run>`, holding the copied build
and the run's own object-model cache (`cache`), passed to the tool as `MigrationTools__ObjectModelCacheDirectory` and
printed as `CACHE: <folder>`. So no run writes to the shared `%LOCALAPPDATA%\Microsoft\Azure DevOps\11.0`, and no run's
cache growth or cache wipe reaches another run or a migration on the same machine. A build without the setting ignores
it and uses the shared folder as before.

- `<root>` is `AMTE2E_TEMP_ROOT` when set, else `D:\temp` where a D: drive exists, else the system temp folder.
- `<item>` is `-Item`, else `AMTE2E_ITEM`, else the number in `.specify/items/current.json`, else `no-item`.
- The folder is removed when the run ends, on success and on failure. Its `owners.json` records the harness and the
  tool as process id plus start time. Before each run, folders of the same item whose owners have all exited (a killed
  run) are removed; a folder with a live owner, with no owner record, or of another item is never touched. A reused
  process id never counts as a live owner, and a tool still running after its harness was killed keeps its folder.
- `MigrationTools.Clients.TfsObjectModel.Tests` does the same in its assembly initialise (`TestRunCacheFolder`), with
  `<root>\<item>\tests-<pid>`, removed in its assembly clean-up.

Module: `src/AzureDevOpsMigration.E2EScenarios/E2ERunFolder.psm1`.

## Tests

`tests/Remove-E2EObjects.Tests.ps1` and `tests/E2EPool.Tests.ps1` (Pester 5+) cover the mapping, the refusals,
`-WhatIf`, `-ClearPool`, leases, take and give-back, with every Azure DevOps call mocked.
`tests/E2ERunFolder.Tests.ps1` covers the run folder's root, item, owners and the sweep of killed runs.
The CI of nkdAgility/azure-devops-migration-e2e-scenarios runs them.
`src/AzureDevOpsMigration.E2EScenarios/Test-E2EPool.ps1 -Case Cycle | Race | Lease | Scenario` checks the pool live on the test orgs.
