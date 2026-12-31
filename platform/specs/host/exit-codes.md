# Host: exit codes

How `devopsmigration` decides the exit code of a run.

## The codes

| Code | When |
| --- | --- |
| 0 | The command finished and reported success. |
| 1 | `execute`: the migration run failed (a processor failed, was stopped by validation, or could not migrate every item), the options are invalid, or the command threw. `init` and the configuration builder: the command threw. |
| -1 | The configuration file does not match the schema, either before the host starts or when `execute` checks it. Also a command that threw before its own handling (`CommandBase`). |
| other | A command-line parse error from Spectre.Console.Cli. |

## Who stores the code and who stops the host

1. A command (`CommandBase.ExecuteAsync`) returns its code. Commands never call `IHostApplicationLifetime.StopApplication()`.
2. `SpectreConsoleWorker` (Spectre.Console.Extensions.Hosting) stores that code, then stops the host.
3. When the host stops, the worker's `StopAsync` copies the stored code into `Environment.ExitCode`.
4. `Program.Main` returns `Environment.ExitCode` after `RunConsoleAsync` returns.

The order matters. If a command stopped the host itself, the host could run step 3 before step 2, and a failed run would exit 0 (#3505). `CommandExitCodeTests` in `MigrationTools.Host.Tests` fails if any command calls `StopApplication()`, or if the code is lost when the worker stores it late.

## Not covered

- `Environment.Exit(...)` calls (the version-check prompt in `CommandBase`, and `InitMigrationCommand`) end the process directly, outside this flow.
- Ctrl+C during a run.
