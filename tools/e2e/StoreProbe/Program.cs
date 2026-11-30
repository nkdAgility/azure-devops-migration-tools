using System;
using System.Linq;
using Microsoft.TeamFoundation.Client;
using Microsoft.TeamFoundation.WorkItemTracking.Client;
using Microsoft.VisualStudio.Services.Common;
using Microsoft.VisualStudio.Services.OAuth;

// Asks the migration tool's own work item store whether it lists a project by name (#3366).
// The store is opened exactly as the tool opens it (TfsWorkItemMigrationClient: new WorkItemStore(collection, BypassRules)),
// so a project this probe finds is one the tool will find.
// Sign-in: AMT_TEST_PAT if set, else an Entra access token in AMT_STOREPROBE_TOKEN. Neither is ever printed.
// Exit codes: 0 listed, 3 not listed (the store's project names are printed), 2 error.
internal static class Program
{
    private static int Main(string[] args)
    {
        if (args.Length != 2)
        {
            Console.Error.WriteLine("Usage: StoreProbe <collection url> <project name>");
            return 2;
        }
        try
        {
            var collection = new Uri(args[0]);
            var project = args[1];
            var pat = Environment.GetEnvironmentVariable("AMT_TEST_PAT");
            var token = Environment.GetEnvironmentVariable("AMT_STOREPROBE_TOKEN");
            VssCredentials credentials;
            if (!string.IsNullOrEmpty(pat)) { credentials = new VssBasicCredential(string.Empty, pat); }
            else if (!string.IsNullOrEmpty(token)) { credentials = new VssCredentials(new VssOAuthAccessTokenCredential(token)); }
            else
            {
                Console.Error.WriteLine("No credential: set AMT_TEST_PAT, or AMT_STOREPROBE_TOKEN to an Entra access token.");
                return 2;
            }
            using (var tfs = new TfsTeamProjectCollection(collection, credentials))
            {
                tfs.EnsureAuthenticated();
                var store = new WorkItemStore(tfs, WorkItemStoreFlags.BypassRules);
                var names = store.Projects.Cast<Project>().Select(p => p.Name).ToList();
                if (names.Any(n => string.Equals(n, project, StringComparison.OrdinalIgnoreCase)))
                {
                    Console.WriteLine($"The work item store lists '{project}'.");
                    return 0;
                }
                Console.WriteLine($"The work item store does not list '{project}'. It lists: {string.Join(", ", names)}");
                return 3;
            }
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"StoreProbe failed: {ex.GetType().Name}: {ex.Message}");
            return 2;
        }
    }
}
