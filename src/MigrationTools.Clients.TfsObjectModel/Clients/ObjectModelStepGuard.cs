using System;
using System.Diagnostics;
using System.IO;
using System.Threading.Tasks;
using MigrationTools.Exceptions;
using Serilog;

namespace MigrationTools.Clients
{
    /// <summary>
    /// Runs an object-model step that reads project metadata (work item store setup, node migration, a cache refresh)
    /// with a time limit and a cache-growth limit. When the metadata keeps changing, the object model downloads it again
    /// and again into its local cache, so the step never finishes and the disk fills (#3393, #3408). This stops the run
    /// with a readable reason instead. It adds no wait: it only watches the call while it runs.
    /// </summary>
    public static class ObjectModelStepGuard
    {
        public static readonly TimeSpan DefaultTimeLimit = TimeSpan.FromMinutes(10);
        public const long DefaultCacheGrowthLimitBytes = 20L * 1024 * 1024 * 1024;
        public static readonly TimeSpan DefaultCheckInterval = TimeSpan.FromSeconds(15);

        /// <summary>
        /// The object model's cache as this process uses it: its own folder when <see cref="ObjectModelCacheLocation"/>
        /// gave it one, so other processes' growth does not count against it; otherwise the shared
        /// %LOCALAPPDATA%\Microsoft\Azure DevOps (all versions).
        /// </summary>
        public static string CacheFolder => ObjectModelCacheLocation.MeasuredFolder;

        public static T Run<T>(string step, string organisation, Func<T> work)
        {
            return Run(step, organisation, work, DefaultTimeLimit, DefaultCacheGrowthLimitBytes, DefaultCheckInterval, () => FolderSize(CacheFolder));
        }

        public static void Run(string step, string organisation, Action work)
        {
            Run(step, organisation, () => { work(); return true; });
        }

        public static T Run<T>(string step, string organisation, Func<T> work, TimeSpan timeLimit, long cacheGrowthLimitBytes, TimeSpan checkInterval, Func<long> cacheSize)
        {
            // Names the cache folder here, not only at start-up: the setting is applied before logging is configured (#3418).
            Log.Information("{Step} started for {Organisation} (object model cache folder: {CacheFolder})", step, organisation, CacheFolder);
            var watch = Stopwatch.StartNew();
            long startSize = cacheSize();
            var running = Task.Run(work);
            while (true)
            {
                var remaining = timeLimit - watch.Elapsed;
                var wait = remaining < checkInterval ? remaining : checkInterval;
                if (wait > TimeSpan.Zero && WaitQuietly(running, wait))
                {
                    break;
                }
                if (running.IsCompleted)
                {
                    break;
                }
                long growth = cacheSize() - startSize;
                if (growth > cacheGrowthLimitBytes)
                {
                    throw Stopped(step, organisation, $"the local Azure DevOps cache ({CacheFolder}) grew by {growth / (1024 * 1024)} MB during this step, past the limit of {cacheGrowthLimitBytes / (1024 * 1024)} MB", watch.Elapsed);
                }
                if (watch.Elapsed >= timeLimit)
                {
                    throw Stopped(step, organisation, $"it did not finish within {timeLimit.TotalMinutes:0.#} minutes", watch.Elapsed);
                }
            }
            if (running.IsFaulted)
            {
                var inner = running.Exception.GetBaseException();
                if (inner is MigrationRunStoppedException) { throw inner; }
                System.Runtime.ExceptionServices.ExceptionDispatchInfo.Capture(inner).Throw();
            }
            Log.Information("{Step} finished for {Organisation} in {Elapsed}", step, organisation, watch.Elapsed);
            return running.Result;
        }

        private static bool WaitQuietly(Task task, TimeSpan wait)
        {
            try { return task.Wait(wait); }
            catch (AggregateException) { return true; }
        }

        private static MigrationRunStoppedException Stopped(string step, string organisation, string why, TimeSpan elapsed)
        {
            Log.Error("{Step} for {Organisation} stopped after {Elapsed}: {Why}", step, organisation, elapsed, why);
            return new MigrationRunStoppedException(
                $"{step} for {organisation} was stopped: {why}. The organisation's project metadata (teams, areas, iterations or project properties) kept changing while it loaded. Stop whatever is changing it and run the migration again.");
        }

        internal static long FolderSize(string folder)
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
