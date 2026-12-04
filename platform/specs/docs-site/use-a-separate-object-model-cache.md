---
applyTo: "docs/content/docs/how-to/use-a-separate-object-model-cache/index.md"
---

# Separate object-model cache page

What the how-to page at `docs/content/docs/how-to/use-a-separate-object-model-cache/index.md` must say, so it matches
`platform/specs/tfs-object-model/work-item-store.md` (#3418).

- The shared default folder, `%LOCALAPPDATA%\Microsoft\Azure DevOps\11.0`, is never cleared and is shared by every
  migration of the same Windows user, including its growth limit and the client's own wipe of a cache it cannot open.
- The setting `MigrationTools:ObjectModelCacheDirectory`, in the configuration file or as the environment variable
  `MigrationTools__ObjectModelCacheDirectory` (which wins), replaces the `11.0` folder for the whole migration.
- The folder is created if missing; one that cannot be created stops start-up with a message naming the setting.
- The log names the folder on each guarded step; the 20 GB growth limit then measures only that folder.
- A new folder starts empty, so metadata is downloaded again; the tool never deletes the folder; unset keeps today's
  behaviour; other libraries' folders (`12.0`) are not moved.
