using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.RegularExpressions;
using DotNet.Globbing;
using Microsoft.Extensions.Options;
using MigrationTools.Tools.Infrastructure;
using Serilog;

namespace MigrationTools.Tools
{
    /// <summary>
    /// Configuration options for the TFS Node Structure Tool that migrates and transforms area and iteration path hierarchies between TFS/Azure DevOps projects.
    /// </summary>
    public sealed class TfsNodeStructureToolOptions : ToolOptions, ITfsNodeStructureToolOptions
    {
        /// <summary>
        /// Rules to apply to the Area Path. Is an object of NodeOptions e.g. { "Filters": ["*/**"], "Mappings": [{"Match": "^oldProjectName([\\\\]?.*)$", "Replacement": "targetProjectA$1"}] }
        /// </summary>
        /// <default>{"Filters": [], "Mappings": []}</default>
        public NodeOptions Areas { get; set; } = new NodeOptions();

        /// <summary>
        /// Rules to apply to the Iteration Path. Is an object of NodeOptions e.g. { "Filters": ["*/**"], "Mappings": [{"Match": "^oldProjectName([\\\\]?.*)$", "Replacement": "targetProjectA$1"}] }
        /// </summary>
        /// <default>{"Filters": [], "Mappings": []}</default>
        public NodeOptions Iterations { get; set; } = new NodeOptions();

        /// <summary>
        /// What to do with an area or iteration path used by a work item revision that no mapping matches and that is gone from
        /// the source project (deleted, renamed, or from another project). `PlaceUnderHistorical` creates the path under
        /// `HistoricalPath` on the target and saves the revision on it, so the run carries on. `StopRun` stops the run before
        /// anything is migrated and lists the missing paths. Paths that a mapping matches, and paths still in the source
        /// project, are never placed under `HistoricalPath`.
        /// </summary>
        /// <default>PlaceUnderHistorical</default>
        public RemovedPathsHandling RemovedPaths { get; set; } = RemovedPathsHandling.PlaceUnderHistorical;

        /// <summary>
        /// Where on the target project, below the Area and Iteration roots, paths that are gone from the source are placed.
        /// It can have several levels, for example `Archive\Before2025`. It is only used when `RemovedPaths` is `PlaceUnderHistorical`.
        /// Nodes created here have no dates. Check what is under an existing node of this name before you delete it.
        /// </summary>
        /// <default>Historical</default>
        public string HistoricalPath { get; set; } = "Historical";

        // These options are nullable so that "not set" can be told from "set to false": the configuration binder writes
        // every settable property back with the value its getter returns, so a plain bool would always look set.

        /// <summary>
        /// When true, area and iteration paths that revisions use and that map to the target but are not there yet are created
        /// on the target. Paths gone from the source are handled by `RemovedPaths`, not by this option.
        /// </summary>
        /// <default>false</default>
        public bool? CreateMissingPaths { get; set; }

        /// <summary>
        /// When true, every area and iteration node in the source project is created on the target before work items are
        /// migrated, not only the ones that work items use. `Filters` limit which nodes are copied.
        /// </summary>
        /// <default>false</default>
        public bool? CopyAllSourceNodes { get; set; }

        /// <summary>
        /// By default, only child nodes in node structures are migrated. Turning this on migrates even the root node
        /// (default area/iteration). This is useful, when you do not have any child areas in source, but want to migrate
        /// default area in source to some sub-area in target project. You have to set proper mapping for this to work.
        /// If after mapping the target node is still just root node (so it is not migrated under some child node),
        /// nothing happens, so migrating root nodes works only if they are remapped to some child node in target project.
        /// </summary>
        /// <default>false</default>
        public bool? IncludeRootNode { get; set; }

        /// <summary>Old name of `CreateMissingPaths`.</summary>
        [Obsolete("Use CreateMissingPaths")]
        public bool? ShouldCreateMissingRevisionPaths { get; set; }

        /// <summary>Old name of `CopyAllSourceNodes`.</summary>
        [Obsolete("Use CopyAllSourceNodes")]
        public bool? ReplicateAllExistingNodes { get; set; }

        /// <summary>Old name of `IncludeRootNode`.</summary>
        [Obsolete("Use IncludeRootNode")]
        public bool? MigrateRootNodes { get; set; }

#pragma warning disable CS0618 // the old names are read here on purpose
        /// <summary>The value of `CreateMissingPaths`, or of its old name when only that is set; false when neither is.</summary>
        internal bool CreateMissingPathsEnabled => CreateMissingPaths ?? ShouldCreateMissingRevisionPaths ?? false;

        /// <summary>The value of `CopyAllSourceNodes`, or of its old name when only that is set; false when neither is.</summary>
        internal bool CopyAllSourceNodesEnabled => CopyAllSourceNodes ?? ReplicateAllExistingNodes ?? false;

        /// <summary>The value of `IncludeRootNode`, or of its old name when only that is set; false when neither is.</summary>
        internal bool IncludeRootNodeEnabled => IncludeRootNode ?? MigrateRootNodes ?? false;

        /// <summary>Warnings for the old option names that were set, one per name; empty when only new names are used.</summary>
        internal IReadOnlyList<string> ObsoleteNameWarnings()
        {
            var warnings = new List<string>();
            AddWarning(warnings, "ShouldCreateMissingRevisionPaths", "CreateMissingPaths", ShouldCreateMissingRevisionPaths, CreateMissingPaths);
            AddWarning(warnings, "ReplicateAllExistingNodes", "CopyAllSourceNodes", ReplicateAllExistingNodes, CopyAllSourceNodes);
            AddWarning(warnings, "MigrateRootNodes", "IncludeRootNode", MigrateRootNodes, IncludeRootNode);
            return warnings;
        }
#pragma warning restore CS0618

        private static void AddWarning(List<string> warnings, string oldName, string newName, bool? oldValue, bool? newValue)
        {
            if (oldValue == null)
            {
                return;
            }
            if (newValue == null)
            {
                warnings.Add($"TfsNodeStructureTool option '{oldName}' is obsolete and still works; rename it to '{newName}'.");
            }
            else if (newValue != oldValue)
            {
                warnings.Add($"TfsNodeStructureTool options '{oldName}' ({oldValue}) and '{newName}' ({newValue}) are both set with different values; '{newName}' is used. Remove '{oldName}'.");
            }
            else
            {
                warnings.Add($"TfsNodeStructureTool option '{oldName}' is obsolete and '{newName}' is also set; remove '{oldName}'.");
            }
        }
    }

    /// <summary>What to do with an area or iteration path that no mapping matches and that is gone from the source project.</summary>
    public enum RemovedPathsHandling
    {
        /// <summary>Create the path under `HistoricalPath` on the target and save the revision on it.</summary>
        PlaceUnderHistorical,

        /// <summary>Stop the run before anything is migrated and list the missing paths.</summary>
        StopRun
    }

    public class NodeOptions
    {
        /// <summary>
        /// Limits which source nodes are copied to the target, using glob patterns, for example "migrationSource1\\Team 1,migrationSource1\\Team 1\\**" to match the Team 1 node and all its child nodes. It does not change which paths the work item history needs: every path a revision uses must still exist on the target, be mapped, or be placed under `HistoricalPath`.
        /// </summary>
        /// <default>[]</default>
        public List<string> Filters { get; set; } = [];
        /// <summary>
        /// Rewrites a source path to a target path, using a regular expression `Match` and a `Replacement`. The first rule that matches wins.
        /// A path no rule matches has the source project name replaced by the target project name.
        /// </summary>
        /// <default>[]</default>
        public List<NodeMapping> Mappings { get; set; } = [];
    }

    public class NodeMapping
    {
        /// <summary>
        /// The regular expression to match the node path.
        /// </summary>
        public string Match { get; set; } = string.Empty;

        /// <summary>
        /// The replacement format for the matched node path.
        /// </summary>
        public string Replacement { get; set; } = string.Empty;
    }

    public interface ITfsNodeStructureToolOptions
    {
        public NodeOptions Areas { get; set; }
        public NodeOptions Iterations { get; set; }
    }

    public class TfsNodeStructureToolOptionsValidator : IValidateOptions<TfsNodeStructureToolOptions>
    {
        public ValidateOptionsResult Validate(string name, TfsNodeStructureToolOptions options)
        {
            // Validate Areas
            var areasValidation = ValidateNodeOptions(options.Areas, "Areas");
            if (areasValidation != ValidateOptionsResult.Success)
            {
                return areasValidation;
            }

            // Validate Iterations
            var iterationsValidation = ValidateNodeOptions(options.Iterations, "Iterations");
            if (iterationsValidation != ValidateOptionsResult.Success)
            {
                Log.Debug("TfsNodeStructureToolOptionsValidator::Validate::Fail");
                return iterationsValidation;
            }
            if (options.RemovedPaths == RemovedPathsHandling.PlaceUnderHistorical)
            {
                var historicalPathError = ValidateHistoricalPath(options.HistoricalPath);
                if (historicalPathError != null)
                {
                    return ValidateOptionsResult.Fail(historicalPathError);
                }
            }
            Log.Debug("TfsNodeStructureToolOptionsValidator::Validate::Success");
            return ValidateOptionsResult.Success;
        }

        private const int MaxNodeNameLength = 255;

        // Azure DevOps allows 14 levels: the project, Area or Iteration, the HistoricalPath levels and at least one source path level.
        private const int MaxHistoricalPathLevels = 14 - 2 - 1;

        private static readonly char[] InvalidNodeNameCharacters = { '/', ':', '*', '?', '"', '<', '>', '|', '#', '$', '&', '+' };

        private static readonly HashSet<string> ReservedNodeNames = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        {
            "PRN", "AUX", "NUL", "CON",
            "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9", "COM10",
            "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9"
        };

        private static string ValidateHistoricalPath(string path)
        {
            if (string.IsNullOrWhiteSpace(path))
            {
                return "HistoricalPath must not be empty.";
            }
            if (path.StartsWith("\\") || path.EndsWith("\\"))
            {
                return $"HistoricalPath '{path}' must not start or end with '\\'.";
            }
            var segments = path.Split('\\');
            if (segments.Length > MaxHistoricalPathLevels)
            {
                return $"HistoricalPath '{path}' has {segments.Length} levels; at most {MaxHistoricalPathLevels} are allowed so that the project, Area or Iteration, and at least one source path level still fit in the 14 levels Azure DevOps allows.";
            }
            foreach (var segment in segments)
            {
                if (segment.Length == 0)
                {
                    return $"HistoricalPath '{path}' has an empty level; remove the doubled '\\'.";
                }
                if (segment.Length > MaxNodeNameLength)
                {
                    return $"HistoricalPath level '{segment}' is longer than {MaxNodeNameLength} characters.";
                }
                if (segment.IndexOfAny(InvalidNodeNameCharacters) >= 0 || segment.Any(char.IsControl))
                {
                    return $"HistoricalPath level '{segment}' contains a character Azure DevOps does not allow in a node name (/ : * ? \" < > | # $ & + or a control character).";
                }
                if (segment.All(c => c == '.'))
                {
                    return $"HistoricalPath level '{segment}' is only periods, which Azure DevOps does not allow.";
                }
                if (ReservedNodeNames.Contains(segment))
                {
                    return $"HistoricalPath level '{segment}' is a reserved device name, which Azure DevOps does not allow.";
                }
            }
            return null;
        }

        private ValidateOptionsResult ValidateNodeOptions(NodeOptions nodeOptions, string propertyName)
        {
            // Validate Filters (assuming glob pattern validation)
            if (nodeOptions.Filters != null)
            {
                foreach (var filter in nodeOptions.Filters)
                {
                    if (!IsValidGlobPattern(filter))
                    {
                        return ValidateOptionsResult.Fail($"{propertyName}.Filters contains an invalid glob pattern: {filter}");
                    }
                }
            }
            // Validate Mappings (Regex for keys, Format for values)
            if (nodeOptions.Mappings != null)
            {
                foreach (var mapping in nodeOptions.Mappings)
                {
                    if (!IsValidRegex(mapping.Match))
                    {
                        return ValidateOptionsResult.Fail($"{propertyName}.Mappings contains an invalid regex pattern: {mapping.Match}");
                    }

                    if (!IsValidRegexReplacementFormat(mapping.Replacement, mapping.Match))
                    {
                        return ValidateOptionsResult.Fail($"{propertyName}.Mappings contains an invalid format string: {mapping.Replacement}");
                    }
                }
            }
            return ValidateOptionsResult.Success;
        }

        // Example glob validation (modify according to your glob syntax requirements)
        private bool IsValidGlobPattern(string pattern)
        {
            try
            {
                // This will parse the pattern, and if invalid, will throw an exception
                Glob.Parse(pattern);
            }
            catch (Exception)
            {
                return false; // If any pattern is invalid, return false
            }

            return true; // All patterns are valid
        }

        private bool IsValidRegex(string pattern)
        {
            try
            {
                _ = new Regex(pattern);
                return true;
            }
            catch (ArgumentException)
            {
                return false;
            }
        }

        private bool IsValidRegexReplacementFormat(string format, string regexPattern)
        {
            try
            {
                // Test if the replacement string contains valid backreferences (e.g., $1, $2, etc.).
                // We'll use a sample input and apply the regex to check if the format is valid.
                var regex = new Regex(regexPattern);
                var sampleInput = "test";
                var sampleReplacement = regex.Replace(sampleInput, format);

                return true; // If no exceptions, the format is valid.
            }
            catch (ArgumentException)
            {
                // Regex or replacement format is invalid.
                return false;
            }
        }
    }

}
