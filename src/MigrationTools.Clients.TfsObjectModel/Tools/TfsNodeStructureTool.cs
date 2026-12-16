using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.RegularExpressions;
using System.Xml;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging;
using Microsoft.Extensions.Options;
using Microsoft.TeamFoundation.Common;
using Microsoft.TeamFoundation.Server;
using MigrationTools.Clients;
using MigrationTools.DataContracts;
using MigrationTools.Endpoints;
using MigrationTools.Exceptions;
using MigrationTools.FieldMaps;
using MigrationTools.Processors.Infrastructure;
using MigrationTools.Services;
using MigrationTools.Tools.Infrastructure;
using Newtonsoft.Json;
using ILogger = Serilog.ILogger;


namespace MigrationTools.Tools
{
    public enum TfsNodeStructureType
    {
        Area,
        Iteration
    }

    internal enum ResolvedPathKind
    {
        /// <summary>A mapping in the options matched the path.</summary>
        Mapped,

        /// <summary>No mapping matched; the source project name became the target project name.</summary>
        ProjectRenamed,

        /// <summary>The path is gone from the source and is placed under the historical path.</summary>
        Historical
    }

    internal sealed class ResolvedTargetPath
    {
        public ResolvedTargetPath(string sourcePath, string targetUserPath, ResolvedPathKind kind)
        {
            SourcePath = sourcePath;
            TargetUserPath = targetUserPath;
            Kind = kind;
        }

        public string SourcePath { get; }
        public string TargetUserPath { get; }
        public ResolvedPathKind Kind { get; }
    }

    public struct TfsNodeStructureToolSettings
    {
        public string SourceProjectName;
        public string TargetProjectName;

        public Dictionary<string, bool> FoundNodes;
    }

    /// <summary>
    /// Tool for creating missing area and iteration path nodes in the target project during migration. Configurable through TfsNodeStructureToolOptions to specify which node types to create.
    /// </summary>
    public class TfsNodeStructureTool : Tool<TfsNodeStructureToolOptions>
    {
        private readonly Dictionary<string, NodeInfo> _pathToKnownNodeMap = new Dictionary<string, NodeInfo>(StringComparer.OrdinalIgnoreCase);

        // Target structure roots (\Project\Area, \Project\Iteration) whose whole tree has been read into the map. Looking
        // a node up one at a time makes the object model download the project tree again whenever it has changed, which on
        // a busy target never ends and fills the disk (#3408); the tree is read once instead.
        private readonly HashSet<string> _loadedTargetRoots = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

        // Nodes read from the target tree that this run has not yet visited; the first visit still sets iteration dates.
        private readonly HashSet<string> _preloadedNotVisited = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

        private ICommonStructureService4 _sourceCommonStructureService;

        private TfsLanguageMapOptions _sourceLanguageMaps;
        private TfsLanguageMapOptions _targetLanguageMaps;

        private ProjectInfo _sourceProjectInfo;

        private string _sourceProjectName;
        private NodeInfo[] _sourceRootNodes;
        private ICommonStructureService4 _targetCommonStructureService;

        private string _targetProjectName;
        private KeyValuePair<string, string>? _lastResortRemapRule;

        public WorkItemMetrics workItemMetrics { get; private set; }

        public TfsNodeStructureTool(IOptions<TfsNodeStructureToolOptions> options, IServiceProvider services, ILogger<TfsNodeStructureTool> logger, ITelemetryLogger telemetryLogger)
            : base(options, services, logger, telemetryLogger)
        {
            workItemMetrics = services.GetRequiredService<WorkItemMetrics>();
        }

        public void ApplySettings(TfsNodeStructureToolSettings settings)
        {
            _sourceProjectName = settings.SourceProjectName;
            _targetProjectName = settings.TargetProjectName;
        }

        public void ValidateAllNodesExistOrAreMapped(TfsProcessor processor, List<WorkItemData> sourceWorkItems, string sourceProject, string targetProject)
        {
            ContextLog.Information("Validating::Check that all Area & Iteration paths from Source have a valid mapping on Target");
            if (!Options.Enabled && targetProject != sourceProject)
            {
                Log.LogError("Source and Target projects have different names, but  NodeStructureEnricher is not enabled. Cant continue... please enable nodeStructureEnricher in the config and restart.");
                throw new MigrationRunStoppedException("Source and Target projects have different names, but the node structure tool is not enabled.");
            }
            if (Options.Enabled)
            {
                List<NodeStructureItem> nodeStructureMissingItems = GetMissingRevisionNodes(processor, sourceWorkItems);
                if (Options.RemovedPaths == RemovedPathsHandling.PlaceUnderHistorical) { LogHistoricalCounts(); }
                if (ValidateTargetNodesExist(nodeStructureMissingItems))
                {
                    Log.LogError("Missing Iterations in Target preventing progress, check log for list. To continue you MUST configure IterationMaps or AreaMaps that matches the missing paths..");
                    throw new MigrationRunStoppedException("Missing Iterations in Target preventing progress. Configure IterationMaps or AreaMaps that match the missing paths.");
                }
            }
            else
            {
                ContextLog.Error("nodeStructureEnricher is disabled! Please enable it in the config.");
            }
        }

        public string GetNewNodeName(string sourceNodePath, TfsNodeStructureType nodeStructureType)
        {
            Log.LogDebug("NodeStructureEnricher.GetNewNodeName({sourceNodePath}, {nodeStructureType})", sourceNodePath, nodeStructureType.ToString());
            if (!Options.Enabled)
            {
                Log.LogWarning("nodeStructureEnricher is disabled! You may get migration errors!");
                return sourceNodePath;
            }
            var mappers = GetMaps(nodeStructureType);
            var lastResortRule = GetLastResortRemappingRule();

            Log.LogDebug("NodeStructureEnricher.GetNewNodeName::Mappers", mappers);
            if (mappers != null)
            {
                foreach (var mapper in mappers)
                {
                    Log.LogDebug("NodeStructureEnricher.GetNewNodeName::Mappers::{key}", mapper.Match);
                    if (Regex.IsMatch(sourceNodePath, mapper.Match, RegexOptions.IgnoreCase))
                    {
                        Log.LogDebug("NodeStructureEnricher.GetNewNodeName::Mappers::{key}::Match", mapper.Match);
                        string replacement = Regex.Replace(sourceNodePath, mapper.Match, mapper.Replacement, RegexOptions.IgnoreCase);
                        Log.LogDebug("NodeStructureEnricher.GetNewNodeName::Mappers::{key}::replaceWith({replace})", mapper.Match, replacement);
                        return replacement;
                    }
                    else
                    {
                        Log.LogDebug("NodeStructureEnricher.GetNewNodeName::Mappers::{key}::NoMatch", mapper.Match);
                    }
                }
            }
            if (!Regex.IsMatch(sourceNodePath, lastResortRule.Key, RegexOptions.IgnoreCase))
            {
                Log.LogWarning("NodeStructureEnricher.NodePathNotAnchoredException({sourceNodePath}, {nodeStructureType})", sourceNodePath, nodeStructureType.ToString());
                throw new NodePathNotAnchoredException($"This path is not anchored in the source project name: {sourceNodePath}");
            }

            return Regex.Replace(sourceNodePath, lastResortRule.Key, lastResortRule.Value, RegexOptions.IgnoreCase);
        }

        // User paths (project name first, no Area or Iteration segment) of every node in the source project, per structure type,
        // read once from the source and compared without case.
        private readonly Dictionary<TfsNodeStructureType, HashSet<string>> _sourceTreePaths = new Dictionary<TfsNodeStructureType, HashSet<string>>();

        private readonly HashSet<string> _placedUnderHistorical = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        private readonly HashSet<string> _resolvedToExisting = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        private int _historicalNodesCreated;

        /// <summary>Distinct source paths placed under the historical path in this run, whether the node was created or already there.</summary>
        internal int PlacedUnderHistorical => _placedUnderHistorical.Count;

        /// <summary>Distinct source paths that resolved to a node the target already had.</summary>
        internal int ResolvedToExisting => _resolvedToExisting.Count;

        /// <summary>Nodes this run created under the historical path.</summary>
        internal int HistoricalNodesCreated => _historicalNodesCreated;

        /// <summary>
        /// Decides where a revision's area or iteration path lands on the target. It depends on the mappings, the options and the
        /// source tree only, never on what the target holds, so the check and the save step always agree.
        /// </summary>
        internal ResolvedTargetPath ResolveTargetPath(string sourcePath, TfsNodeStructureType nodeType)
        {
            if (!Options.Enabled)
            {
                return new ResolvedTargetPath(sourcePath, GetNewNodeName(sourcePath, nodeType), ResolvedPathKind.ProjectRenamed);
            }
            foreach (var mapper in GetMaps(nodeType) ?? [])
            {
                if (Regex.IsMatch(sourcePath, mapper.Match, RegexOptions.IgnoreCase))
                {
                    return new ResolvedTargetPath(sourcePath, GetNewNodeName(sourcePath, nodeType), ResolvedPathKind.Mapped);
                }
            }
            if (Options.RemovedPaths == RemovedPathsHandling.StopRun)
            {
                return new ResolvedTargetPath(sourcePath, GetNewNodeName(sourcePath, nodeType), ResolvedPathKind.ProjectRenamed);
            }

            var segments = sourcePath.Split(new[] { '\\' }, StringSplitOptions.RemoveEmptyEntries);
            bool anchored = segments.Length > 0 && string.Equals(segments[0], _sourceProjectName, StringComparison.OrdinalIgnoreCase);
            if (anchored && IsInSourceTree(string.Join("\\", segments), nodeType))
            {
                return new ResolvedTargetPath(sourcePath, GetNewNodeName(sourcePath, nodeType), ResolvedPathKind.ProjectRenamed);
            }
            var kept = anchored ? segments.Skip(1) : segments;
            var historical = string.Join("\\", new[] { _targetProjectName, Options.HistoricalPath }.Concat(kept));
            return new ResolvedTargetPath(sourcePath, historical, ResolvedPathKind.Historical);
        }

        /// <summary>Gives the tool the nodes of the source tree, as user paths, instead of reading them from the source.</summary>
        internal void UseSourceTree(TfsNodeStructureType nodeType, IEnumerable<string> userPaths)
        {
            _sourceTreePaths[nodeType] = new HashSet<string>(userPaths.Select(NormalisePath), StringComparer.OrdinalIgnoreCase);
        }

        internal void UseLanguageMaps(TfsLanguageMapOptions source, TfsLanguageMapOptions target)
        {
            _sourceLanguageMaps = source;
            _targetLanguageMaps = target;
        }

        private static string NormalisePath(string path) => string.Join("\\", path.Split(new[] { '\\' }, StringSplitOptions.RemoveEmptyEntries));

        private bool IsInSourceTree(string userPath, TfsNodeStructureType nodeType)
        {
            if (!_sourceTreePaths.TryGetValue(nodeType, out var paths))
            {
                paths = ReadSourceTree(nodeType);
                _sourceTreePaths[nodeType] = paths;
            }
            return paths.Contains(userPath);
        }

        private HashSet<string> ReadSourceTree(TfsNodeStructureType nodeType)
        {
            var structureName = GetLocalizedNodeStructureTypeName(nodeType, _sourceLanguageMaps);
            var rootPath = ("\\" + _sourceProjectName + "\\" + structureName);
            var root = _sourceRootNodes.FirstOrDefault(n => string.Equals(n.Path, rootPath, StringComparison.OrdinalIgnoreCase))
                ?? throw new InvalidOperationException($"Unable to read the source {nodeType} tree: no node at {rootPath}.").AsMigrationToolsException(MigrationToolsException.ExceptionSource.Configuration);
            var tree = _sourceCommonStructureService.GetNodesXml(new[] { root.Uri }, true);
            var paths = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (XmlElement node in tree.SelectNodes("//Node").OfType<XmlElement>())
            {
                var systemPath = node.GetAttribute("Path");
                if (!string.IsNullOrEmpty(systemPath))
                {
                    paths.Add(NormalisePath(GetUserFriendlyPath(systemPath)));
                }
            }
            ContextLog.Information(" Read the source {nodeType} tree once: {count} nodes", nodeType, paths.Count);
            return paths;
        }

        private KeyValuePair<string, string> GetLastResortRemappingRule()
        {
            if (_lastResortRemapRule == null)
            {
                // We need to escape different symbols:
                // - On the _search_ side, everything is taken care of by Regex.Escape()
                // - On the _replace_ side we need to escape the $ sign only
                // Note that an escaped white space ("\ ") is _not_ an issue on the search side, the engine will understand that it's meant to be a literal white space.
                var searchEscapedSourceProjectName = Regex.Escape(_sourceProjectName);
                var replaceEscapedSourceProjectName = _sourceProjectName.Replace("$", "$$");
                var replaceEscapedTargetProjectName = _targetProjectName.Replace("$", "$$");

                _lastResortRemapRule = new KeyValuePair<string, string>($"^{searchEscapedSourceProjectName}", $"{replaceEscapedTargetProjectName}");
            }

            return _lastResortRemapRule.Value;
        }

        internal void UseTargetStructureService(ICommonStructureService4 targetCommonStructureService, string targetProjectName)
        {
            _targetCommonStructureService = targetCommonStructureService;
            _targetProjectName = targetProjectName;
        }

        /// <summary>Reads the whole tree under a target structure root once and adds every node in it to the map.</summary>
        internal void LoadTargetTree(NodeInfo root)
        {
            if (!_loadedTargetRoots.Add(root.Path))
            {
                return;
            }
            _pathToKnownNodeMap[root.Path] = root;
            XmlElement tree = _targetCommonStructureService.GetNodesXml(new[] { root.Uri }, true);
            int count = 0;
            foreach (XmlElement node in tree.SelectNodes("//Node").OfType<XmlElement>())
            {
                string path = node.GetAttribute("Path");
                if (string.IsNullOrEmpty(path) || string.Equals(path, root.Path, StringComparison.OrdinalIgnoreCase))
                {
                    continue;
                }
                if (!_pathToKnownNodeMap.ContainsKey(path))
                {
                    _pathToKnownNodeMap[path] = new NodeInfo(node.GetAttribute("NodeID"), node.GetAttribute("Name"), node.GetAttribute("StructureType"), new Property[0], node.GetAttribute("ParentID"), node.GetAttribute("ProjectID"), path);
                    _preloadedNotVisited.Add(path);
                    count++;
                }
            }
            Log.LogInformation(" Read the target tree {root} once: {count} existing nodes", root.Path, count);
        }

        private void EnsureTargetTreeLoaded(string nodePath)
        {
            // \Project\Area\... or \Project\Iteration\...: the root is the first two segments.
            var match = Regex.Match(nodePath, @"^(?<root>\\[^\\]+\\[^\\]+)");
            if (!match.Success || _loadedTargetRoots.Contains(match.Groups["root"].Value))
            {
                return;
            }
            NodeInfo root;
            try
            {
                root = _targetCommonStructureService.GetNodeFromPath(match.Groups["root"].Value);
            }
            catch (CommonStructureSubsystemException)
            {
                return;
            }
            LoadTargetTree(root);
        }

        internal NodeInfo GetOrCreateNode(string nodePath, DateTime? startDate, DateTime? finishDate)
        {
            Log.LogDebug("TfsNodeStructureTool:GetOrCreateNode({nodePath}, {startDate}, {finishDate})", nodePath, startDate, finishDate);
            EnsureTargetTreeLoaded(nodePath);
            if (_pathToKnownNodeMap.TryGetValue(nodePath, out var info))
            {
                if (_preloadedNotVisited.Remove(nodePath))
                {
                    Log.LogInformation(" Node {0} already exists in the target", nodePath);
                    SetIterationDates(info, nodePath, startDate, finishDate);
                }
                else
                {
                    Log.LogInformation(" Node {0} already migrated, nothing to do", nodePath);
                }
                return info;
            }

            Log.LogInformation(" Processing Node: {0}, start date: {1}, finish date: {2}", nodePath, startDate, finishDate);

            // Find the closest existing ancestor. When the target tree has been read, every existing node is in the map,
            // so this asks the server nothing.
            var currentAncestorPath = nodePath;
            var pathSegments = new Stack<string>();
            NodeInfo parentNode = null;
            do
            {
                var match = Regex.Match(currentAncestorPath, @"(?<parentPath>^.+)?\\(?<nodeName>[^\\]+)\\?$");
                if (match.Success)
                {
                    var nodeName = match.Groups["nodeName"].Value;

                    // Store the list of nodes to creates on the way down
                    pathSegments.Push(nodeName);

                    // Move up the path
                    currentAncestorPath = match.Groups["parentPath"].Success
                        ? match.Groups["parentPath"].Value
                        : string.Empty;
                    _pathToKnownNodeMap.TryGetValue(currentAncestorPath, out parentNode);
                    if (parentNode == null && !IsInLoadedTree(currentAncestorPath))
                    {
                        try
                        {
                            parentNode = _targetCommonStructureService.GetNodeFromPath(currentAncestorPath);
                        }
                        catch (Exception)
                        {
                            Log.LogDebug("  Not Found:", currentAncestorPath);
                            parentNode = null;
                        }
                    }
                }
                else
                {
                    throw new InvalidOperationException($"This does not look like a valid area or iteration path: {currentAncestorPath}");
                }
            } while (parentNode == null && !string.IsNullOrEmpty(currentAncestorPath));

            if (parentNode == null)
            {
                Log.LogCritical($"Path {nodePath} is not anchored in the target project, it cannot be created.");
                throw new MigrationRunStoppedException("Path is not anchored in the target project and cannot be created.");
            }

            // Now that we have a parent, we can start creating nodes down the tree from that point
            do
            {
                var currentNodeName = pathSegments.Pop();
                var currentNodePath = $@"{parentNode.Path}\{currentNodeName}";
                if (_pathToKnownNodeMap.TryGetValue(currentNodePath, out var known))
                {
                    _preloadedNotVisited.Remove(currentNodePath);
                    parentNode = known;
                }
                else if (IsInLoadedTree(currentNodePath))
                {
                    // The tree was read and this node is not in it: create it without asking for it first.
                    parentNode = CreateNode(currentNodeName, currentNodePath, parentNode);
                }
                else
                {
                    try
                    {
                        parentNode = _targetCommonStructureService.GetNodeFromPath(currentNodePath);
                        _pathToKnownNodeMap[parentNode.Path] = parentNode;
                        Log.LogDebug("  Node {node} already exists", currentNodePath);
                        Log.LogTrace("{node}", parentNode);
                    }
                    catch (CommonStructureSubsystemException)
                    {
                        parentNode = CreateNode(currentNodeName, currentNodePath, parentNode);
                    }
                }

                SetIterationDates(parentNode, currentNodePath, startDate, finishDate);
            } while (!string.Equals(parentNode.Path, nodePath, StringComparison.InvariantCultureIgnoreCase));

            return parentNode;
        }

        /// <summary>Finds a target node, from the tree read once where it has been; throws when the node does not exist.</summary>
        internal NodeInfo FindTargetNode(string nodePath)
        {
            EnsureTargetTreeLoaded(nodePath);
            if (_pathToKnownNodeMap.TryGetValue(nodePath, out var node))
            {
                return node;
            }
            if (IsInLoadedTree(nodePath))
            {
                throw new CommonStructureSubsystemException($"{nodePath} is not in the target tree");
            }
            return _targetCommonStructureService.GetNodeFromPath(nodePath);
        }

        private bool IsInLoadedTree(string path) =>
            _loadedTargetRoots.Any(root => string.Equals(path, root, StringComparison.OrdinalIgnoreCase)
                || path.StartsWith(root + "\\", StringComparison.OrdinalIgnoreCase));

        private NodeInfo CreateNode(string nodeName, string nodePath, NodeInfo parent)
        {
            NodeInfo created;
            try
            {
                var newPathUri = _targetCommonStructureService.CreateNode(nodeName, parent.Uri);
                Log.LogDebug("  Node {newPathUri} has been created", newPathUri);
                created = _targetCommonStructureService.GetNode(newPathUri);
            }
            catch (CommonStructureSubsystemException createError)
            {
                // Someone else may have made it since the tree was read: read this one path before giving up.
                try
                {
                    created = _targetCommonStructureService.GetNodeFromPath(nodePath);
                    Log.LogDebug("  Node {node} was created by someone else during the run", nodePath);
                }
                catch (CommonStructureSubsystemException)
                {
                    Log.LogError(createError, "Creating Node {node}", nodePath);
                    throw createError;
                }
            }
            _pathToKnownNodeMap[created.Path] = created;
            return created;
        }

        private void SetIterationDates(NodeInfo node, string nodePath, DateTime? startDate, DateTime? finishDate)
        {
            if (startDate == null || finishDate == null)
            {
                return;
            }
            try
            {
                _targetCommonStructureService.SetIterationDates(node.Uri, startDate, finishDate);
                Log.LogDebug("  Node {node} has been assigned {startDate} / {finishDate}", nodePath, startDate, finishDate);
            }
            catch (CommonStructureSubsystemException ex)
            {
                Log.LogWarning(ex, " Unable to set {node}dates of {startDate} / {finishDate}", nodePath, startDate, finishDate);
            }
        }

        private List<NodeMapping> GetMaps(TfsNodeStructureType nodeStructureType)
        {
            switch (nodeStructureType)
            {
                case TfsNodeStructureType.Area:
                    return Options.Areas != null ? Options.Areas.Mappings : [];
                case TfsNodeStructureType.Iteration:
                    return Options.Iterations != null ? Options.Iterations.Mappings : [];
                default:
                    throw new ArgumentOutOfRangeException(nameof(nodeStructureType), nodeStructureType, null);
            }
        }

        public void ProcessorExecutionBegin(TfsProcessor processor)
        {
            Log.LogDebug("TfsNodeStrictureTool: Enabled={enabled}", Options.Enabled);
            if (Options.Enabled)
            {
                EntryForProcessorType(processor);
                LogObsoleteOptionNames();
                Log.LogDebug("TfsNodeStrictureTool: CopyAllSourceNodes={CopyAllSourceNodes}", Options.CopyAllSourceNodesEnabled);
                if (Options.CopyAllSourceNodesEnabled)
                {
                    Log.LogInformation("Migrating all Nodes before the Processor run.");
                    ObjectModelStepGuard.Run("Node structure migration", processor.Target.Options.Collection?.ToString(), MigrateAllNodeStructures);
                    RefreshForProcessorType(processor);
                }
                else
                {
                    Log.LogInformation("SKIP: Migrating all Nodes before the Processor run.");
                }
            }
            else
            {
                Log.LogWarning("TfsNodeStructureTool: TfsNodeStructureTool is disabled! This may cause work item migration errors! ");
            }
        }

        private bool _obsoleteNamesLogged;

        /// <summary>Warns once per run (the tool is a singleton) for each old option name in use.</summary>
        internal int LogObsoleteOptionNames()
        {
            if (_obsoleteNamesLogged)
            {
                return 0;
            }
            _obsoleteNamesLogged = true;
            var warnings = Options.ObsoleteNameWarnings();
            foreach (var warning in warnings)
            {
                ContextLog.Warning("{warning}", warning);
            }
            return warnings.Count;
        }

        /// <summary>
        /// Readies the tool to resolve paths for a processor that is not a <see cref="TfsProcessor"/>, such as the shared query
        /// processor. State already set by an earlier work item processor in the same run is kept.
        /// </summary>
        public void PrepareForQueries(TfsEndpoint source, TfsEndpoint target)
        {
            PrepareForQueries(
                source.Options.Project,
                target.Options.Project,
                () => (ICommonStructureService4)source.TfsCollection.GetService(typeof(ICommonStructureService4)),
                source.Options.LanguageMaps,
                () => (ICommonStructureService4)target.TfsCollection.GetService(typeof(ICommonStructureService4)),
                target.Options.LanguageMaps);
        }

        internal void PrepareForQueries(string sourceProject, string targetProject, Func<ICommonStructureService4> sourceService, TfsLanguageMapOptions sourceLanguageMaps, Func<ICommonStructureService4> targetService, TfsLanguageMapOptions targetLanguageMaps)
        {
            // State from an earlier processor is kept only for the same project pair; another pair starts afresh, so its
            // paths are never resolved against the earlier source tree or target root.
            if ((_sourceProjectName != null && !string.Equals(_sourceProjectName, sourceProject, StringComparison.OrdinalIgnoreCase))
                || (_targetProjectName != null && !string.Equals(_targetProjectName, targetProject, StringComparison.OrdinalIgnoreCase)))
            {
                ResetProjectState();
            }
            _sourceProjectName ??= sourceProject;
            _targetProjectName ??= targetProject;
            if (_sourceCommonStructureService is null)
            {
                _sourceCommonStructureService = sourceService();
                _sourceProjectInfo = _sourceCommonStructureService.GetProjectFromName(_sourceProjectName);
                _sourceRootNodes = _sourceCommonStructureService.ListStructures(_sourceProjectInfo.Uri);
            }
            _sourceLanguageMaps ??= sourceLanguageMaps;
            _targetCommonStructureService ??= targetService();
            _targetLanguageMaps ??= targetLanguageMaps;
            _preparedForQueries = true;
        }

        private bool _preparedForQueries;

        /// <summary>
        /// Drops the state a shared query processor installed, so a later processor that creates nodes reads its own
        /// endpoints and never writes through the query processor's connection.
        /// </summary>
        internal void ReleaseQueryState()
        {
            if (_preparedForQueries)
            {
                ResetProjectState();
            }
        }

        private void ResetProjectState()
        {
            _sourceProjectName = null;
            _targetProjectName = null;
            _lastResortRemapRule = null;
            _sourceCommonStructureService = null;
            _targetCommonStructureService = null;
            _sourceProjectInfo = null;
            _sourceRootNodes = null;
            _sourceLanguageMaps = null;
            _targetLanguageMaps = null;
            _pathToKnownNodeMap.Clear();
            _loadedTargetRoots.Clear();
            _preloadedNotVisited.Clear();
            _sourceTreePaths.Clear();
            _placedUnderHistorical.Clear();
            _resolvedToExisting.Clear();
            _preparedForQueries = false;
        }

        protected void EntryForProcessorType(TfsProcessor processor)
        {
            if (processor is null)
            {
                throw new Exception("Processor is null");
            }
            else
            {
                ReleaseQueryState();
                if (_sourceCommonStructureService is null)
                {
                    _sourceCommonStructureService = (ICommonStructureService4)processor.Source.GetService<ICommonStructureService4>();
                    _sourceProjectInfo = _sourceCommonStructureService.GetProjectFromName(processor.Source.Options.Project);
                    _sourceRootNodes = _sourceCommonStructureService.ListStructures(_sourceProjectInfo.Uri);
                    _sourceLanguageMaps = processor.Source.Options.LanguageMaps;
                    _sourceProjectName = processor.Source.Options.Project;
                }
                if (_targetCommonStructureService is null)
                {
                    _targetCommonStructureService = processor.Target.GetService<ICommonStructureService4>();
                    _targetLanguageMaps = processor.Target.Options.LanguageMaps;
                    _targetProjectName = processor.Target.Options.Project;
                }
            }
        }

        protected void RefreshForProcessorType(TfsProcessor processor)
        {
            // Not RefreshCache(true): a forced refresh downloads all the metadata again even when nothing changed (#3408).
            // The plain refresh still picks up the nodes this run created.
            var store = ((TfsWorkItemMigrationClient)processor.Target.WorkItems).Store;
            if (store != null)
            {
                ObjectModelStepGuard.Run("Work item store refresh", processor.Target.Options.Collection?.ToString(), () => store.RefreshCache());
            }
        }

        private void CreateNodes(XmlNodeList nodeList, string treeType, TfsNodeStructureType nodeStructureType)
        {
            foreach (var item in nodeList.OfType<XmlElement>())
            {
                // We work on the system paths, but user-friendly paths are used in maps
                var userFriendlyPath = GetUserFriendlyPath(item.Attributes["Path"].Value);

                var shouldCreateNode = ShouldCreateNode(userFriendlyPath, nodeStructureType);
                var isParentOfSelectedBasePath = CheckIsParentOfSelectedBasePath(userFriendlyPath);
                if (!shouldCreateNode && !isParentOfSelectedBasePath)
                {
                    // It is not a selected path or a descendant, and it cannot be the parent of a selected path, so we can skip it.
                    continue;
                }

                if (shouldCreateNode)
                {
                    DateTime? startDate = null;
                    DateTime? finishDate = null;
                    if (treeType == "Iteration")
                    {
                        if (item.Attributes["StartDate"] != null)
                        {
                            startDate = DateTime.Parse(item.Attributes["StartDate"].Value);
                        }
                        if (item.Attributes["FinishDate"] != null)
                        {
                            finishDate = DateTime.Parse(item.Attributes["FinishDate"].Value);
                        }
                    }

                    var newUserPath = GetNewNodeName(userFriendlyPath, nodeStructureType);
                    var newSystemPath = GetSystemPath(newUserPath, nodeStructureType, _targetLanguageMaps);

                    var targetNode = GetOrCreateNode(newSystemPath, startDate, finishDate);
                    _pathToKnownNodeMap[targetNode.Path] = targetNode;
                }

                if (item.HasChildNodes)
                {
                    // Again, ...Parent/Children/ActualChildNode... in the XML, so we skip Children
                    CreateNodes(item.ChildNodes[0].ChildNodes, treeType, nodeStructureType);
                }
            }
        }

        private string GetSystemPath(string newUserPath, TfsNodeStructureType structureType, TfsLanguageMapOptions languageMap)
        {

            string matchtext = @"^(?<projectName>[^\\]+)(\\(?<restOfThePath>.*))?$"; //^(?<projectName>[^\\]+)\\(?<restOfThePath>.*)$
            var match = Regex.Match(newUserPath, matchtext);
            if (!match.Success)
            {
                throw new InvalidOperationException($"This path is not a valid area or iteration path: {newUserPath}");
            }

            var structureName = GetLocalizedNodeStructureTypeName(structureType, languageMap);

            var systemPath = $"\\{match.Groups["projectName"].Value}\\{structureName}";
            if (match.Groups["restOfThePath"].Success)
            {
                systemPath += $"\\{match.Groups["restOfThePath"]}";
            }
            return systemPath;
        }

        private static string GetUserFriendlyPath(string systemNodePath)
        {
            // Shape of the path is \SourceProject\StructureType\Rest\Of\The\Path, user-friendly shape skips StructureType and initial \
            var match = Regex.Match(systemNodePath, @"^\\(?<sourceProject>[^\\]+)\\[^\\]+(\\(?<restOfThePath>.*))?$");
            if (!match.Success)
            {
                throw new InvalidOperationException($"This path is not a valid area or iteration path: {systemNodePath}");
            }
            string sourceProject = match.Groups["sourceProject"].Value;
            string restOfThePath = match.Groups["restOfThePath"].Success ? match.Groups["restOfThePath"].Value : string.Empty;

            return restOfThePath == string.Empty ? sourceProject : $"{sourceProject}\\{restOfThePath}";
        }

        private void MigrateAllNodeStructures()
        {
            Log.LogDebug("NodeStructureEnricher.MigrateAllNodeStructures({@areaMaps}, {@iterationMaps})", Options.Areas, Options.Iterations);
            //////////////////////////////////////////////////
            ProcessCommonStructure(_sourceLanguageMaps.AreaPath, _targetLanguageMaps.AreaPath, _targetProjectName, TfsNodeStructureType.Area);
            //////////////////////////////////////////////////
            ProcessCommonStructure(_sourceLanguageMaps.IterationPath, _targetLanguageMaps.IterationPath, _targetProjectName, TfsNodeStructureType.Iteration);
            //////////////////////////////////////////////////
        }

        private string GetLocalizedNodeStructureTypeName(TfsNodeStructureType value, TfsLanguageMapOptions languageMap)
        {
            if (languageMap.AreaPath.IsNullOrEmpty() || languageMap.IterationPath.IsNullOrEmpty())
            {
                Log.LogWarning("TfsNodeStructureTool::GetLocalizedNodeStructureTypeName - Language map is empty for either Area or Iteration!");
                Log.LogTrace("languageMap: {@languageMap}", languageMap);
            }
            switch (value)
            {
                case TfsNodeStructureType.Area:
                    return languageMap.AreaPath.IsNullOrEmpty() ? "Area" : languageMap.AreaPath; // a ? "if_true" : "if_false";

                case TfsNodeStructureType.Iteration:
                    return languageMap.IterationPath.IsNullOrEmpty() ? "Iteration" : languageMap.IterationPath;
                default:
                    throw new InvalidOperationException("Not a valid NodeStructureType ").AsMigrationToolsException(MigrationToolsException.ExceptionSource.Internal);
            }
        }

        private void ProcessCommonStructure(string treeTypeSource, string localizedTreeTypeName, string projectTarget, TfsNodeStructureType nodeStructureType)
        {
            Log.LogDebug("NodeStructureEnricher.ProcessCommonStructure({treeTypeSource}, {treeTypeTarget})", treeTypeSource, localizedTreeTypeName);

            var startPath = ("\\" + _sourceProjectName + "\\" + treeTypeSource).ToLower();
            Log.LogDebug("Source Node Path StartsWith [{startPath}]", startPath);

            // (i.e. "\CoolProject\Area" )
            var nodes = _sourceRootNodes.Where(n => n.Path.ToLower().StartsWith(startPath));
            if (nodes.Count() > 1)
            {
                Exception ex = new Exception(string.Format("Unable to load Common Structure for Source because more than one node path matches \"{0}\". {1}", treeTypeSource, JsonConvert.SerializeObject(nodes.Select(x => x.Path))));
                Log.LogError(ex, "Unable to load Common Structure for Source.");
                throw ex;
            }
            NodeInfo sourceNode = nodes.FirstOrDefault();
            if (sourceNode == null) // May run into language problems!!! This is to try and detect that
            {
                Exception ex = new Exception(string.Format("Unable to load Common Structure for Source. This is usually due to different language versions. Validate that '{0}' is the correct name in your version. ", treeTypeSource));
                Log.LogError(ex, "Unable to load Common Structure for Source.");
                throw ex.AsMigrationToolsException(MigrationToolsException.ExceptionSource.Configuration);
            }
            XmlElement sourceTree = _sourceCommonStructureService.GetNodesXml(new string[] { sourceNode.Uri }, true);
            NodeInfo structureParent;
            try // May run into language problems!!! This is to try and detect that
            {
                structureParent = _targetCommonStructureService.GetNodeFromPath(string.Format("\\{0}\\{1}", projectTarget, localizedTreeTypeName));
            }
            catch (Exception ex)
            {
                Exception ex2 = new Exception(string.Format("Unable to load Common Structure for Target.This is usually due to TFS having a different installed langauge version than was expected.. Validate that '{0}' is the correct name in your version. This would be something like 'Fläche' or 'Aire'. If you open the area tree in Visual Studio, or web access, you should see the name your langauage uses for 'Area' or 'Iteration. Do not try to add a specific area or iteration path to this field. Check the defaults on https://devopsmigration.io/Reference/Endpoints/TfsTeamProjectEndpoint/ for an example fro English.", localizedTreeTypeName), ex);
                throw ex2.AsMigrationToolsException(MigrationToolsException.ExceptionSource.Configuration);
            }

            LoadTargetTree(structureParent);

            if (Options.IncludeRootNodeEnabled)
            {
                XmlElement mainNode = sourceTree.ChildNodes.OfType<XmlElement>().First();
                CreateNewRootNode(mainNode, nodeStructureType);
            }
            if (sourceTree.ChildNodes[0].HasChildNodes)
            {
                // The XPath would look like this: /Nodes/Node[Name=Area]/Children/...
                // The Path attributes however look like that for the children of the Area node: /SourceProject/Area/SourceArea
                CreateNodes(sourceTree.ChildNodes[0].ChildNodes[0].ChildNodes, localizedTreeTypeName, nodeStructureType);
            }
        }

        private void CreateNewRootNode(XmlElement node, TfsNodeStructureType nodeStructureType)
        {
            string userFriendlyPath = GetUserFriendlyPath(node.Attributes["Path"].Value);
            string newUserPath = GetNewNodeName(userFriendlyPath, nodeStructureType);
            string newSystemPath = GetSystemPath(newUserPath, nodeStructureType, _targetLanguageMaps);
            if (!Regex.IsMatch(newSystemPath, @"\\" + nodeStructureType + @"\\?$"))
            {
                // Do not do anything if there is no node name after structure type for the new (target) node.
                // For example, if the path is just "\Project\Area" or "\Project\Iteration".
                // This will happen if there are no mappings for nodes.
                GetOrCreateNode(newSystemPath, null, null);
            }
        }

        private List<string> _matchedPath = new List<string>();

        /// <summary>
        /// Checks node-to-be-created with allowed BasePath's
        /// </summary>
        /// <param name="userFriendlyPath">The user-friendly path of the source node</param>
        /// <param name="nodeStructureType"></param>
        /// <returns>true/false</returns>
        private bool ShouldCreateNode(string userFriendlyPath, TfsNodeStructureType nodeStructureType)
        {
            var nodeOptions = nodeStructureType == TfsNodeStructureType.Area ? Options.Areas : Options.Iterations;

            if (nodeOptions?.Filters == null || nodeOptions.Filters.Count == 0)
            {
                return true;
            }
            List<string> allFilters = nodeOptions.Filters
            .SelectMany(entry => entry.Split(new[] { ',' }, StringSplitOptions.RemoveEmptyEntries))
            .ToList();

            foreach (var filter in allFilters)
            {
                if (DotNet.Globbing.Glob.Parse(filter).IsMatch(userFriendlyPath))
                {
                    if (!_matchedPath.Contains(userFriendlyPath))
                    {
                        _matchedPath.Add(userFriendlyPath);
                        return true;
                    }
                }
            }
            Log.LogWarning("The node {nodePath} is being excluded due to your Filters setting on TfsNodeStructureToolOptions. ", userFriendlyPath);
            return false;
        }

        /// <summary>
        /// Checks whether a path is a parent of a selected base path (meaning we cannot skip it entirely)
        /// </summary>
        /// <param name="userFriendlyPath">The user-friendly path of the source node</param>
        /// <returns>A boolean indicating whether the path is a parent of any positively selected base path.</returns>
        /// <exception cref="NotImplementedException"></exception>
        private bool CheckIsParentOfSelectedBasePath(string userFriendlyPath)
        {
            return _matchedPath != null ? _matchedPath.Where(onePath => !onePath.StartsWith("!"))
                                 .Any(onePath => onePath.StartsWith(userFriendlyPath)) : false;
        }

        public string GetFieldNameFromTfsNodeStructureToolType(TfsNodeStructureType nodeType)
        {
            string fieldName = "";
            switch (nodeType)
            {
                case TfsNodeStructureType.Iteration:
                    fieldName = "System.IterationPath";
                    break;
                case TfsNodeStructureType.Area:
                    fieldName = "System.AreaPath";
                    break;

            }
            return fieldName;
        }

        private static bool IsSameOrChildPath(string path, string parent) =>
            string.Equals(path, parent, StringComparison.OrdinalIgnoreCase)
            || path.StartsWith(parent + "\\", StringComparison.OrdinalIgnoreCase);

        public List<NodeStructureItem> CheckForMissingPaths(TfsProcessor processor, List<WorkItemData> workItems, TfsNodeStructureType nodeType)
        {
            EntryForProcessorType(processor);
            return CheckForMissingPaths(workItems, nodeType, processor.Target.Options.Collection?.ToString());
        }

        internal List<NodeStructureItem> CheckForMissingPaths(List<WorkItemData> workItems, TfsNodeStructureType nodeType, string targetCollection)
        {
            Log.LogDebug("TfsNodeStructureTool:CheckForMissingPaths");
            _targetCommonStructureService.ClearProjectInfoCache();

            string fieldName = GetFieldNameFromTfsNodeStructureToolType(nodeType);

            List<NodeStructureItem> nodePaths = workItems.SelectMany(x => x.Revisions.Values)
                //.Where(x => x.Fields[fieldName].Value.ToString().Contains("\\"))
                .Select(x => new NodeStructureItem() { sourcePath = x.Fields[fieldName].Value.ToString(), nodeType = nodeType.ToString() })
                .Distinct()
                .ToList();

            Log.LogDebug("TfsNodeStructureTool:CheckForMissingPaths::{nodeType}Nodes::{count}", nodeType.ToString(), nodePaths.Count);

            List<NodeStructureItem> missingPaths = new List<NodeStructureItem>();

            foreach (var missingItem in nodePaths)
            {
                Log.LogDebug("TfsNodeStructureTool:CheckForMissingPaths:Checking::{sourceSystemPath}", missingItem.sourceSystemPath);
                Log.LogTrace("TfsNodeStructureTool:CheckForMissingPaths:Checking::{@missingItem}", missingItem);
                bool keepProcessing = true;
                ResolvedTargetPath resolved = null;
                try
                {
                    resolved = ResolveTargetPath(missingItem.sourcePath, nodeType);
                    missingItem.targetPath = resolved.TargetUserPath;
                    Log.LogTrace("TfsNodeStructureTool:CheckForMissingPaths:GetNewNodeName::{@missingItem}", missingItem);
                }
                catch (NodePathNotAnchoredException)
                {
                    Log.LogDebug("TfsNodeStructureTool:CheckForMissingPaths:NodePathNotAnchoredException::{sourceSystemPath}", missingItem.sourceSystemPath);
                    Log.LogTrace("TfsNodeStructureTool:CheckForMissingPaths:NodePathNotAnchoredException::{@missingItem}", missingItem);
                    missingItem.anchored = false;
                    List<int> workItemsNotAncored = workItems.SelectMany(x => x.Revisions.Values)
                        .Where(x => IsSameOrChildPath(x.Fields[fieldName].Value.ToString(), missingItem.sourcePath))
                        .Select(x => x.WorkItemId)
                        .Distinct()
                        .ToList();
                    missingItem.workItems = workItemsNotAncored;
                    keepProcessing = false;
                    missingPaths.Add(missingItem);
                }
                if (keepProcessing)
                {
                    missingItem.targetSystemPath = GetSystemPath(missingItem.targetPath, nodeType, _targetLanguageMaps);
                    missingItem.sourceSystemPath = GetSystemPath(missingItem.sourcePath, nodeType, _sourceLanguageMaps);
                    if (resolved.Kind == ResolvedPathKind.Historical)
                    {
                        PlaceUnderHistorical(missingItem, targetCollection);
                        continue;
                    }
                    PopulateIterationDatesFronSource(missingItem);
                    try
                    {
                        Log.LogDebug("TfsNodeStructureTool:CheckForMissingPaths:CheckTarget::{targetSystemPath}", missingItem.targetSystemPath);
                        FindTargetNode(missingItem.targetSystemPath);
                        _resolvedToExisting.Add(missingItem.sourcePath);
                        Log.LogTrace("TfsNodeStructureTool:CheckForMissingPaths:CheckTarget::FOUND::{@missingItem}::FOUND", missingItem);
                    }
                    catch
                    {
                        Log.LogDebug("TfsNodeStructureTool:CheckForMissingPaths:CheckTarget::NOTFOUND:{targetSystemPath}", missingItem.targetSystemPath);
                        if (Options.CreateMissingPathsEnabled && ShouldCreateNode(missingItem.targetSystemPath, nodeType))
                        {

                            ObjectModelStepGuard.Run("Creating missing area and iteration paths", targetCollection,
                                () => GetOrCreateNode(missingItem.targetSystemPath, missingItem.startDate, missingItem.finishDate));
                        }
                        else
                        {
                            missingItem.workItems = workItems.SelectMany(x => x.Revisions.Values)
                                .Where(x => x.Fields[fieldName].Value.ToString() == missingItem.sourcePath)
                                .Select(x => x.WorkItemId)
                                .Distinct()
                                .ToList();
                            missingPaths.Add(missingItem);
                            Log.LogTrace("TfsNodeStructureTool:CheckForMissingPaths:CheckTarget::LOG-ONLY::{@missingItem}", missingItem);
                        }
                    }
                }
            }
            if (Options.CreateMissingPathsEnabled || _historicalNodesCreated > 0)
            {
                _targetCommonStructureService.ClearProjectInfoCache();
            }
            return missingPaths;
        }

        private void PlaceUnderHistorical(NodeStructureItem item, string targetCollection)
        {
            bool existed = true;
            try
            {
                FindTargetNode(item.targetSystemPath);
            }
            catch
            {
                existed = false;
            }
            if (!existed)
            {
                try
                {
                    ObjectModelStepGuard.Run("Creating historical area and iteration paths", targetCollection,
                        () => GetOrCreateNode(item.targetSystemPath, null, null));
                }
                catch (Exception ex)
                {
                    throw new MigrationRunStoppedException(
                        $"Could not create the historical node '{item.targetSystemPath}' on the target for the source path '{item.sourcePath}': {ex.Message}", ex);
                }
                _historicalNodesCreated++;
                ContextLog.Information(" Created historical {nodeType} node {targetSystemPath} for source path {sourcePath}", item.nodeType, item.targetSystemPath, item.sourcePath);
            }
            _placedUnderHistorical.Add(item.nodeType + ":" + item.sourcePath);
        }

        private void LogHistoricalCounts()
        {
            ContextLog.Information("Paths placed under {historicalPath}: {placed}; paths resolved to an existing target node: {existing}; nodes created under {historicalPathAgain}: {created}",
                Options.HistoricalPath, PlacedUnderHistorical, ResolvedToExisting, Options.HistoricalPath, HistoricalNodesCreated);
        }

        private void PopulateIterationDatesFronSource(NodeStructureItem missingItem)
        {
            if (missingItem.nodeType == "Iteration")
            {
                Log.LogDebug("TfsNodeStructureTool:PopulateIterationDatesFronSource:{sourceSystemPath}", missingItem.sourceSystemPath);
                try
                {
                    var sourceNode = _sourceCommonStructureService.GetNodeFromPath(missingItem.sourceSystemPath);
                    missingItem.startDate = sourceNode.StartDate;
                    missingItem.finishDate = sourceNode.FinishDate;
                    missingItem.sourcePathExists = true;
                }
                catch (Exception)
                {
                    Log.LogTrace("TfsNodeStructureTool:PopulateIterationDatesFronSource:{@missingItem}", missingItem);
                    missingItem.startDate = null;
                    missingItem.finishDate = null;
                    missingItem.sourcePathExists = false;
                }
            }
        }

        public List<NodeStructureItem> GetMissingRevisionNodes(TfsProcessor processor, List<WorkItemData> workItems)
        {
            List<NodeStructureItem> missingPaths = CheckForMissingPaths(processor, workItems, TfsNodeStructureType.Area);
            missingPaths.AddRange(CheckForMissingPaths(processor, workItems, TfsNodeStructureType.Iteration));
            return missingPaths;
        }

        public List<int> GetWorkItemIDsFromMissingRevisionNodes(List<NodeStructureItem> missingItems)
        {
            List<int> workItemsNotAncored = missingItems
                .Where(x => x.anchored = false)
                .SelectMany(x => x.workItems)
                .Distinct()
                .ToList();
            return workItemsNotAncored;
        }


        public bool ValidateTargetNodesExist(List<NodeStructureItem> missingItems)
        {
            if (missingItems.Count > 0)
            {
                Log.LogWarning("!! There are MISSING Area or Iteration Paths");
                Log.LogWarning("NOTE: It is NOT possible to migrate a work item if the Area or Iteration path does not exist on the target project. This is because the work item will be created with the same Area and Iteration path as the source work item with the project name swapped. The work item will not be created if the path does not exist. The only way to resolve this is to follow the instructions:");
                Log.LogWarning("!! There are {missingAreaPaths} Nodes (Area or Iteration) found in the history of the Source that are missing from the Target! These MUST be added or mapped before we can continue using the instructions on https://devopsmigration.io/Reference/Tools/TfsNodeStructureTool/#iteration-maps-and-area-maps", missingItems.Count);
                foreach (NodeStructureItem missingItem in missingItems)
                {
                    string mapper = GetMappingForMissingItem(missingItem);
                    bool isMapped = mapper.IsNullOrEmpty() ? false : true;
                    string workItemList = "n/a";
                    if (missingItem.workItems != null)
                    {
                        workItemList = string.Join(",", missingItem.workItems);
                    }
                    if (isMapped)
                    {
                        Log.LogWarning("MAPPED {nodeType}: sourcePath={sourcePath}, mapper={mapper}", missingItem.nodeType, missingItem.sourcePath, mapper);
                    }
                    else
                    {
                        Log.LogWarning("MISSING {nodeType}: sourcePath={sourcePath}, targetPath={targetPath}, anchored={anchored}, IDs={workItems}", missingItem.nodeType, missingItem.sourcePath, missingItem.targetPath, missingItem.anchored, workItemList);
                        var reviewLog = Services.GetService<WorkItemReviewLog>();
                        foreach (var id in missingItem.workItems ?? Enumerable.Empty<int>())
                        {
                            reviewLog?.Record(WorkItemReviewCategory.PathNotMapped,
                                $"{missingItem.nodeType} path '{missingItem.sourcePath}' (target '{missingItem.targetPath}') does not exist in the target and is not mapped.",
                                "Create the path in the target, or add a mapping in TfsNodeStructureTool, then re-run.",
                                sourceId: id.ToString());
                        }
                    }
                }

                return true;
            }
            return false;
        }

        public string GetMappingForMissingItem(NodeStructureItem missingItem)
        {
            var mappers = GetMaps((TfsNodeStructureType)Enum.Parse(typeof(TfsNodeStructureType), missingItem.nodeType, true));
            foreach (var mapper in mappers)
            {
                if (Regex.IsMatch(missingItem.sourcePath, mapper.Match, RegexOptions.IgnoreCase))
                {
                    return mapper.Match;
                }
            }
            return null;
        }

        private const string RegexPatternForAreaAndIterationPathsFix = "\\[?(?<key>System.AreaPath|System.IterationPath)+\\]?[^']*'(?<value>[^']*(?:''.[^']*)*)'";

        public string FixAreaPathAndIterationPathForTargetQuery(string sourceWIQLQuery, string sourceProject, string targetProject, ILogger Log)
        {

            string targetWIQLQuery = sourceWIQLQuery;

            if (string.IsNullOrWhiteSpace(targetWIQLQuery))
            {
                return targetWIQLQuery;
            }

            var matches = Regex.Matches(targetWIQLQuery, RegexPatternForAreaAndIterationPathsFix);


            if (string.IsNullOrWhiteSpace(sourceProject)
                || string.IsNullOrWhiteSpace(targetProject)
                || sourceProject == targetProject)
            {
                return targetWIQLQuery;
            }

            foreach (Match match in matches)
            {
                var value = match.Groups["value"].Value;
                if (string.IsNullOrWhiteSpace(value) || !value.StartsWith(sourceProject))
                    continue;

                var fieldType = match.Groups["key"].Value;
                TfsNodeStructureType structureType;
                switch (fieldType)
                {
                    case "System.AreaPath":
                        structureType = TfsNodeStructureType.Area;
                        break;
                    case "System.IterationPath":
                        structureType = TfsNodeStructureType.Iteration;
                        break;
                    default:
                        throw new InvalidOperationException($"Field type {fieldType} is not supported for query remapping.").AsMigrationToolsException(MigrationToolsException.ExceptionSource.Internal);
                }

                var remappedPath = GetNewNodeName(value, structureType);
                targetWIQLQuery = targetWIQLQuery.Replace(value, remappedPath);
            }

            Log?.Information("[FilterWorkItemsThatAlreadyExistInTarget] is enabled. Source project {sourceProject} is replaced with target project {targetProject} on the WIQLQuery which resulted into this target WIQLQuery \n \"{targetWIQLQuery}\" .", sourceProject, targetProject, targetWIQLQuery);

            return targetWIQLQuery;
        }

    }
}
