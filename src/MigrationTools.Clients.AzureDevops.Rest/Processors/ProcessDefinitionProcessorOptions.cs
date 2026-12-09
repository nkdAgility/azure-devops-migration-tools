using System;
using System.Collections.Generic;
using MigrationTools.Processors.Infrastructure;

namespace MigrationTools.Processors
{
    /// <summary>
    /// Configuration options for the Process Definition Processor that migrates Azure DevOps process definitions and work item types between organizations.
    /// </summary>
    public class ProcessDefinitionProcessorOptions : ProcessorOptions
    {
        /// <summary>
        /// Dictionary mapping process names to lists of work item type names to be included in the migration. When omitted or empty, or for the key "*", every custom (inherited) process in the source is migrated; system processes are skipped. A work item type list of "*" means every work item type.
        /// </summary>
        /// <default>{}</default>
        public Dictionary<string, List<string>> Processes { get; set; } = new Dictionary<string, List<string>>();

        /// <summary>
        /// Dictionary mapping source process names to target process names for process template transformations during migration. When omitted or empty, every process keeps its source name.
        /// </summary>
        /// <default>{}</default>
        public Dictionary<string, string> ProcessMaps { get; set; } = new Dictionary<string, string>();

        /// <summary>
        /// Indicates whether to update existing process details in the target organization or only create new processes.
        /// </summary>
        public bool UpdateProcessDetails { get; set; }
        
        /// <summary>
        /// Maximum number of organisation-level fields synchronised at the same time. Processes themselves are synchronised one at a time, because they share organisation-level fields and work item type state.
        /// </summary>
        public int MaxDegreeOfParallelism { get; set; }

    }
}

