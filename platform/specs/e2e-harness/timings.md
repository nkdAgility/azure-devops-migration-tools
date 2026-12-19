# Proof timings

> The harness and ADMT's scenarios live in [azure-devops-migration-e2e-scenarios](https://github.com/nkdAgility/azure-devops-migration-e2e-scenarios), loaded here by `tools/Use-E2EScenarios.ps1` at a pinned version. Paths below are in that repo.

Every proof run (`.specify/memory/proof.ps1`) that reaches its first scenario ends with a table of how long the run
and each scenario took, one summary line, and the same data in `proof-timings.json` (#3391). They come after the last
give-back and before the proof's closing lines (`not covered ...`, then `NOT RELEASED`, the failure or the pass line),
which keep their wording, order and exit code. On an outage `STOPPED: ...` is still the last line. A run that ends
before its first scenario (another proof in the worktree, a run id in use) prints none, and nor does a killed run.

## The table

One row per scenario the run was to cover, times as `m:ss`:

`scenario | result | start | end | total | setup | pool | seed | migration | assert | give-back | other | wait: outage | process | other`

- **result**: `passed`, `failed`, `stopped` (running when an outage stopped the run), `not run`, `skipped` (for
  example `wicore-fresh` without `AMTE2E_FRESH_PROJECTS`) or `not covered` (no seed, config and assert).
- **setup**: creating the scenario's scratch process. **pool**: taking pool projects in the seed. **seed**: the rest
  of the seed. **migration**, **assert**: those steps, including a lease renewal before them and the 60-second wait
  before a migration is retried after another run's process change. **give-back**: giving the scenario's projects
  back, at the start of the next scenario's turn or at the end of the run. **other**: the scenario's time in none of
  these (token fetch, config rewrite).
- **wait**: how much of those phases was waiting, by kind. Waits are part of their phase's time, not added to it.

Then one summary line:

`proof timing: <result> in <h:mm:ss> (<n> scenarios: <p> passed, <f> failed, <o> not run); waiting <w> of it (outage <a>, process <b>, other <c>, pool take <d>)`

The run's result is `passed`, `failed`, `stopped`, `not released`, `nothing run` or `error` (an unexpected error, for
which the table is printed before the error is rethrown); it is `passed` only when the exit code is 0. Two more lines
may follow the table: `waiting is incomplete for: <scenarios>` when a wait record could not be read (a child that
crashed mid-write), and `proof-timings.json not written: <reason>`. Timing never changes the proof's result.

## Which waits are counted

Every wait in `src/AzureDevOpsMigration.E2EScenarios/E2EAzDo.psm1`, `E2EPool.ps1` and `proof.ps1` goes through `Wait-E2E -Kind` or
`Measure-E2EWait`, which append one line `{scenario, phase, kind, seconds}` to the run's `waits.jsonl`
(`AMTE2E_WAITS_LOG`; the proof sets `AMTE2E_TIMING_SCENARIO` and `AMTE2E_TIMING_PHASE` before each step, so the seed's
and assert's own processes record theirs too). A Pester test fails on any other `Start-Sleep` in those files.

- **outage**: Azure DevOps unavailable or busy: one wait per retry, from the start of its first failed request
  (including time that request hung) to the answer or the stop.
- **process**: a pool project's process switch, and the proof's 60-second wait before migrating again.
- **other**: every other harness wait: a new project appearing in the hierarchy, the project-creation retries,
  operation polls, repo settling, rename retries.
- **pool take**: the whole of taking a pool project, including this run's own clearing and labelling of it, but not a
  process switch or outage inside it, which are shown as process and outage waits.

There is no lease wait: the pool fails at once when no project is free. Not counted as waits, but in their phase: a
scenario script's own sleeps, and the migration tool's own retries.

## proof-timings.json

In the run's work folder, `<temp>/amtproof-<item>-<run>/`, beside the scenario logs. Attach it to the item or pull
request as evidence. `schemaVersion` 1; a new field is added without changing it, a renamed or removed one changes it.

- `item`, `runId`, `head` (the worktree's HEAD when the run started; the build the run used may differ),
  `startedAt`, `endedAt`, `totalSeconds`, `result`, `waitsIncomplete`
- `scenarios`: per scenario `name`, `result`, `reachedPhase`, `startedAt`, `endedAt`, `seconds`,
  `phases` (`setup`, `poolTake`, `seed`, `migration`, `assertions`, `giveBack`, `other`) and
  `waits` (`outage`, `process`, `other`)
