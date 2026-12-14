using System;
using Microsoft.VisualStudio.Services.Client;
using MigrationTools.Endpoints;
using MigrationTools.Endpoints.Infrastructure;
using MigrationTools.Options;
using Newtonsoft.Json;
using Newtonsoft.Json.Converters;
using TfsUrlParser;

namespace MigrationTools.Endpoints
{
    /// <summary>
    /// Configuration options for connecting to a TFS Team Project endpoint. Inherits from TfsEndpointOptions to provide team project-specific connection settings.
    /// </summary>
    public class TfsTeamProjectEndpointOptions : TfsEndpointOptions
    {
        /// <summary>Default for <see cref="ConnectRetries"/>.</summary>
        public const int DefaultConnectRetries = 3;

        /// <summary>Default for <see cref="ConnectRetryDelaySeconds"/>.</summary>
        public const int DefaultConnectRetryDelaySeconds = 5;

        /// <summary>
        /// How many times the first connection to the collection is retried after a network failure (a timeout, a refused or dropped connection, a name lookup failure, or the server reporting it is unavailable). A 401 or any other failure is never retried. 0 turns the retry off. Default is 3.
        /// </summary>
        [JsonProperty(DefaultValueHandling = DefaultValueHandling.Ignore)]
        public int ConnectRetries { get; set; } = DefaultConnectRetries;

        /// <summary>
        /// Seconds to wait before a connection retry, multiplied by the retry number: with 5, the waits are 5, 10 and 15 seconds. Default is 5.
        /// </summary>
        [JsonProperty(DefaultValueHandling = DefaultValueHandling.Ignore)]
        public int ConnectRetryDelaySeconds { get; set; } = DefaultConnectRetryDelaySeconds;
    }
}