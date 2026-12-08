# A release builds what it releases

`.github/workflows/main.yml` decides in `Setup` whether a run is a release (`nkdAgility_RunRelease`): in the
Production and Preview rings it is a release when `ForceRelease` is set or something under `src/` changed. Canary
runs and merge-queue runs are never releases.

## The build job

- `build` runs when the `src` or `automation` path filter matched, or when the run is a release.
- So a forced release (`ForceRelease` with no change the path filters see) builds the commit and the release jobs
  publish the packages that build made.
- A run that is not a release and changes nothing the filters see (docs only) skips `build`; `DocsRelease` accepts
  that skip only when `RunRelease` is `'false'`, and then publishes only if `src/` matches the last successful
  release ([docs-release.md](docs-release.md)).

## Forcing a release of a commit already released

A forced release does not promise a new version. On a commit with no new commits since its tag, GitVersion gives the
same version: the GitHub release is updated in place and Chocolatey refuses to push a version it already has.
