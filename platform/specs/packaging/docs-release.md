# The docs site shows only what was released

`DocsRelease` in `.github/workflows/main.yml` publishes the Production and Preview docs sites only for the last
successful release, whichever run publishes them (#3438).

## The rule

- The last successful release is the newest GitHub Release for the run's ring whose tag is an ancestor of the commit
  being published. Production counts full releases; Preview counts prereleases tagged `v*-Preview.*`. Drafts never
  count, and a release counts only once its three packages (the zip, the vsix and the nupkg) are uploaded:
  the release is visible before they upload, so a failed upload must not count.
- A run whose `GitHubRelease` succeeded publishes: it is the release.
- Any other run publishes only when nothing under `src/` changed between that release's tag and the commit being
  published. So a docs-only push publishes while the releases are current.
- Otherwise, or when the release cannot be checked, the deploy is skipped and the run summary says why. The job
  stays green.

## Why

The job's `if:` sees only its own run. A push that changes nothing under `src/` skips the build and the release, so
before this rule it deployed docs for any earlier `src/` change whose release had failed or been cancelled by a later
push (cancel-in-progress). The site then described code customers could not install.

## Consequences

- After a failed or cancelled release, docs-only fixes wait for the next successful release.
- Pull request previews (Canary) are not gated: they have no release and are removed when the pull request closes.
