using System;

namespace MigrationTools.Clients
{
    /// <summary>
    /// Sets up a work item store with a time limit and a cache-growth limit. If the organisation's project metadata keeps
    /// changing while the store loads, the object model downloads it again and again into its local cache, so setup
    /// never finishes and the disk fills (#3393). This stops the run with a readable reason instead.
    /// </summary>
    public static class WorkItemStoreSetupGuard
    {
        public const string Step = "Work item store setup";
        public static readonly TimeSpan DefaultTimeLimit = ObjectModelStepGuard.DefaultTimeLimit;
        public const long DefaultCacheGrowthLimitBytes = ObjectModelStepGuard.DefaultCacheGrowthLimitBytes;
        public static readonly TimeSpan DefaultCheckInterval = ObjectModelStepGuard.DefaultCheckInterval;

        /// <summary>The object model's cache as this process uses it (see <see cref="ObjectModelStepGuard.CacheFolder"/>).</summary>
        public static string CacheFolder => ObjectModelStepGuard.CacheFolder;

        public static T Run<T>(Func<T> createStore, string organisation)
        {
            return ObjectModelStepGuard.Run(Step, organisation, createStore);
        }

        public static T Run<T>(Func<T> createStore, string organisation, TimeSpan timeLimit, long cacheGrowthLimitBytes, TimeSpan checkInterval, Func<long> cacheSize)
        {
            return ObjectModelStepGuard.Run(Step, organisation, createStore, timeLimit, cacheGrowthLimitBytes, checkInterval, cacheSize);
        }
    }
}
