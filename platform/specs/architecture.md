# Azure DevOps Migration Tools - Copilot Instructions

This document provides GitHub Copilot with information about the Azure DevOps Migration Tools application structure, executables, and key components to enable better code assistance.

## Overview

The Azure DevOps Migration Tools is a comprehensive solution for migrating work items, test cases, and other artifacts between Azure DevOps organizations and Team Foundation Server (TFS) instances. The solution consists of multiple executable assemblies, each serving different purposes and runtime environments.

## Executable Assemblies

### 1. MigrationTools.ConsoleCore

**Path:** `src/MigrationTools.ConsoleCore/Program.cs`

**Purpose:** Modern .NET 8.0 console application for Azure DevOps migrations using REST API clients only. This is the lightweight, cross-platform version of the migration tools.

**Starts With:** `MigrationToolHost.CreateDefaultBuilder(args)` followed by `hostBuilder.RunConsoleAsync()`

**Target Framework:** .NET 8.0

**Assembly Name:** `devopsmigration`

**Dependencies:**
- `MigrationTools.Host` - Common hosting infrastructure
- `MigrationTools.Clients.AzureDevops.Rest` - REST API client for Azure DevOps
- OpenTelemetry packages for monitoring
- Azure Monitor for telemetry export

**Key Features:**
- REST API-based migrations only
- Cross-platform compatibility
- Minimal dependency footprint
- Modern .NET runtime

**Environment Requirements:**
- .NET 8.0 runtime
- Network access to Azure DevOps REST APIs
- Configuration file (typically `configuration-default.json`)

**Copilot Agent Notes:** This is the modern, REST-only version of the migration tool. When suggesting code changes, prefer REST API patterns and modern .NET 8.0 features. This executable doesn't include TFS Object Model capabilities.

---

### 2. MigrationTools.ConsoleFull

**Path:** `src/MigrationTools.ConsoleFull/Program.cs`

**Purpose:** Full-featured .NET Framework 4.7.2 console application that supports both legacy TFS Object Model and modern REST API migrations. This is the most comprehensive version of the migration tools.

**Starts With:** Assembly loading, activity tracking setup, then `MigrationToolHost.CreateDefaultBuilder(args)` followed by `hostBuilder.RunConsoleAsync()`

**Target Framework:** .NET Framework 4.7.2

**Assembly Name:** `devopsmigration`

**Dependencies:**
- `MigrationTools.Host` - Common hosting infrastructure
- `MigrationTools.Clients.TfsObjectModel` - Legacy TFS Object Model client
- `MigrationTools.Clients.AzureDevops.Rest` - REST API client
- `MigrationTools.Clients.FileSystem` - File system operations
- `Microsoft.TeamFoundationServer.ExtendedClient` - TFS integration
- OpenTelemetry packages for monitoring

**Key Features:**
- Full TFS Object Model support
- Dynamic assembly loading for client assemblies
- Comprehensive migration capabilities
- Activity tracking and telemetry

**Special Initialization:**
```csharp
// Dynamically loads client assemblies at startup
string[] clientAssemblies = { 
    "MigrationTools.Clients.TfsObjectModel.dll", 
    "MigrationTools.Clients.FileSystem.dll", 
    "MigrationTools.Clients.AzureDevops.Rest.dll" 
};
```

**Environment Requirements:**
- .NET Framework 4.7.2 runtime
- Windows environment (due to TFS Object Model dependencies)
- TFS/Azure DevOps connectivity
- Various configuration files (`configuration-classic.json`, etc.)

**Copilot Agent Notes:** This is the full-featured version supporting both TFS Object Model and REST API patterns. When working with this application, TFS Object Model code requires Windows and specific TFS assemblies, while REST API code is cross-platform.

---

### 3. MigrationTools.ConsoleDataGenerator

**Path:** `src/MigrationTools.ConsoleDataGenerator/Program.cs`

**Purpose:** Development and documentation utility that generates YAML and Markdown files by reflecting over the migration tools' types and options. Used for auto-generating documentation.

**Starts With:** Standard `Main(string[] args)` with assembly loading and reflection

**Target Framework:** .NET 8.0

**Dependencies:**
- All MigrationTools client assemblies for reflection
- `Microsoft.Extensions.Options` for configuration binding
- `YamlDotNet` for YAML serialization
- `Microsoft.Extensions.Configuration` for configuration management

**Key Features:**
- Assembly reflection to discover types
- Automatic YAML data generation
- Markdown documentation generation
- Hugo data files (YAML) and JSON schemas
- Configuration type discovery

**Output Locations:**
- YAML data: `docs/data/classes/` (`reference.<type>.<name>.yaml`), read by each page's `dataFile`
- JSON schemas: `docs/static/schema/` (`schema.<type>.<name>.json` and `configuration.schema.json`), read by each page's `schemaFile`

The documentation site is built with Hugo (`docs/hugo.yaml`). Reference pages are hand-written under `docs/content/docs/reference/` and render the generated data with the `class-options`, `class-sample` and `class-schema` shortcodes.

**Type Discovery:**
Discovers and documents:
- `IProcessorOptions` implementations
- `IToolOptions` implementations  
- `IFieldMapOptions` implementations
- `IProcessorEnricherOptions` implementations
- `IEndpointOptions` implementations
- `IEndpointEnricherOptions` implementations

**Environment Requirements:**
- .NET 8.0 runtime
- Write access to documentation folders
- `appsettings.json` configuration file

**Copilot Agent Notes:** This is a development utility for documentation generation. When modifying migration tool types, consider whether documentation regeneration is needed. The tool uses reflection extensively, so be aware of type discovery patterns when adding new options or implementations.

---

### 4. MigrationTools.Telemetery

**Path:** `src/MigrationTools.Telemetery/Program.cs`

**Purpose:** Azure Functions application for collecting and processing telemetry data from migration tool usage. Provides insights and monitoring capabilities.

**Starts With:** `HostBuilder().ConfigureFunctionsWebApplication()` pattern with `host.Run()`

**Target Framework:** .NET 8.0

**Runtime:** Azure Functions v4

**Dependencies:**
- `Microsoft.Azure.Functions.Worker` - Azure Functions runtime
- `Microsoft.Azure.Functions.Worker.Extensions.Http` - HTTP trigger support
- `Microsoft.ApplicationInsights.WorkerService` - Application Insights integration
- `OxyPlot` packages for chart generation
- `System.Drawing.Common` for graphics operations

**Key Features:**
- Azure Functions Worker model
- Application Insights telemetry collection
- HTTP trigger functions
- Chart and visualization generation
- ASP.NET Core integration

**Configuration Files:**
- `host.json` - Azure Functions host configuration
- `local.settings.json` - Local development settings

**Environment Requirements:**
- Azure Functions runtime
- Application Insights instance
- Azure hosting environment or local Azure Functions Core Tools

**Copilot Agent Notes:** This is an Azure Functions application using the isolated worker model. When working with this code, use Azure Functions patterns and Application Insights telemetry practices. Consider scalability and stateless function design patterns.

---

## Common Infrastructure

### MigrationToolHost

**Location:** `src/MigrationTools.Host/MigrationToolHost.cs`

**Purpose:** Provides common hosting infrastructure for console applications, including configuration, logging, dependency injection, and CLI command setup.

**Key Services:**
- Serilog logging with file and console outputs
- Configuration from JSON files, environment variables, and command line
- OpenTelemetry integration for monitoring
- Spectre.Console for CLI interface
- Dependency injection container setup

**CLI Commands:**
- `execute` - Runs migration processors from configuration
- `init` - Creates default configuration files or applies templates
- `upgrade` - Upgrades configuration files to newer versions
- `builder` - Interactive configuration file editor (hidden)

**Configuration Sources:**
1. `appsettings.json` (base directory)
2. Configuration file specified via `--config` parameter
3. Environment variables
4. Command line arguments

**Copilot Agent Notes:** The MigrationToolHost provides the foundation for all console applications. When adding new CLI commands or services, follow the established patterns using Spectre.Console and the dependency injection container. Configuration follows the standard .NET configuration hierarchy.

---

## Utility Scripts

### GenerateDocs.ps1

**Path:** `GenerateDocs.ps1` (repository root)

**Purpose:** PowerShell wrapper script that provides a convenient way to build and run the `MigrationTools.ConsoleDataGenerator` from the repository root. This script automates the documentation generation process with proper error handling and user feedback.

**Usage:**
```powershell
# Basic usage
.\GenerateDocs.ps1

# Use Release configuration
.\GenerateDocs.ps1 -Configuration Release

# Enable verbose output
.\GenerateDocs.ps1 -Verbose

# Combine options
.\GenerateDocs.ps1 -Configuration Release -Verbose
```

**Key Features:**
- Builds the `MigrationTools.ConsoleDataGenerator` project automatically
- Runs the documentation generator with proper error handling
- Provides colored output with progress feedback
- Shows summary statistics of generated files
- Supports Debug/Release configurations
- Uses PowerShell's built-in `-Verbose` parameter for detailed output

**Generated Output:**
- YAML data files in `docs/data/classes/` for the Hugo site
- JSON schemas in `docs/static/schema/`
- Progress feedback showing file counts and generation status

**Environment Requirements:**
- PowerShell 5.0+ or PowerShell Core
- .NET 8.0 SDK (for building the generator project)
- Write permissions to documentation directories

**Error Handling:**
- Validates project existence before execution
- Checks build success before running generator
- Provides clear error messages with exit codes
- Returns to original directory on completion or failure

**Copilot Agent Notes:** This script should be used instead of manually navigating to the ConsoleDataGenerator directory. When documentation updates are needed, recommend using this script for consistency. The script follows PowerShell best practices with proper parameter validation, error handling, and user feedback.

### adapters/admt/Invoke-MigrationE2E.ps1

**Path:** `adapters/admt/Invoke-MigrationE2E.ps1`

**Purpose:** Runs a built `MigrationTools.ConsoleFull` against the test organisations, signing in with Microsoft Entra ID by default, for end-to-end validation of a change. See [Validating Changes End to End](#validating-changes-end-to-end).

**Usage:**
```powershell
.\adapters\admt\Invoke-MigrationE2E.ps1 -Config .\my-scenario.json
.\adapters\admt\Invoke-MigrationE2E.ps1 -Config .\my-scenario.json -Filter '.'   # full output
```

**Parameters:** `-Config` (required), `-RepoRoot`, `-BuildOutput` (default `src\MigrationTools.ConsoleFull\bin\Debug\net472`), `-Filter` (regex for the output lines to show), `-AllowedOrganisation` (orgs the config may target; defaults to the test orgs).

**Requirements:** Windows PowerShell 5.1 or PowerShell 7+, a Debug build of `MigrationTools.ConsoleFull`, and `az login` as an identity with access to the test orgs. Set `AMT_TEST_PAT` only to use a PAT instead.

---

### src/AzureDevOpsMigration.E2EScenarios/Remove-E2EObjects.ps1

**Path:** `src/AzureDevOpsMigration.E2EScenarios/Remove-E2EObjects.ps1`

**Purpose:** Cleans up e2e scratch objects in the test organisations: gives back the pool projects (`amte2e-pool`, never deleted), then deletes inherited processes and `Custom.amte2e*` fields, in that order, and lists leftovers. A process that a project or a leased pool project is still on is kept (`kept process …: in use by …`) for a later clean-up, so another run's proof is never broken; an unavailable Azure DevOps stops it with one line, and no delete is sent again.

**Usage:**
```powershell
.\src\AzureDevOpsMigration.E2EScenarios\Remove-E2EObjects.ps1 -Prefix amte2e-3278- -WhatIf   # list what one issue's cleanup would do
.\src\AzureDevOpsMigration.E2EScenarios\Remove-E2EObjects.ps1 -Prefix amte2e-3278-           # clean up one issue's objects
.\src\AzureDevOpsMigration.E2EScenarios\Remove-E2EObjects.ps1 -All                           # clean up every e2e object
.\src\AzureDevOpsMigration.E2EScenarios\Remove-E2EObjects.ps1 -ClearPool                     # give back every leased pool project, whoever holds it
```

**Parameters:** `-Prefix`, `-All` or `-ClearPool` (one is required), `-Organisations` (defaults to the test orgs), `-WhatIf`.

**Scope:** no run deletes a project. `-Prefix amt<issue>-` or `amte2e-<issue>-` gives back that issue's leased pool projects and deletes its processes and the fields named `Custom.amte2e<issue>…`, but not those of a longer number that starts with it. Any other prefix, such as `amte2e-fields-`, gives back its pool projects and deletes its processes but no fields, warns, and exits 1. A prefix that every e2e object starts with (`amte2e-`, `amte2e`, or empty) is refused; use `-All`. Every field a scenario creates is named `amte2e<issue>…`, with the number of the issue it belongs to, so an issue's cleanup removes all its fields.

**Tests:** `tests/Remove-E2EObjects.Tests.ps1` and `tests/E2EPool.Tests.ps1` (Pester 5+, every Azure DevOps call mocked), run by the CI of nkdAgility/azure-devops-migration-e2e-scenarios.

---

## Architecture Patterns

### TFS Object Model vs REST API

The migration tools support two primary approaches for connecting to Azure DevOps and TFS:

**TFS Object Model Approach:**
- Based on legacy TFS Object Model patterns
- Requires Windows environment and specific TFS assemblies
- Available primarily in MigrationTools.ConsoleFull
- Provides deep integration with TFS/Azure DevOps

**REST API Approach:**
- Uses modern REST API clients
- Cross-platform compatibility
- Available in both console applications but primary in ConsoleCore
- Configuration-driven endpoint and processor registration

### Configuration Templates
Available templates for `init` command:
- `Basic` - Simple migration setup
- `WorkItemTracking` - Work item migration focus
- `PipelineProcessor` - Pipeline migration setup
- `Reference` - Complete feature set with all options

**Copilot Agent Notes:** When suggesting code modifications, consider whether TFS Object Model or REST API patterns are more appropriate. REST API patterns are preferred for new development and cross-platform scenarios, while TFS Object Model may be necessary for specific legacy TFS compatibility requirements.

## Validating Changes End to End

Unit tests are not enough for changes to migration behaviour, exit codes, validation or error handling. Prove the change by running the built tool against the test organisation.

- **Test environment:** two dedicated organisations, `https://dev.azure.com/nkdagility-adomt-source` and `https://dev.azure.com/nkdagility-adomt-target`, defined as code in `infra/test-env/` (see `CONTRIBUTING.md`, "Running the tests"). No credential is committed: sign in with `az login` (Microsoft Entra ID). Never print, log or commit a token.
- **Harness:** build `MigrationTools.ConsoleFull`, then run `adapters/admt/Invoke-MigrationE2E.ps1 -Config <scenario.json>`. It refuses any config whose endpoints are outside the test organisations, switches every endpoint to `AuthenticationMode` `EntraId` through the endpoint environment-variable overrides (TFS and REST, any endpoint name), restores any existing values afterwards, prints `EXIT CODE` and exits with it. The tool runs from `-LogDirectory` (default: a new temp folder that is kept), so its logs are written to `logs\<timestamp>` there; the folder is printed as `LOGS`. If `AMT_TEST_PAT` is set it uses that PAT instead and masks it in output. Scenario files need no token.
- **Processors:** the configuration schema requires `SourceName` and `TargetName` on every processor.
- **Reflected ID field:** the target process must have `Custom.ReflectedWorkItemId` (or the configured field) on every work item type that is validated, not just the ones being migrated. Use an inherited process for scratch projects.
- **Projects:** take your own scratch source/target projects for the change from the scratch project pool (for example `amt<PR>-src` / `amt<PR>-tgt`) with `New-E2EProject`, and seed only the work items the scenario needs. Do not modify projects used by the automated tests.
- **Scratch project pool:** the harness never creates or deletes a project, because a deleted project counts toward the organisation's 1,000-project limit for about 28 days. Each test org keeps a fixed pool of projects named `amte2e-pool-NN`. `New-E2EProject` claims a free one by creating the team `amte2e-pool-lease` in it (Azure DevOps refuses a second team of that name, so only one run gets it, on any machine), clears it, switches it to the requested process, and returns it under its own name, `amte2e-pool-NN`: a pool project is never renamed, because the migration tool's work item store can trail a rename by many minutes (#3366). The name the seed asked for is recorded in the lease as its label; the seed uses the returned name, `proof.ps1` looks each label up after the seed (`Resolve-E2EPoolName`) for the migration config and the assertions, and `Invoke-MigrationE2E.ps1` does the same for a config that names a label. `Remove-E2EProject` gives it back: it clears it, switches it back to `amte2e-agile` and deletes the lease team. A lease lasts two hours and is renewed as the run goes; an expired lease, or one held by a process on this machine that has exited, can be taken over. `src/AzureDevOpsMigration.E2EScenarios/Initialize-E2EPool.ps1` adds idle scratch projects to the pool, and `src/AzureDevOpsMigration.E2EScenarios/Test-E2EPool.ps1` checks the pool live. The one exception is `linkscope`, whose `*-gone` project is created and deleted in the source org only (`New-E2EDisposableProject`), because only a deleted project makes a work item unreadable.
- **Before and after:** run each scenario on `main` and on the change, and report both results, including the exit code.
- **Failure scenarios:** cover the failure path as well as the happy path. A reliable way to force a real server-side item failure is to map a work item type to one that is disabled or missing in the target.
- **Report** the scenarios, the observed output lines and the exit codes in the pull request.

## Documentation Synchronization Requirements

### Critical: Keep Documentation in Sync with Code Changes

When modifying any option classes or configuration-related classes, the documentation must be updated to reflect the current code state:

**Classes Requiring Documentation Updates:**
- `IProcessorOptions` implementations (processors configuration)
- `IToolOptions` implementations (tools configuration)  
- `IFieldMapOptions` implementations (field mapping configuration)
- `IProcessorEnricherOptions` implementations (processor enrichers configuration)
- `IEndpointOptions` implementations (endpoint configuration)
- `IEndpointEnricherOptions` implementations (endpoint enrichers configuration)

**Required Steps When Editing These Classes:**

1. **Update XML Documentation Comments:** Ensure all public properties have accurate `<summary>` and `<default>` XML documentation comments that reflect current behavior and default values.

2. **Regenerate Documentation:** Run the `MigrationTools.ConsoleDataGenerator` to regenerate YAML data files and Markdown documentation:
   ```bash
   cd src/MigrationTools.ConsoleDataGenerator
   dotnet run
   ```

3. **Verify Configuration Samples:** Check that generated YAML files in `docs/data/classes/` contain configuration samples that match the actual class properties:
   - Property names must match exactly
   - Default values must be current
   - All required properties must be present
   - Deprecated properties should be removed

4. **Validate Documentation Pages:** Ensure that any code samples in the reference pages under `docs/content/docs/reference/` reflect the current class structure and property names.

5. **Cross-Reference Class Data:** Verify that the documentation accurately represents what is actually in the code by comparing:
   - Property types and names in the class vs. documentation
   - Default values in code vs. samples  
   - Required vs. optional properties
   - XML comments vs. generated descriptions

**Documentation Generation Process:**
The `ConsoleDataGenerator` uses reflection to discover types and generates:
- YAML data files in `docs/data/classes/` (e.g., `reference.processors.*.yaml`)
- JSON schemas in `docs/static/schema/`
- Configuration samples that include all properties with their current default values

**Validation Checklist:**
- [ ] XML documentation comments updated for all modified properties
- [ ] ConsoleDataGenerator executed successfully
- [ ] Generated YAML samples match actual class properties
- [ ] Property types and default values are accurate in documentation
- [ ] No orphaned or outdated property references in samples
- [ ] Markdown documentation reflects current class capabilities

**Why This Matters:**
Users rely on the generated documentation and configuration samples to understand how to configure the migration tools. Outdated documentation leads to configuration errors and user frustration. The reflection-based documentation generation ensures accuracy, but only when the source code contains current and complete XML documentation comments.