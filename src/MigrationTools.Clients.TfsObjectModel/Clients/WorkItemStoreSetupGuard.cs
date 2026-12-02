using System;
using System.Diagnostics;
using System.IO;
using System.Threading.Tasks;
using MigrationTools.Exceptions;
using Serilog;

namespace MigrationTools.Clients
{
    /// <summary>
    /// Sets up a work item store with a time limit and a cache-growth limit. If the organisation's project metadata keeps
    /// changing while the store loads, the object model downloads it again and again into its local cache, so setup
    /// never finishes and the disk fills (#3393). This stops the run with a readable reason instead.
    /// </summary>
    public static class WorkItemStoreSetupGuard
    {
        public static readonly TimeSpan DefaultTimeLimit = TimeSpan.FromMinutes(10);
        public const long DefaultCacheGrowthLimitBytes = 20L * 1024 * 1024 * 1024;
        public static readonly TimeSpan DefaultCheckInterval = TimeSpan.FromSeconds(15);

        /// <summary>The object model's cache: %LOCALAPPDATA%\Microsoft\Azure DevOps (all versions).</summary>
        public static string CacheFolder =>
            Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Microsoft", "Azure DevOps");

        public static T Run<T>(Func<T> createStore, string organisation)
        {
            return Run(createStore, organisation, DefaultTimeLimit, DefaultCacheGrowthLimitBytes, DefaultCheckInterval, () => FolderSize(CacheFolder));
        }

        public static T Run<T>(Func<T> createStore, string organisation, TimeSpan timeLimit, long cacheGrowthLimitBytes, TimeSpan checkInterval, Func<long> cacheSize)
        {
            Log.Information("Work item store setup started for {Organisation}", organisation);
            var watch = Stopwatch.StartNew();
            long startSize = cacheSize();
            var setup = Task.Run(createStore);
            while (true)
            {
                var remaining = timeLimit - watch.Elapsed;
                var wait = remaining < checkInterval ? remaining : checkInterval;
                if (wait > TimeSpan.Zero && WaitQuietly(setup, wait))
                {
                    break;
                }
                if (setup.IsCompleted)
                {
                    break;
                }
                long growth = cacheSize() - startSize;
                if (growth > cacheGrowthLimitBytes)
                {
                    throw Stopped(organisation, $"the local Azure DevOps cache ({CacheFolder}) grew by {growth / (1024 * 1024)} MB during setup, past the limit of {cacheGrowthLimitBytes / (1024 * 1024)} MB", watch.Elapsed);
                }
                if (watch.Elapsed >= timeLimit)
                {
                    throw Stopped(organisation, $"setup did not finish within {timeLimit.TotalMinutes:0.#} minutes", watch.Elapsed);
                }
            }
            if (setup.IsFaulted)
            {
                var inner = setup.Exception.GetBaseException();
                if (inner is MigrationRunStoppedException) { throw inner; }
                System.Runtime.ExceptionServices.ExceptionDispatchInfo.Capture(inner).Throw();
            }
            Log.Information("Work item store setup finished for {Organisation} in {Elapsed}", organisation, watch.Elapsed);
            return setup.Result;
        }

        private static bool WaitQuietly(Task task, TimeSpan wait)
        {
            try { return task.Wait(wait); }
            catch (AggregateException) { return true; }
        }

        private static MigrationRunStoppedException Stopped(string organisation, string why, TimeSpan elapsed)
        {
            Log.Error("Work item store setup for {Organisation} stopped after {Elapsed}: {Why}", organisation, elapsed, why);
            return new MigrationRunStoppedException(
                $"Work item store setup for {organisation} was stopped: {why}. The organisation's project metadata (teams, areas, iterations or project properties) kept changing while it loaded. Stop whatever is changing it and run the migration again.");
        }

        private static long FolderSize(string folder)
        {
            if (!Directory.Exists(folder)) { return 0; }
            long total = 0;
            try
            {
                foreach (var file in new DirectoryInfo(folder).EnumerateFiles("*", SearchOption.AllDirectories))
                {
                    try { total += file.Length; } catch (IOException) { } catch (UnauthorizedAccessException) { }
                }
            }
            catch (IOException) { } catch (UnauthorizedAccessException) { }
            return total;
        }
    }
}
