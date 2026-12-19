using System;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text.RegularExpressions;
using Microsoft.VisualStudio.TestTools.UnitTesting;
using MigrationTools.Clients;

namespace MigrationTools.Tests
{
    /// <summary>
    /// Gives this test run its own object-model cache, &lt;root&gt;\&lt;item&gt;\tests-&lt;pid&gt;, so live tests never write to the
    /// shared %LOCALAPPDATA%\Microsoft\Azure DevOps\11.0 (#3418). The root and item follow the e2e harness
    /// (src/AzureDevOpsMigration.E2EScenarios/E2ERunFolder.psm1): AMTE2E_TEMP_ROOT, else D:\temp where a D: drive exists, else the system temp folder;
    /// AMTE2E_ITEM, else .specify/items/current.json, else no-item. The folder records the test host as its owner, so
    /// a later run under the same item removes it if this run was killed.
    /// </summary>
    [TestClass]
    public static class TestRunCacheFolder
    {
        private const string OwnersFile = "owners.json";
        private static string _folder;

        [AssemblyInitialize]
        public static void Initialise(TestContext context)
        {
            var itemFolder = Path.Combine(Root(), Item());
            SweepExited(itemFolder);
            var process = Process.GetCurrentProcess();
            _folder = Path.Combine(itemFolder, "tests-" + process.Id);
            Directory.CreateDirectory(_folder);
            File.WriteAllText(Path.Combine(_folder, OwnersFile),
                $"[{{\"pid\":{process.Id},\"start\":\"{process.StartTime.ToUniversalTime().ToString("o", CultureInfo.InvariantCulture)}\"}}]");
            ObjectModelCacheLocation.Apply(Path.Combine(_folder, "cache"));
        }

        [AssemblyCleanup]
        public static void CleanUp()
        {
            if (_folder == null) { return; }
            // The owner record goes last, so a folder that cannot be removed now is still swept by a later run.
            if (TryDelete(Path.Combine(_folder, "cache")) && TryDelete(_folder)) { return; }
            // The work item store keeps its cache files open until this process exits: remove the folder once it has.
            try
            {
                var script = $"Wait-Process -Id {Process.GetCurrentProcess().Id} -ErrorAction SilentlyContinue; Remove-Item -LiteralPath '{_folder.Replace("'", "''")}' -Recurse -Force -ErrorAction SilentlyContinue";
                Process.Start(new ProcessStartInfo("powershell.exe", $"-NoProfile -NonInteractive -Command \"{script}\"") { UseShellExecute = false, CreateNoWindow = true });
            }
            catch (Exception ex) when (ex is InvalidOperationException || ex is System.ComponentModel.Win32Exception) { }
        }

        private static bool TryDelete(string folder)
        {
            try { if (Directory.Exists(folder)) { Directory.Delete(folder, true); } return true; }
            catch (IOException) { return false; }
            catch (UnauthorizedAccessException) { return false; }
        }

        private static string Root()
        {
            var root = Environment.GetEnvironmentVariable("AMTE2E_TEMP_ROOT");
            if (!string.IsNullOrWhiteSpace(root)) { return root; }
            if (Directory.Exists(@"D:\")) { return @"D:\temp"; }
            return Path.GetTempPath().TrimEnd('\\');
        }

        private static string Item()
        {
            var item = Environment.GetEnvironmentVariable("AMTE2E_ITEM");
            if (!string.IsNullOrWhiteSpace(item)) { return item; }
            for (var dir = new DirectoryInfo(AppContext.BaseDirectory); dir != null; dir = dir.Parent)
            {
                var current = Path.Combine(dir.FullName, ".specify", "items", "current.json");
                if (!File.Exists(current)) { continue; }
                var match = Regex.Match(File.ReadAllText(current), "\"number\"\\s*:\\s*\"?(\\d+)");
                return match.Success ? match.Groups[1].Value : "no-item";
            }
            return "no-item";
        }

        /// <summary>Removes tests-* folders of this item whose recorded test host (id and start time) has exited.</summary>
        private static void SweepExited(string itemFolder)
        {
            if (!Directory.Exists(itemFolder)) { return; }
            foreach (var dir in Directory.GetDirectories(itemFolder, "tests-*"))
            {
                var owners = Path.Combine(dir, OwnersFile);
                if (!File.Exists(owners)) { continue; }
                // Same rule as src/AzureDevOpsMigration.E2EScenarios/E2ERunFolder.psm1: removed only when every recorded owner has exited.
                var entries = Regex.Matches(File.ReadAllText(owners), "\"pid\"\\s*:\\s*(\\d+)\\s*,\\s*\"start\"\\s*:\\s*\"([^\"]+)\"");
                if (entries.Count == 0) { continue; }
                if (entries.Cast<Match>().Any(e => IsAlive(int.Parse(e.Groups[1].Value, CultureInfo.InvariantCulture), e.Groups[2].Value))) { continue; }
                try { Directory.Delete(dir, true); } catch (IOException) { } catch (UnauthorizedAccessException) { }
            }
        }

        private static bool IsAlive(int pid, string recordedStart)
        {
            try
            {
                var running = Process.GetProcessById(pid).StartTime.ToUniversalTime();
                var recorded = DateTime.Parse(recordedStart, CultureInfo.InvariantCulture, DateTimeStyles.RoundtripKind).ToUniversalTime();
                return Math.Abs((running - recorded).TotalSeconds) < 1;
            }
            catch (ArgumentException) { return false; }
            catch (InvalidOperationException) { return false; }
            catch (FormatException) { return true; }
        }
    }
}
