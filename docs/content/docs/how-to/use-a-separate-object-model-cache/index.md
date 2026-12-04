---
title: 'How-To: Give a migration its own object-model cache folder'
description: |
  How to keep the TFS object model's local cache for one migration in a folder of its own, instead of the folder every migration on the machine shares.
short_title: Separate object-model cache
date: 2026-12-04T00:00:00Z

---
## Overview

The TFS object model (the `TfsTeamProjectEndpoint` and the processors that use it) keeps a local cache of each organisation's project metadata. By default every process run by the same Windows user shares one folder for it:

`%LOCALAPPDATA%\Microsoft\Azure DevOps\11.0` (the cache itself is in its `Cache` subfolder)

Nothing ever clears it, so it grows with every organisation you connect to. It is also shared between migrations running at the same time: one migration's cache growth counts against another's limit while the work item store is set up, and when the object model finds a cache it cannot open, it deletes the whole folder, for every migration on the machine.

The setting `MigrationTools:ObjectModelCacheDirectory` gives a migration its own folder instead.

## How to set it

Set it in the configuration file, at the root of `MigrationTools`:

```json
{
  "MigrationTools": {
    "ObjectModelCacheDirectory": "D:\\migration-cache\\customer-a"
  }
}
```

or as an environment variable, which wins over the file:

```powershell
$env:MigrationTools__ObjectModelCacheDirectory = "D:\migration-cache\customer-a"
```

- The folder replaces `...\Azure DevOps\11.0` itself: the cache goes in its `Cache` subfolder. It is created if it does not exist.
- It applies to the whole migration, and is read once, at start-up.
- The log names the folder in use on each step that reads project metadata, for example `Work item store setup started for <organisation> (object model cache folder: <folder>)`. When the setting is not set, it names the shared folder.
- If the folder cannot be created, the migration stops at start-up with a message naming the setting and the folder.
- The limit on cache growth while the work item store is set up (20 GB) then measures only this folder, so other migrations cannot stop this one.

## Things to know

- **A new folder starts empty.** The first connection to each organisation downloads its metadata again. That is usually a few MB per organisation, and more for large ones.
- **The tool does not delete the folder.** Remove it when you no longer need it, once the migration has finished.
- **Leave it unset to keep things as they are.** Without the setting, the tool uses the shared folder exactly as before.
- **Other libraries are not moved.** Folders such as `%LOCALAPPDATA%\Microsoft\Azure DevOps\12.0` belong to other client libraries and stay where they are.
