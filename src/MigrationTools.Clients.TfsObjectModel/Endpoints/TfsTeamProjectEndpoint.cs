using MigrationTools.Exceptions;
using System;
using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using System.Threading;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging;
using Microsoft.Extensions.Options;
using Microsoft.TeamFoundation;
using Microsoft.TeamFoundation.Client;
using Microsoft.VisualStudio.Services.Client;
using Microsoft.VisualStudio.Services.Common;
using Microsoft.VisualStudio.Services.WebApi;
using MigrationTools.EndpointEnrichers;
using MigrationTools.Endpoints;
using MigrationTools.Services;

namespace MigrationTools.Clients
{
    public class TfsTeamProjectEndpoint : Endpoint<TfsTeamProjectEndpointOptions>, IMigrationClient // TODO: Rename IMigrationClient to ITfsTeamProjectEndpoint
    {
        private TfsTeamProjectCollection _collection;
        private VssCredentials _vssCredentials;
        private IWorkItemMigrationClient _workItemClient;
        private ITestPlanMigrationClient _testPlanClient;

        public TfsTeamProjectEndpoint(
            IOptions<TfsTeamProjectEndpointOptions> options,
            EndpointEnricherContainer endpointEnrichers,
            ITelemetryLogger telemetry,
            ILogger<TfsTeamProjectEndpoint> logger,
            IServiceProvider Services
            ) : base(options, endpointEnrichers, Services, telemetry, logger)
        {
            _testPlanClient = new TfsTestPlanMigrationClient(options);

            _workItemClient = ActivatorUtilities.CreateInstance<TfsWorkItemMigrationClient>(Services, this, options);
            //networkCredentials IOptions<NetworkCredentialsOptions> networkCredentials,
        }

        [Obsolete("Dont know what this is for")]
        public override int Count => 0;

        public IWorkItemMigrationClient WorkItems
        {
            get
            {
                return _workItemClient;
            }
        }

        public ITestPlanMigrationClient TestPlans
        {
            get
            {
                return _testPlanClient;
            }
        }

        public object InternalCollection
        {
            get
            {
                EnsureCollection();
                return _collection;
            }
        }

        private void EnsureCollection()
        {
            if (_collection == null)
            {
                _collection = GetDependantTfsCollection();
            }
        }

        private TfsTeamProjectCollection GetDependantTfsCollection()
        {
            using (var activity = ActivitySourceProvider.ActivitySource.StartActivity("GetDependantTfsCollection", ActivityKind.Client))
            {
                activity?.SetTagsFromOptions(Options);
                activity?.SetTag("url.full", Options.Collection);
                activity?.SetTag("server.address", Options.Collection);
                activity?.SetTag("http.request.method", "GET");
                activity?.SetTag("migrationtools.client", "TfsObjectModel");
                int attempts = 1;
                try
                {
                    if (Options.ConnectRetries < 0 || Options.ConnectRetryDelaySeconds < 0)
                    {
                        throw new MigrationRunStoppedException($"ConnectRetries ({Options.ConnectRetries}) and ConnectRetryDelaySeconds ({Options.ConnectRetryDelaySeconds}) on endpoint '{Options.Name}' must be 0 or more.");
                    }
                    Log.LogDebug("TfsMigrationClient::GetDependantTfsCollection:AuthenticationMode({0})", Options.Authentication.AuthenticationMode.ToString());
                    var y = ConnectWithTransientRetry(
                        ConnectOnce,
                        Options.ConnectRetries,
                        TimeSpan.FromSeconds(Options.ConnectRetryDelaySeconds),
                        (ex, attempt, wait) =>
                        {
                            attempts = attempt + 1;
                            Log.LogWarning("Connection to {CollectionUrl} failed ({Cause}). Retrying in {Delay}s (attempt {Attempt} of {MaxAttempts}).",
                                Options.Collection, DescribeConnectFailure(ex), wait.TotalSeconds, attempt + 1, Options.ConnectRetries + 1);
                        },
                        Thread.Sleep);
                    activity?.Stop();
                    activity?.SetStatus(ActivityStatusCode.Ok);
                    activity?.SetTag("http.response.status_code", "200");
                    Log.LogInformation("Access granted to {CollectionUrl} for {Name} ({Account})", Options.Collection, y.AuthorizedIdentity.DisplayName, y.AuthorizedIdentity.UniqueName);
                    Log.LogDebug("User agent (TFS object model REST): {UserAgent}", TfsUserAgent.Rest);
                    Log.LogDebug("User agent (TFS object model SOAP): {UserAgent}", TfsUserAgent.Soap);
                    return y;
                }
                catch (MigrationRunStoppedException)
                {
                    activity?.Stop();
                    activity?.SetStatus(ActivityStatusCode.Error);
                    throw;
                }
                catch (TeamFoundationServerUnauthorizedException ex)
                {
                    activity?.Stop();
                    activity?.SetStatus(ActivityStatusCode.Error);
                    activity?.SetTag("http.response.status_code", "401");
                    Log.LogError(ex, "Unable to configure store: Check permissions and credentials for {AuthenticationMode}!", Options.Authentication.AuthenticationMode);
                    if (Options.Authentication.AuthenticationMode == AuthenticationMode.AccessToken)
                    {
                        Log.LogError("The PAT MUST be 'full access' for it to work with the Object Model API.");
                    }
                    throw new MigrationRunStoppedException("Unable to configure store: check permissions and credentials.", ex);
                }
                catch (Exception ex)
                {
                    activity?.Stop();
                    activity?.SetStatus(ActivityStatusCode.Error);
                    activity?.SetTag("http.response.status_code", "500");
                    Telemetry.TrackException(ex, activity?.Tags);
                    var message = ConnectFailureMessage(ex, Options.Collection, attempts);
                    Log.LogError(ex, "{Message}", message);
                    throw new MigrationRunStoppedException(message, ex);
                }
            }
        }

        // One connection attempt: a new collection, authenticated, or disposed if it fails.
        private TfsTeamProjectCollection ConnectOnce()
        {
            TfsTeamProjectCollection y = null;
            try
            {
                switch (Options.Authentication.AuthenticationMode)
                {
                    case AuthenticationMode.AccessToken:
                        Log.LogInformation("Connecting with AccessToken ");
                        if (string.IsNullOrEmpty(Options.Authentication.AccessToken))
                        {
                            Log.LogCritical("You must provide a PAT to use 'AccessToken' as the authentication mode. You can set this through the config at 'MigrationTools:Endpoints:{name}:Authentication:AccessToken', or you can set an environemnt variable of 'MigrationTools__Endpoints__{name}__Authentication__AccessToken'. Check the docs on https://devopsmigration.io/Reference/Endpoints/TfsTeamProjectEndpoint/");
                            throw new MigrationRunStoppedException("An AccessToken is required for AccessToken authentication.");
                        }
                        _vssCredentials = new VssBasicCredential(string.Empty, Options.Authentication.AccessToken);
                        y = new TfsTeamProjectCollection(Options.Collection, _vssCredentials);
                        break;
                    case AuthenticationMode.Windows:
                        Log.LogInformation("Connecting with NetworkCredential ");
                        if (Options.Authentication.NetworkCredentials == null)
                        {
                            Log.LogCritical("You must set NetworkCredential to use 'Windows' as the authentication mode. You can set this through the config at 'MigrationTools:Endpoints:{name}:Authentication:AccessToken', or you can set an environemnt variable of 'MigrationTools__Endpoints__{name}__Authentication__AccessToken'. Check the docs on https://devopsmigration.io/Reference/Endpoints/TfsTeamProjectEndpoint/");
                            throw new MigrationRunStoppedException("NetworkCredentials are required for Windows authentication.");
                        }
                        var cred = new NetworkCredential(Options.Authentication.NetworkCredentials.UserName, Options.Authentication.NetworkCredentials.Password, Options.Authentication.NetworkCredentials.Domain);
                        _vssCredentials = new VssCredentials(new Microsoft.VisualStudio.Services.Common.WindowsCredential(cred));
                        y = new TfsTeamProjectCollection(Options.Collection, _vssCredentials);
                        break;
                    case AuthenticationMode.EntraId:
                        Log.LogInformation("Connecting with Microsoft Entra ID ");
                        return ConnectWithEntraId();
                    case AuthenticationMode.Prompt:
                        Log.LogInformation("Prompting for credentials ");
                        _vssCredentials = new VssClientCredentials();
                        _vssCredentials.PromptType = CredentialPromptType.PromptIfNeeded;
                        y = new TfsTeamProjectCollection(Options.Collection, _vssCredentials);
                        break;
                    default:
                        Log.LogInformation("Setting _vssCredentials to Null ");
                        y = new TfsTeamProjectCollection(Options.Collection);
                        break;
                }
                Log.LogDebug("MigrationClient: Connecting to {CollectionUrl} ", Options.Collection);
                y.EnsureAuthenticated();
                return y;
            }
            catch
            {
                y?.Dispose();
                throw;
            }
        }

        // Runs connect, retrying only a transient network failure, up to retries more times, waiting delay times
        // the retry number before each. A 401 or any other failure is thrown at once.
        internal static T ConnectWithTransientRetry<T>(Func<T> connect, int retries, TimeSpan delay, Action<Exception, int, TimeSpan> onRetry, Action<TimeSpan> sleep)
        {
            for (int attempt = 1; ; attempt++)
            {
                try
                {
                    return connect();
                }
                catch (Exception ex) when (attempt <= retries && IsTransientConnectFailure(ex))
                {
                    var wait = TimeSpan.FromTicks(delay.Ticks * attempt);
                    onRetry(ex, attempt, wait);
                    sleep(wait);
                }
            }
        }

        internal static bool IsTransientConnectFailure(Exception ex)
        {
            if (ex is MigrationRunStoppedException)
            {
                return false;
            }
            return FindTransientCause(ex) != null;
        }

        private static Exception FindTransientCause(Exception ex)
        {
            for (var e = ex; e != null; e = e.InnerException)
            {
                if (e is TeamFoundationServerUnauthorizedException)
                {
                    return null;
                }
                if (e is TimeoutException
                    || e is SocketException
                    || e is TeamFoundationServiceUnavailableException
                    || (e is WebException web && (web.Status == WebExceptionStatus.Timeout
                        || web.Status == WebExceptionStatus.ConnectFailure
                        || web.Status == WebExceptionStatus.NameResolutionFailure
                        || web.Status == WebExceptionStatus.ConnectionClosed)))
                {
                    return e;
                }
            }
            return null;
        }

        internal static string DescribeConnectFailure(Exception ex)
        {
            // The innermost network failure names the real cause (a timeout under TF400324, for example).
            Exception cause = null;
            for (var e = FindTransientCause(ex); e != null; e = e.InnerException)
            {
                if (FindTransientCause(e) == e)
                {
                    cause = e;
                }
            }
            string detail = cause switch
            {
                WebException web => $"{web.Status}: {web.Message}",
                SocketException socket => $"{socket.SocketErrorCode}: {socket.Message}",
                null => ex.Message,
                _ => cause.Message,
            };
            return cause == null || cause == ex ? detail : $"{detail} ({ex.Message})";
        }

        internal static string ConnectFailureMessage(Exception ex, Uri collection, int attempts)
        {
            if (IsTransientConnectFailure(ex))
            {
                return $"Unable to connect to {collection} after {attempts} attempt(s): {DescribeConnectFailure(ex)}";
            }
            return $"Unable to connect to {collection}: {ex.Message}";
        }

        /// <summary>How many times a rejected first Entra ID connection is retried with a newly acquired token (#3225).</summary>
        private const int EntraIdConnectRetries = 2;
        private static readonly TimeSpan EntraIdRetryDelay = TimeSpan.FromSeconds(3);

        // An occasional first connection is rejected with 401 although the same login works seconds later (#3225).
        // Retry a bounded number of times, each with a freshly probed credential chain, and log the token's
        // identity and validity so a persistent failure shows which account was used.
        private TfsTeamProjectCollection ConnectWithEntraId()
        {
            var entraId = Options.Authentication.GetEntraIdCredentials(Options.Name);
            return entraId.ConnectWithRetry(() =>
            {
                _vssCredentials = entraId.CreateVssCredentials();
                Log.LogInformation("Endpoint '{EndpointName}' Microsoft Entra ID: {TokenDescription}", entraId.EndpointName, entraId.DescribeCurrentToken());
                var collection = new TfsTeamProjectCollection(Options.Collection, _vssCredentials);
                try
                {
                    collection.EnsureAuthenticated();
                    return collection;
                }
                catch
                {
                    collection.Dispose();
                    throw;
                }
            },
            ex => ex is TeamFoundationServerUnauthorizedException,
            EntraIdConnectRetries,
            EntraIdRetryDelay,
            (ex, attempt, wait) => Log.LogWarning("Microsoft Entra ID connection to {CollectionUrl} was rejected ({Message}). Retrying with a new token in {Delay}s (attempt {Attempt} of {MaxAttempts}).",
                Options.Collection, ex.Message, wait.TotalSeconds, attempt, EntraIdConnectRetries + 1));
        }

        public T GetService<T>()
        {
            EnsureCollection();
            return _collection.GetService<T>();
        }

        public T GetClient<T>() where T : IVssHttpClient
        {
            EnsureCollection();
            return _collection.GetClient<T>();
        }
    }
}
