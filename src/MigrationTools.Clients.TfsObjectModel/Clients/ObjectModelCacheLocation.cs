using System;
using System.IO;
using Microsoft.Extensions.Configuration;
using Microsoft.TeamFoundation.Client;
using Serilog;

namespace MigrationTools.Clients
{
    /// <summary>
    /// Where the TFS object model keeps its local cache. By default every process for the user shares
    /// %LOCALAPPDATA%\Microsoft\Azure DevOps\11.0, so one run's cache growth, and the client's own clean-up of a cache it
    /// cannot open (it deletes the whole folder), reach every other run and migration on the machine (#3418).
    /// The setting <see cref="SettingKey"/> gives this process its own folder instead. It replaces the
    /// ...\Azure DevOps\11.0 folder itself, and applies to the whole process, so it is set once, before anything touches
    /// the TFS client: some client caches copy the path into static fields on first use.
    /// </summary>
    public static class ObjectModelCacheLocation
    {
        /// <summary>The configuration key; as an environment variable, MigrationTools__ObjectModelCacheDirectory.</summary>
        public const string SettingKey = "MigrationTools:ObjectModelCacheDirectory";

        private static readonly object Sync = new object();

        /// <summary>The folder this process was given, or null when it uses the shared default.</summary>
        public static string OverrideFolder { get; private set; }

        /// <summary>The shared default: %LOCALAPPDATA%\Microsoft\Azure DevOps, every version folder.</summary>
        public static string SharedFolder =>
            Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Microsoft", "Azure DevOps");

        /// <summary>The folder whose growth counts against this process's steps.</summary>
        public static string MeasuredFolder => OverrideFolder ?? SharedFolder;

        public static void Apply(IConfiguration configuration)
        {
            Apply(configuration?[SettingKey]);
        }

        public static void Apply(string folder)
        {
            lock (Sync)
            {
                if (string.IsNullOrWhiteSpace(folder))
                {
                    Log.Information("Object model cache folder: {Folder} (shared; set {Setting} to give this run its own)", TfsConnection.ClientSettingsDirectory, SettingKey);
                    return;
                }
                var full = Path.GetFullPath(folder.Trim());
                try
                {
                    Directory.CreateDirectory(full);
                }
                catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException || ex is NotSupportedException)
                {
                    throw new InvalidOperationException($"{SettingKey} names '{full}', which could not be created: {ex.Message}. Fix the setting or remove it to use the shared cache folder.", ex);
                }
                TfsConnection.ClientSettingsDirectory = full;
                OverrideFolder = full;
                Log.Information("Object model cache folder: {Folder} (from {Setting})", full, SettingKey);
            }
        }

        /// <summary>For tests: back to the shared default.</summary>
        internal static void Reset()
        {
            lock (Sync)
            {
                OverrideFolder = null;
                TfsConnection.ClientSettingsDirectory = null;
            }
        }
    }
}
