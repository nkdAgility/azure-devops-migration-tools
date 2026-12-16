using System;
using System.Collections.Generic;
using MigrationTools.Endpoints;
using MigrationTools.Processors.Infrastructure;

namespace MigrationTools.Processors
{
    /// <summary>
    /// The `TfsSharedQueryProcessor` migrates shared queries from one project to another. Area and iteration paths in each query
    /// follow the `TfsNodeStructureTool` mappings, as the migrated work items do, and values compared with a field follow the
    /// `FieldValueMap` entries of the `FieldMappingTool` (for example `System.State`). A path or value that cannot be mapped is
    /// kept as it was and named in a warning; the run then logs `Queries with unresolved paths or values: {n}`.
    /// </summary>
    public class TfsSharedQueryProcessorOptions : ProcessorOptions
    {
        /// <summary>
        /// Adds the source project name as a folder level under the shared folder, and as the first node under the target
        /// project in the area and iteration paths of each query, once per path.
        /// </summary>
        /// <default>false</default>
        public bool PrefixProjectToNodes { get; set; }

        /// <summary>
        /// The name of the shared folder, made a parameter incase it every needs to be edited
        /// </summary>
        /// <default>Shared Queries</default>
        public string SharedFolderName { get; set; } = "Shared Queries";

        /// <summary>
        /// Field reference names to replace in the query text, source name to target name. Only the names change;
        /// compared values follow the `FieldValueMap` entries of the `FieldMappingTool`.
        /// </summary>
        public Dictionary<string, string> SourceToTargetFieldMappings { get; set; }

    }
}