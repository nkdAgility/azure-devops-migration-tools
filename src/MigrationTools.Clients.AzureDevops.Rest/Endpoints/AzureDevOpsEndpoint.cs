using MigrationTools.Services;
using System;
using System.Collections.Generic;
using System.Linq;
using System.Net;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading.Tasks;
using Microsoft.Extensions.Logging;
using Microsoft.Extensions.Options;
using Microsoft.VisualStudio.Services.Common;
using Microsoft.VisualStudio.Services.WebApi;
using MigrationTools.DataContracts;
using MigrationTools.DataContracts.Pipelines;
using MigrationTools.DataContracts.Process;
using MigrationTools.EndpointEnrichers;
using MigrationTools.Processors;
using Newtonsoft.Json;
using Newtonsoft.Json.Serialization;

namespace MigrationTools.Endpoints
{
    /// <summary>
    /// Azure DevOps REST API endpoint implementation for connecting to Azure DevOps organizations. Provides HTTP client access and pipeline-related API operations for migration scenarios.
    /// </summary>
    public class AzureDevOpsEndpoint : Endpoint<AzureDevOpsEndpointOptions>
    {
        [Obsolete("Dont know what this is for")]
        public override int Count => 0;

        private int _failedSyncWrites;

        /// <summary>
        /// Number of creates, updates and layout moves made through <see cref="SyncDefinition"/> and the layout
        /// move methods that the service rejected. Each one has already been logged with the request and response.
        /// </summary>
        public int FailedSyncWrites => _failedSyncWrites;

        /// <summary>
        /// Initializes a new instance of the AzureDevOpsEndpoint class with the specified configuration and dependencies.
        /// </summary>
        /// <param name="optipons">Configuration options for the Azure DevOps endpoint connection</param>
        /// <param name="endpointEnrichers">Container for endpoint enrichers that can modify endpoint behavior</param>
        /// <param name="serviceProvider">Service provider for dependency injection</param>
        /// <param name="telemetry">Telemetry logger for tracking operations</param>
        /// <param name="logger">Logger instance for diagnostic messages</param>
        public AzureDevOpsEndpoint(IOptions<AzureDevOpsEndpointOptions> optipons, EndpointEnricherContainer endpointEnrichers, IServiceProvider serviceProvider, ITelemetryLogger telemetry, ILogger<AzureDevOpsEndpoint> logger)
            : base(optipons, endpointEnrichers, serviceProvider, telemetry, logger)
        {
        }

        /// <summary>
        /// Create a new instance of HttpClient including Headers
        /// </summary>
        /// <param name="route">route that is appended after organization and project to create the full api url</param>
        /// <returns>HttpClient</returns>
        public HttpClient GetHttpClient(string route)
        {
            UriBuilder baseUrl = new UriBuilder(Options.Organisation);
            baseUrl.AppendPathSegments(Options.Project, "_apis", route);
            if (route.EndsWith("/"))
            {
                baseUrl.Path += "/";
            }
            return CreateHttpClientWithHeaders(baseUrl.Uri.AbsoluteUri.ToString(), "api-version=6.0");
        }

        /// <summary>
        /// Create a new instance of HttpClient including Headers
        /// </summary>
        /// <param name="routeParams">strings that are injected into the route parameters of the definitions url</param>
        /// <returns>HttpClient</returns>
        private HttpClient GetHttpClient<DefinitionType>(params string[] routeParams)
            where DefinitionType : RestApiDefinition
        {
            UriBuilder baseUrl = GetUriBuilderBasedOnEndpointAndType<DefinitionType>(routeParams);
            var versionParameter = baseUrl.Query.Replace("?", "");
            return CreateHttpClientWithHeaders(baseUrl.Uri.AbsoluteUri.ToString().Replace(baseUrl.Query, ""), versionParameter);
        }

        /// <summary>
        /// Create a new instance of HttpClient including Headers
        /// </summary>
        /// <param name="url"></param>
        /// <param name="versionParameter">allows caller to override the default api version (ie. api-version=5.1)</param>
        /// <param name="routeParams">strings that are injected into the route parameters of the definitions url</param>
        /// <returns>HttpClient</returns>
        private HttpClient GetHttpClient(string url, string versionParameter, params object[] routeParams)
        {
            UriBuilder baseUrl = new UriBuilder(string.Format(url, routeParams));

            return CreateHttpClientWithHeaders(baseUrl.Uri.AbsoluteUri.ToString(), versionParameter);
        }

        private HttpClient CreateHttpClientWithHeaders(string url, string versionParameter)
        {
            HttpClient client = new HttpClient(new AzureDevOpsAuthenticationHandler(Options.ResolveAccessToken, Options.AuthenticationMode, (rejected, claims, ct) => Options.GetEntraIdCredentials().GetFreshAccessTokenAsync(rejected, claims, ct)))
            {
                BaseAddress = new Uri(url)
            };
            client.DefaultRequestHeaders.Add("Accept", $"application/json; {versionParameter}");
            MigrationUserAgent.Apply(client);
            Log.LogTrace("User agent (REST endpoint {Endpoint}): {UserAgent}", Options.Name, client.DefaultRequestHeaders.UserAgent);
            return client;
        }

        /// <summary>
        /// Method to get the RESP API URLs right
        /// </summary>
        /// <param name="routeParameters">strings that are injected into the route parameters of the definitions url</param>
        /// <returns>UriBuilder</returns>
        private UriBuilder GetUriBuilderBasedOnEndpointAndType<DefinitionType>(params string[] routeParameters)
            where DefinitionType : RestApiDefinition
        {
            var apiNameAttribute = typeof(DefinitionType).GetCustomAttributes(typeof(ApiNameAttribute), false).OfType<ApiNameAttribute>().FirstOrDefault();
            var apiPathAttribute = typeof(DefinitionType).GetCustomAttributes(typeof(ApiPathAttribute), false).OfType<ApiPathAttribute>().FirstOrDefault();
            if (apiPathAttribute == null)
            {
                throw new ArgumentNullException($"On the class defintion of '{typeof(DefinitionType).Name}' is the attribute 'ApiName' misssing. Please add the 'ApiName' Attribute to your class");
            }
            var builder = new UriBuilder(Options.Organisation);

            var pathSplit = apiPathAttribute.Path.Split('?');
            //string queryParts = "";
            //if (pathSplit.Length > 1)
            //{
            //    // reassemble query string
            //    queryParts = string.Join("?", pathSplit.Skip(1)).TrimStart('?');
            //}

            string unformatted = (apiPathAttribute.IncludeProject ? "/" + Options.Project : "") + "/_apis/" + pathSplit[0] + (apiPathAttribute.IncludeTrailingSlash ? "/" : "");
            builder.Path = RestUrlHelper.CombinePath(builder.Path, Regex.IsMatch(unformatted, @"{\d}") ? RestUrlHelper.FormatRoute(unformatted, routeParameters) : unformatted);

            if (apiNameAttribute.Name == "Release Piplines")
            {
                if (builder.Host.Contains("dev.azure.com"))
                {
                    builder.Host = "vsrm." + builder.Host;
                    builder.Query = "api-version=6.0";
                }
                else if (builder.Host.Contains("visualstudio.com"))
                {
                    int num = builder.Host.IndexOf(".visualstudio.com");
                    builder.Host = builder.Host.Substring(0, num) + ".vsrm.visualstudio.com";
                    builder.Query = "api-version=6.0";
                }
                else
                {
                    builder.Query = "api-version=5.1";
                }
            }
            else if (apiNameAttribute.Name == "Service Connections")
            {
                builder.Query = "api-version=5.1";
            }
            else
            {
                builder.Query = "api-version=6.0";
            }
            return builder;
        }

        /// <summary>
        /// Generic Method to get API Definitions (Taskgroups, Variablegroups, Build- or Release Pipelines, ProcessDefinition)
        /// </summary>
        /// <typeparam name="DefinitionType">
        /// Type of Definition. Can be: Taskgroup, Build- or Release Pipeline, ProcessDefinition
        /// </typeparam>
        /// <param name="routeParameters">strings that are injected into the route parameters of the definitions url</param>
        /// <param name="queryString">additional query string parameters passed to the underlying api call</param>
        /// <param name="singleDefinitionQueryString">additional query string parameter passed when pulling the single instance details (ie. $expands, etc)</param>
        /// <param name="queryForDetails">a boolean flag to allow caller to skip the calls for each individual definition details</param>
        /// <returns>List of API Definitions</returns>
        public async Task<IEnumerable<DefinitionType>> GetApiDefinitionsAsync<DefinitionType>(string[] routeParameters = null, string queryString = "", string singleDefinitionQueryString = "", bool queryForDetails = true)
            where DefinitionType : RestApiDefinition, new()
        {
            var initialDefinitions = new List<DefinitionType>();
            routeParameters = routeParameters ?? new string[] { };

            var client = GetHttpClient<DefinitionType>(routeParameters);
            var httpResponse = await client.GetAsync("?" + queryString);

            var apiPathAttribute = typeof(DefinitionType).GetCustomAttributes(typeof(ApiPathAttribute), false).OfType<ApiPathAttribute>().FirstOrDefault();
            if (apiPathAttribute == null)
            {
                throw new ArgumentNullException($"On the class defintion of '{typeof(DefinitionType).Name}' is the attribute 'ApiName' misssing. Please add the 'ApiName' Attribute to your class");
            }

            if (httpResponse != null && httpResponse.StatusCode == HttpStatusCode.OK)
            {
                var definitions = await httpResponse.Content.ReadAsAsync<RestResultDefinition<DefinitionType>>();

                if (queryForDetails)
                {
                    var client2 = GetHttpClient<DefinitionType>(routeParameters);
                    foreach (RestApiDefinition definition in definitions.Value)
                    {
                        // Nessecary because getting all Pipelines doesn't include all of their properties
                        var response = await client2.GetAsync(RestUrlHelper.AppendSegment(client2.BaseAddress.ToString(), definition.Id) + "?" + singleDefinitionQueryString);
                        if (response.StatusCode == HttpStatusCode.OK)
                        {
                            var fullDefinition = await response.Content.ReadAsAsync<DefinitionType>();
                            initialDefinitions.Add(fullDefinition);
                        }
                        else
                        {
                            Log.LogError("Failed on call to get single [{definitionName}] with Id [{definitionId}].\r\nUrl: GET {requestUri}\r\nResponse Code:{statusCode}", typeof(DefinitionType).Name, definition.Id, response.RequestMessage.RequestUri.ToString(), response.StatusCode);
                            throw new Exception(await response.Content.ReadAsStringAsync());
                        }
                    }
                }
                else
                {
                    initialDefinitions = definitions.Value?.ToList();
                }
            }
            else
            {
                throw new Exception($"Failed on call to get list of [{typeof(DefinitionType).Name}].\r\nUrl: GET {httpResponse.RequestMessage.RequestUri.ToString()}\r\nResponse Code:{httpResponse.StatusCode}\r\n{await httpResponse.Content.ReadAsStringAsync()}");

            }
            return initialDefinitions;
        }

        /// <summary>
        /// Get a single instance of a defined type
        /// </summary>
        /// <typeparam name="DefinitionType"></typeparam>
        /// <param name="routeParameters">strings that are injected into the route parameters of the definitions url</param>
        /// <param name="queryString">additional query string parameters passed to the underlying api call</param>
        /// <returns></returns>
        public async Task<DefinitionType> GetApiDefinitionAsync<DefinitionType>(string[] routeParameters = null, string queryString = "")
            where DefinitionType : RestApiDefinition, new()
        {
            var apiPathAttribute = typeof(DefinitionType).GetCustomAttributes(typeof(ApiPathAttribute), false).OfType<ApiPathAttribute>().FirstOrDefault();
            if (apiPathAttribute == null)
            {
                throw new ArgumentNullException($"On the class defintion of '{typeof(DefinitionType).Name}' is the attribute 'ApiName' misssing. Please add the 'ApiName' Attribute to your class");
            }

            routeParameters = routeParameters ?? new string[] { };

            var client = GetHttpClient<DefinitionType>(routeParameters);
            var httpResponse = await client.GetAsync("?" + queryString);
            if (!httpResponse.IsSuccessStatusCode)
            {
                throw new Exception($"Failed on call to get individual [{typeof(DefinitionType).Name}].\r\nUrl: GET {httpResponse.RequestMessage.RequestUri.ToString()}\r\n{await httpResponse.Content.ReadAsStringAsync()}");
            }

            return await httpResponse.Content.ReadAsAsync<DefinitionType>();
        }

        /// <summary>
        /// Reads one picklist by id. The list call only returns lists in use by a work item type, so a field's list
        /// has to be read through its <see cref="WorkItemField.PicklistId"/> (#3241).
        /// </summary>
        /// <returns>The picklist, or null if the service did not return it; the failure has been logged.</returns>
        public async Task<WorkItemPicklist> GetPicklistAsync(string picklistId)
        {
            var client = GetHttpClient<WorkItemPicklist>();
            var httpResponse = await client.GetAsync(RestUrlHelper.AppendSegment(client.BaseAddress.ToString(), picklistId));
            if (!httpResponse.IsSuccessStatusCode)
            {
                Log.LogError("Failed to read picklist [{PicklistId}] from [{Endpoint}].\r\nUrl: GET {Url}\r\nResponse Code:{StatusCode}\r\n{ErrorText}", picklistId, Options.Name, httpResponse.RequestMessage.RequestUri, httpResponse.StatusCode, await httpResponse.Content.ReadAsStringAsync());
                return null;
            }
            return await httpResponse.Content.ReadAsAsync<WorkItemPicklist>();
        }

        /// <summary>
        /// Reads this endpoint's project, for its id. Unlike reading it from a repository, this works for a project
        /// with no Git repositories (#3268).
        /// </summary>
        /// <returns>The project, or null if the service did not return it; the failure has been logged.</returns>
        public async Task<Project> GetProjectAsync()
        {
            var url = RestUrlHelper.AppendSegment(Options.Organisation.TrimEnd('/') + "/_apis/projects", Options.Project);
            var client = GetHttpClient(url, "api-version=6.0");
            var httpResponse = await client.GetAsync(client.BaseAddress);
            if (!httpResponse.IsSuccessStatusCode)
            {
                Log.LogError("Failed to read project [{Project}] from [{Endpoint}].\r\nUrl: GET {Url}\r\nResponse Code:{StatusCode}\r\n{ErrorText}", Options.Project, Options.Name, httpResponse.RequestMessage.RequestUri, httpResponse.StatusCode, await httpResponse.Content.ReadAsStringAsync());
                return null;
            }
            return await httpResponse.Content.ReadAsAsync<Project>();
        }

        /// <returns>
        /// ReadSucceeded is false when the service could not answer; Field is null when the field does not exist.
        /// </returns>
        public async Task<(bool ReadSucceeded, WorkItemField Field)> GetFieldAsync(string referenceName)
        {
            var client = GetHttpClient<WorkItemField>();
            var httpResponse = await client.GetAsync(RestUrlHelper.AppendSegment(client.BaseAddress.ToString(), referenceName));
            if (httpResponse.StatusCode == HttpStatusCode.NotFound)
            {
                return (true, null);
            }
            if (!httpResponse.IsSuccessStatusCode)
            {
                return (false, null);
            }
            return (true, await httpResponse.Content.ReadAsAsync<WorkItemField>());
        }

        /// <returns>true if the picklist was deleted; a failure has been logged.</returns>
        public async Task<bool> DeletePicklistAsync(string picklistId)
        {
            var client = GetHttpClient<WorkItemPicklist>();
            var httpResponse = await client.DeleteAsync(RestUrlHelper.AppendSegment(client.BaseAddress.ToString(), picklistId));
            if (!httpResponse.IsSuccessStatusCode)
            {
                Log.LogWarning("Failed to delete unused picklist [{PicklistId}] on [{Endpoint}]: {StatusCode} {ErrorText}", picklistId, Options.Name, httpResponse.StatusCode, await httpResponse.Content.ReadAsStringAsync());
                return false;
            }
            return true;
        }

        /// <summary>
        /// Make HTTP Request to add Revision / Version of Task Group
        /// </summary>
        /// <param name="rootDefinitions"></param>
        /// <param name="updatedDefinitions"></param>
        /// <returns>List of Mappings</returns>
        public async Task<List<Mapping>> UpdateTaskGroupsAsync(IEnumerable<TaskGroup> rootDefinitions, IEnumerable<TaskGroup> updatedDefinitions, IEnumerable<Mapping> rootMappings = null)
        {
            var migratedDefinitions = new List<Mapping>();
            foreach (var definitionToBeMigrated in updatedDefinitions)
            {
                var rootMapping = rootMappings?.FirstOrDefault(m => m.SourceId == definitionToBeMigrated.Id);
                var rootById = rootMapping is null ? null : rootDefinitions.FirstOrDefault(d => d.Id == rootMapping.TargetId);
                var rootByName = rootDefinitions.FirstOrDefault(d => definitionToBeMigrated.Name == d.Name);
                var relatedRootDefinition = rootById ?? rootByName;
                if (relatedRootDefinition is null)
                {
                    Log.LogError("Error migrating {DefinitionType}: {DefinitionName} version {Version}.*. The task group does not exist in the target, so this version cannot be added to it. Please migrate it manually.", typeof(TaskGroup).Name, definitionToBeMigrated.Name, definitionToBeMigrated.Version?.Major);
                    continue;
                }
                var taskGroupId = relatedRootDefinition.Id;
                definitionToBeMigrated.ParentDefinitionId = taskGroupId;
                definitionToBeMigrated.Version.IsTest = true;

                var client = GetHttpClient<TaskGroup>();
                definitionToBeMigrated.ResetObject();

                DefaultContractResolver contractResolver = new DefaultContractResolver
                {
                    NamingStrategy = new CamelCaseNamingStrategy()
                };
                var jsonSettings = new JsonSerializerSettings
                {
                    NullValueHandling = NullValueHandling.Ignore,
                    ContractResolver = contractResolver,
                };
                string body = JsonConvert.SerializeObject(definitionToBeMigrated, jsonSettings);

                var content = new StringContent(body, Encoding.UTF8, "application/json");
                var result = await client.PostAsync(client.BaseAddress, content);

                var responseContent = await result.Content.ReadAsStringAsync();
                if (result.StatusCode != HttpStatusCode.OK)
                {
                    Log.LogError("Error migrating {DefinitionType}: {DefinitionName}. Please migrate it manually. {ErrorText}", typeof(TaskGroup).Name, definitionToBeMigrated.Name, responseContent);
                    continue;
                }
                else
                {
                    var tempTaskGroup = new TaskGroup()
                    {
                        Comment = "Draft published as preview ",
                        ParentDefinitionRevision = relatedRootDefinition.Revision,
                        Preview = true,
                        TaskGroupId = JsonConvert.DeserializeObject<TaskGroup>(responseContent).Id,
                        TaskGroupRevision = 1
                    };

                    body = JsonConvert.SerializeObject(tempTaskGroup, jsonSettings);

                    content = new StringContent(body, Encoding.UTF8, "application/json");
                    result = await client.PutAsync(client.BaseAddress.ToString() + $"?parentTaskGroupId={taskGroupId}", content);

                    responseContent = await result.Content.ReadAsStringAsync();
                    if (result.StatusCode != HttpStatusCode.OK)
                    {
                        Log.LogError("Error migrating {DefinitionType}: {DefinitionName}. Please migrate it manually. {ErrorText}", typeof(TaskGroup).Name, definitionToBeMigrated.Name, responseContent);
                        continue;
                    }
                    else
                    {
                        relatedRootDefinition.Revision += 1;
                        tempTaskGroup = new TaskGroup()
                        {
                            Comment = "Published TaskGroup",
                            Revision = relatedRootDefinition.Revision,
                            Preview = false,
                            Version = new DataContracts.Pipelines.Version
                            {
                                Major = definitionToBeMigrated.Version.Major,
                                Minor = definitionToBeMigrated.Version.Minor,
                                Patch = definitionToBeMigrated.Version.Patch,
                                IsTest = false
                            }
                        };

                        body = JsonConvert.SerializeObject(tempTaskGroup, jsonSettings);

                        content = new StringContent(body, Encoding.UTF8, "application/json");
                        result = await client.PatchAsync(client.BaseAddress + $"/{RestUrlHelper.EscapeSegment(taskGroupId)}?disablePriorVersions=false", content);

                        responseContent = await result.Content.ReadAsStringAsync();
                        if (result.StatusCode != HttpStatusCode.OK)
                        {
                            Log.LogError("Error migrating {DefinitionType}: {DefinitionName}. Please migrate it manually. {ErrorText}", typeof(TaskGroup).Name, definitionToBeMigrated.Name, responseContent);
                            continue;
                        }
                        else
                        {
                            var targetObject = JsonConvert.DeserializeObject<TaskGroup>(responseContent);
                            migratedDefinitions.Add(new Mapping()
                            {
                                Name = definitionToBeMigrated.Name,
                                SourceId = definitionToBeMigrated.Id,
                                TargetId = targetObject.Id
                            });
                        }
                    }
                }
                Log.LogInformation("{RevisionCount} of {TriedToMigrate} Revisions from {DefinitionName} got migrated..", migratedDefinitions.Count, updatedDefinitions.Count(), definitionToBeMigrated.Name);
            }
            return migratedDefinitions;
        }

        /// <summary>
        /// Make HTTP Request to create a Definition
        /// </summary>
        /// <typeparam name="DefinitionType"></typeparam>
        /// <param name="definitionsToBeMigrated"></param>
        /// <param name="parentIds">strings that are injected into the route parameters of the definitions url</param>
        /// <returns>List of Mappings</returns>
        public async Task<List<Mapping>> CreateApiDefinitionsAsync<DefinitionType>(IEnumerable<DefinitionType> definitionsToBeMigrated, params string[] parentIds)
            where DefinitionType : RestApiDefinition, new()
        {
            var migratedDefinitions = new List<Mapping>();

            foreach (var definitionToBeMigrated in definitionsToBeMigrated)
            {
                var client = GetHttpClient<DefinitionType>(parentIds);
                definitionToBeMigrated.ResetObject();

                DefaultContractResolver contractResolver = new DefaultContractResolver
                {
                    NamingStrategy = new CamelCaseNamingStrategy()
                };
                var jsonSettings = new JsonSerializerSettings
                {
                    NullValueHandling = NullValueHandling.Ignore,
                    ContractResolver = contractResolver,
                };
                string body = JsonConvert.SerializeObject(definitionToBeMigrated.ToJson(), jsonSettings);

                var content = new StringContent(body, Encoding.UTF8, "application/json");
                var result = await client.PostAsync(client.BaseAddress, content);

                var responseContent = await result.Content.ReadAsStringAsync();
                if (result.StatusCode != HttpStatusCode.OK && result.StatusCode != HttpStatusCode.Created)
                {

                    Log.LogError("Error migrating {DefinitionType}: {DefinitionName}. Please migrate it manually. \r\nUrl: POST {Url}\r\n{ErrorText}", typeof(DefinitionType).Name, definitionToBeMigrated.Name, result.RequestMessage.RequestUri.ToString(), responseContent);
                    continue;
                }
                else
                {
                    var targetObject = JsonConvert.DeserializeObject<DefinitionType>(responseContent);
                    definitionToBeMigrated.Id = targetObject.Id;
                    migratedDefinitions.Add(new Mapping()
                    {
                        Name = definitionToBeMigrated.Name,
                        SourceId = definitionToBeMigrated.GetSourceId(),
                        TargetId = targetObject.Id
                    });
                }
            }
            Log.LogInformation("{MigratedCount} of {TriedToMigrate} {DefinitionType}(s) got migrated..", migratedDefinitions.Count, definitionsToBeMigrated.Count(), typeof(DefinitionType).Name);
            return migratedDefinitions;
        }

        /// <summary>
        /// Make HTTP Request to update a Definition
        /// </summary>
        /// <typeparam name="DefinitionType"></typeparam>
        /// <param name="definitionsToBeMigrated"></param>
        /// <param name="parentIds">strings that are injected into the route parameters of the definitions url</param>
        /// <returns>List of Mappings</returns>
        public async Task<List<Mapping>> UpdateApiDefinitionsAsync<DefinitionType>(IEnumerable<DefinitionType> definitionsToBeMigrated, params string[] parentIds)
            where DefinitionType : RestApiDefinition, new()
        {
            var migratedDefinitions = new List<Mapping>();
            var apiPathAttribute = typeof(DefinitionType).GetCustomAttributes(typeof(ApiPathAttribute), false).OfType<ApiPathAttribute>().FirstOrDefault();

            foreach (var definitionToBeMigrated in definitionsToBeMigrated)
            {
                var client = GetHttpClient<DefinitionType>(parentIds);

                DefaultContractResolver contractResolver = new DefaultContractResolver
                {
                    NamingStrategy = new CamelCaseNamingStrategy()
                };
                var jsonSettings = new JsonSerializerSettings
                {
                    NullValueHandling = NullValueHandling.Ignore,
                    ContractResolver = contractResolver,
                };
                string body = JsonConvert.SerializeObject(definitionToBeMigrated.ToJson(), jsonSettings);

                var content = new StringContent(body, Encoding.UTF8, "application/json");
                string suffix = "";
                if (apiPathAttribute == null || apiPathAttribute.IncludeIdOnUpdate)
                {
                    suffix = "/" + RestUrlHelper.EscapeSegment(definitionToBeMigrated.Id);
                }
                HttpResponseMessage result = null;
                switch (apiPathAttribute.UpdateVerb)
                {
                    case HttpVerbs.Patch:
                        result = await client.PatchAsync(client.BaseAddress.ToString() + suffix, content);
                        break;
                    default:
                        result = await client.PutAsync(client.BaseAddress.ToString() + suffix, content);
                        break;
                }

                var responseContent = await result.Content.ReadAsStringAsync();
                if (result.StatusCode != HttpStatusCode.OK && result.StatusCode != HttpStatusCode.NotModified)
                {
                    Log.LogError("Error migrating {DefinitionType}: {DefinitionName}. Please migrate it manually. \r\nUrl: {Verb} {Url}\r\n{ErrorText}", typeof(DefinitionType).Name, definitionToBeMigrated.Name, result.RequestMessage.Method.Method, result.RequestMessage.RequestUri.ToString(), responseContent);
                    continue;
                }
                else if (result.StatusCode == HttpStatusCode.NotModified)
                {
                    Log.LogInformation("{DefinitionType}: {DefinitionName}) was already up to date.", typeof(DefinitionType).Name, definitionToBeMigrated.Name);
                    migratedDefinitions.Add(new Mapping()
                    {
                        Name = definitionToBeMigrated.Name,
                        TargetId = definitionToBeMigrated.Id
                    });
                }
                else
                {
                    var targetObject = JsonConvert.DeserializeObject<DefinitionType>(responseContent);
                    definitionToBeMigrated.Id = targetObject.Id;
                    migratedDefinitions.Add(new Mapping()
                    {
                        Name = definitionToBeMigrated.Name,
                        TargetId = targetObject.Id
                    });
                }
            }
            Log.LogInformation("{MigratedCount} of {TriedToMigrate} {DefinitionType}(s) got migrated..", migratedDefinitions.Count, definitionsToBeMigrated.Count(), typeof(DefinitionType).Name);
            return migratedDefinitions;
        }

        /// <summary>
        /// Performs an update or create operation on the target definition
        /// </summary>
        /// <typeparam name="DefinitionType"></typeparam>
        /// <param name="sourceDef"></param>
        /// <param name="targetDef"></param>
        /// <param name="parentIds"></param>
        /// <returns></returns>
        public async Task<DefinitionType> SyncDefinition<DefinitionType>(DefinitionType sourceDef, DefinitionType targetDef, params string[] parentIds)
            where DefinitionType : RestApiDefinition, ISynchronizeable<DefinitionType>, new()
        {
            if (targetDef == null || string.IsNullOrEmpty(targetDef.Id))
            {
                // Could not find targetProc, let's build it
                targetDef = sourceDef.CloneAsNew();

                var result = await CreateApiDefinitionsAsync<DefinitionType>(new DefinitionType[] { targetDef }, parentIds);
                if (result.Count == 0)
                {
                    System.Threading.Interlocked.Increment(ref _failedSyncWrites);
                }
                else
                {
                    Log.LogInformation("Created target {0} entry for [{1}] in [{2}]", typeof(DefinitionType).Name, targetDef.Name, Options.Name);
                }
            }
            else
            {
                // Go ahead and update the target process details
                targetDef.UpdateWithExisting(sourceDef);

                var result = await UpdateApiDefinitionsAsync<DefinitionType>(new DefinitionType[] { targetDef }, parentIds);
                if (result.Count == 0)
                {
                    System.Threading.Interlocked.Increment(ref _failedSyncWrites);
                }
                else
                {
                    Log.LogInformation("Updated target {0} entry for [{1}] in [{2}]", typeof(DefinitionType).Name, targetDef.Name, Options.Name);
                }
            }

            return targetDef;
        }

        /// <summary>
        /// Move work item group to another page and section
        /// </summary>
        /// <param name="group"></param>
        /// <param name="processId"></param>
        /// <param name="witRefName"></param>
        /// <param name="pageId"></param>
        /// <param name="sectionId"></param>
        /// <param name="oldPageId"></param>
        /// <param name="oldSectionId"></param>
        /// <returns></returns>
        public async Task<bool> MoveWorkItemGroupToNewPage(WorkItemGroup group, string processId, string witRefName, string pageId, string sectionId, string oldPageId, string oldSectionId)
        {
            return await MoveWorkItemGroup(group, processId, witRefName, pageId, sectionId, oldSectionId, oldPageId);
        }
        /// <summary>
        /// Move a work item group from one Layout->Section to another Layout->Section
        /// </summary>
        /// <param name="group"></param>
        /// <param name="processId"></param>
        /// <param name="witRefName"></param>
        /// <param name="pageId"></param>
        /// <param name="sectionId"></param>
        /// <param name="oldSectionId"></param>
        /// <returns></returns>
        public async Task<bool> MoveWorkItemGroupWithinPage(WorkItemGroup group, string processId, string witRefName, string pageId, string sectionId, string oldSectionId)
        {
            return await MoveWorkItemGroup(group, processId, witRefName, pageId, sectionId, oldSectionId);
        }


        private async Task<bool> MoveWorkItemGroup(WorkItemGroup group, string processId, string witRefName, string pageId, string sectionId, string oldSectionId, string oldPageId = null)
        {
            var client = GetHttpClient(
                RestUrlHelper.CombinePath(new UriBuilder(Options.Organisation).ToString(), "_apis/work/processes") +
                $"/{RestUrlHelper.EscapeSegment(processId)}/workItemTypes/{RestUrlHelper.EscapeSegment(witRefName)}/layout/pages/{RestUrlHelper.EscapeSegment(pageId)}/sections/{RestUrlHelper.EscapeSegment(sectionId)}/groups/{RestUrlHelper.EscapeSegment(group.Id)}?" +
                $"removeFromSectionId={RestUrlHelper.EscapeSegment(oldSectionId)}" +
                (!string.IsNullOrEmpty(oldPageId) ? $"&removeFromPageId={RestUrlHelper.EscapeSegment(oldPageId)}" : ""),
                "api-version=6.1-preview.1");

            DefaultContractResolver contractResolver = new DefaultContractResolver
            {
                NamingStrategy = new CamelCaseNamingStrategy()
            };
            var jsonSettings = new JsonSerializerSettings
            {
                NullValueHandling = NullValueHandling.Ignore,
                ContractResolver = contractResolver,
            };
            string body = JsonConvert.SerializeObject(group.ToJson(), jsonSettings);

            var content = new StringContent(body, Encoding.UTF8, "application/json");
            var result = await client.PutAsync(client.BaseAddress, content);

            var responseContent = await result.Content.ReadAsStringAsync();
            if (result.StatusCode != HttpStatusCode.OK && result.StatusCode != HttpStatusCode.Created)
            {
                Log.LogError("Error moving {DefinitionType}: {processId}::{witRefName}::{pageId}::{sectionId}::{groupLabel}. Please migrate it manually. \r\nUrl: PUT {Url}\r\n{ErrorText}", typeof(WorkItemGroup).Name, processId, witRefName, pageId, sectionId, group.Label, result.RequestMessage.RequestUri.ToString(), responseContent);
                System.Threading.Interlocked.Increment(ref _failedSyncWrites);
                return false;
            }
            else
            {
                var targetObject = JsonConvert.DeserializeObject<WorkItemGroup>(responseContent);
                group.Id = targetObject.Id;
                return true;
            }
        }

        /// <summary>
        /// Move a work item control from out Layout->Group to another Layout->Group
        /// </summary>
        /// <param name="control"></param>
        /// <param name="processId"></param>
        /// <param name="witRefName"></param>
        /// <param name="groupId"></param>
        /// <param name="fieldName"></param>
        /// <param name="oldGroupId"></param>
        /// <returns></returns>
        public async Task<bool> MoveWorkItemControlToOtherGroup(WorkItemControl control, string processId, string witRefName, string groupId, string fieldName, string oldGroupId)
        {
            return await MoveWorkItemControl(control, processId, witRefName, groupId, fieldName, oldGroupId);
        }
        /// <summary>
        /// Adds a work item control to an existing Layout->Group
        /// </summary>
        /// <param name="control"></param>
        /// <param name="processId"></param>
        /// <param name="witRefName"></param>
        /// <param name="groupId"></param>
        /// <param name="fieldName"></param>
        /// <returns></returns>
        public async Task<bool> AddWorkItemControlToGroup(WorkItemControl control, string processId, string witRefName, string groupId, string fieldName)
        {
            return await MoveWorkItemControl(control, processId, witRefName, groupId, fieldName);
        }


        /// <summary>
        /// Shows or hides a layout control, group or system control. Hiding an inherited one stores an override on the
        /// target process (#3242).
        /// </summary>
        public async Task<bool> SetLayoutVisibility(LayoutVisibilityChange change, string processId, string witRefName)
        {
            var layoutPath = RestUrlHelper.CombinePath(new UriBuilder(Options.Organisation).ToString(), "_apis/work/processes") +
                $"/{RestUrlHelper.EscapeSegment(processId)}/workItemTypes/{RestUrlHelper.EscapeSegment(witRefName)}/layout";
            string path;
            switch (change.Target)
            {
                case LayoutVisibilityTarget.Control:
                    path = $"{layoutPath}/groups/{RestUrlHelper.EscapeSegment(change.GroupId)}/controls/{RestUrlHelper.EscapeSegment(change.ControlId)}";
                    break;
                case LayoutVisibilityTarget.Group:
                    path = $"{layoutPath}/pages/{RestUrlHelper.EscapeSegment(change.PageId)}/sections/{RestUrlHelper.EscapeSegment(change.SectionId)}/groups/{RestUrlHelper.EscapeSegment(change.GroupId)}";
                    break;
                default:
                    path = $"{layoutPath}/systemcontrols/{RestUrlHelper.EscapeSegment(change.ControlId)}";
                    break;
            }
            var client = GetHttpClient(path, "api-version=7.1");
            // The group update rejects a body without its label.
            var body = change.Target == LayoutVisibilityTarget.Group
                ? JsonConvert.SerializeObject(new { label = change.Label, visible = change.Visible })
                : JsonConvert.SerializeObject(new { visible = change.Visible });
            var result = await client.PatchAsync(client.BaseAddress.ToString(), new StringContent(body, Encoding.UTF8, "application/json"));
            if (result.StatusCode != HttpStatusCode.OK)
            {
                var responseContent = await result.Content.ReadAsStringAsync();
                Log.LogError("Error setting visibility of {LayoutTarget} [{Label}] on [{WorkItemType}] to {Visible}. Please change it manually. \r\nUrl: PATCH {Url}\r\n{ErrorText}", change.Target, change.Label, witRefName, change.Visible, result.RequestMessage.RequestUri.ToString(), responseContent);
                System.Threading.Interlocked.Increment(ref _failedSyncWrites);
                return false;
            }
            return true;
        }

        private async Task<bool> MoveWorkItemControl(WorkItemControl control, string processId, string witRefName, string groupId, string fieldName, string oldGroupId = null)
        {
            var client = GetHttpClient(
                RestUrlHelper.CombinePath(new UriBuilder(Options.Organisation).ToString(), "_apis/work/processes") +
                $"/{RestUrlHelper.EscapeSegment(processId)}/workItemTypes/{RestUrlHelper.EscapeSegment(witRefName)}/layout/groups/{RestUrlHelper.EscapeSegment(groupId)}/Controls/{RestUrlHelper.EscapeSegment(fieldName)}?" +
                (!string.IsNullOrEmpty(oldGroupId) ? $"removeFromGroupId={RestUrlHelper.EscapeSegment(oldGroupId)}" : ""),
                "api-version=6.1-preview.1");

            DefaultContractResolver contractResolver = new DefaultContractResolver
            {
                NamingStrategy = new CamelCaseNamingStrategy()
            };
            var jsonSettings = new JsonSerializerSettings
            {
                NullValueHandling = NullValueHandling.Ignore,
                ContractResolver = contractResolver,
            };
            string body = JsonConvert.SerializeObject(control.ToJson(), jsonSettings);

            var content = new StringContent(body, Encoding.UTF8, "application/json");
            var result = await client.PutAsync(client.BaseAddress, content);

            var responseContent = await result.Content.ReadAsStringAsync();
            if (result.StatusCode != HttpStatusCode.OK && result.StatusCode != HttpStatusCode.Created)
            {
                Log.LogError("Error moving {DefinitionType}: {processId}::{witRefName}::{groupLabel}::{controlLabel}. Please migrate it manually. \r\nUrl: PUT {Url}\r\n{ErrorText}", typeof(WorkItemGroup).Name, processId, witRefName, groupId, control.Label, result.RequestMessage.RequestUri.ToString(), responseContent);
                System.Threading.Interlocked.Increment(ref _failedSyncWrites);
                return false;
            }
            else
            {
                var targetObject = JsonConvert.DeserializeObject<WorkItemControl>(responseContent);
                control.Id = targetObject.Id;
                return true;
            }
        }
    }

    public static class HttpClientExt
    {
        public static void AddToPath(this HttpClient client, string pathToAdd)
        {
            client.BaseAddress = new Uri($"https://{client.BaseAddress.Host}:{client.BaseAddress.Port}{client.BaseAddress.LocalPath}{pathToAdd}{client.BaseAddress.Query}");
        }
    }
}
