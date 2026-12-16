using System;
using System.Collections.Generic;
using System.Linq;
using Microsoft.Extensions.Logging;
using MigrationTools.FieldMaps.AzureDevops.ObjectModel;
using MigrationTools.Tools;
using MigrationTools.Tools.Interfaces;

namespace MigrationTools.Processors.Infrastructure
{
    internal enum LiteralComparisonKind
    {
        /// <summary><c>=</c>, <c>UNDER</c>, <c>IN</c>, <c>EVER</c>, <c>WAS EVER</c>.</summary>
        Positive,

        /// <summary><c>&lt;&gt;</c>, <c>NOT UNDER</c>, <c>NOT IN</c>.</summary>
        Negative
    }

    /// <summary>One quoted string literal that a query compares a field with.</summary>
    internal sealed class LiteralSite
    {
        public LiteralSite(string field, LiteralComparisonKind kind, int start, int length, string value)
        {
            Field = field;
            Kind = kind;
            Start = start;
            Length = length;
            Value = value;
        }

        /// <summary>The field reference name, without brackets.</summary>
        public string Field { get; }

        public LiteralComparisonKind Kind { get; }

        /// <summary>Position of the opening quote in the query text.</summary>
        public int Start { get; }

        /// <summary>Length of the literal including both quotes.</summary>
        public int Length { get; }

        /// <summary>The literal's content with <c>''</c> read as <c>'</c>.</summary>
        public string Value { get; }

        public int End => Start + Length;
    }

    internal enum LiteralOutcome
    {
        Unchanged,
        Mapped,
        Defaulted,
        KeptUnresolved,
        KeptConflict
    }

    internal sealed class LiteralResolution
    {
        public LiteralResolution(string newValue, LiteralOutcome outcome, string warning = null)
        {
            NewValue = newValue;
            Outcome = outcome;
            Warning = warning;
        }

        public string NewValue { get; }
        public LiteralOutcome Outcome { get; }

        /// <summary>Names the field and the literal; the caller adds the query name.</summary>
        public string Warning { get; }

        public bool IsKept => Outcome == LiteralOutcome.KeptUnresolved || Outcome == LiteralOutcome.KeptConflict;

        public static LiteralResolution Unchanged(string value) => new LiteralResolution(value, LiteralOutcome.Unchanged);
    }

    internal sealed class QueryRewriteMessage
    {
        public QueryRewriteMessage(LogLevel level, string text)
        {
            Level = level;
            Text = text;
        }

        public LogLevel Level { get; }
        public string Text { get; }
    }

    internal sealed class QueryRewriteResult
    {
        public QueryRewriteResult(string text, int keptUnresolved, IReadOnlyList<QueryRewriteMessage> messages)
        {
            Text = text;
            KeptUnresolved = keptUnresolved;
            Messages = messages;
        }

        public string Text { get; }

        /// <summary>Literals (or a whole unreadable query) left as they were because they could not be resolved.</summary>
        public int KeptUnresolved { get; }

        public IReadOnlyList<QueryRewriteMessage> Messages { get; }
    }

    internal interface IQueryLiteralResolver
    {
        LiteralResolution Resolve(LiteralSite site, IReadOnlyCollection<string> namedWorkItemTypes);
    }

    /// <summary>
    /// Resolves query literals the way work items are migrated: area and iteration paths through
    /// <see cref="TfsNodeStructureTool.ResolveTargetPath"/>, other fields through the configured <see cref="FieldValueMap"/> entries.
    /// </summary>
    internal sealed class QueryLiteralResolver : IQueryLiteralResolver
    {
        internal const string AreaPathField = "System.AreaPath";
        internal const string IterationPathField = "System.IterationPath";
        internal const string AllTypes = "*";

        private readonly TfsNodeStructureTool _nodeStructure;
        private readonly Dictionary<string, List<(string WorkItemType, FieldValueMapOptions Map)>> _valueMaps;

        public QueryLiteralResolver(TfsNodeStructureTool nodeStructure, IEnumerable<(string WorkItemType, FieldValueMapOptions Map)> valueMaps, ILogger logger)
        {
            _nodeStructure = nodeStructure;
            _valueMaps = new Dictionary<string, List<(string, FieldValueMapOptions)>>(StringComparer.OrdinalIgnoreCase);
            foreach (var entry in valueMaps ?? Enumerable.Empty<(string, FieldValueMapOptions)>())
            {
                if (string.IsNullOrEmpty(entry.Map?.sourceField))
                {
                    continue;
                }
                if (!_valueMaps.TryGetValue(entry.Map.sourceField, out var list))
                {
                    list = new List<(string, FieldValueMapOptions)>();
                    _valueMaps[entry.Map.sourceField] = list;
                }
                list.Add(entry);
            }
            foreach (var map in _valueMaps.Values.SelectMany(l => l).Select(e => e.Map).Distinct()
                .Where(m => !string.IsNullOrEmpty(m.targetField) && !string.Equals(m.targetField, m.sourceField, StringComparison.OrdinalIgnoreCase)))
            {
                logger?.LogInformation("Shared queries: the value map for '{sourceField}' writes to '{targetField}'; query literals compared with '{sourceField}' are mapped, the field name is not changed", map.sourceField, map.targetField, map.sourceField);
            }
        }

        public static QueryLiteralResolver Create(TfsNodeStructureTool nodeStructure, IFieldMappingTool fieldMapping, ILogger logger)
        {
            var maps = fieldMapping?.Items?
                .SelectMany(kv => kv.Value.OfType<FieldValueMap>().Select(m => (kv.Key, m.Config)))
                .Where(e => e.Config != null)
                .ToList();
            return new QueryLiteralResolver(nodeStructure, maps, logger);
        }

        public LiteralResolution Resolve(LiteralSite site, IReadOnlyCollection<string> namedWorkItemTypes)
        {
            if (string.Equals(site.Field, AreaPathField, StringComparison.OrdinalIgnoreCase))
            {
                return ResolvePath(site, TfsNodeStructureType.Area);
            }
            if (string.Equals(site.Field, IterationPathField, StringComparison.OrdinalIgnoreCase))
            {
                return ResolvePath(site, TfsNodeStructureType.Iteration);
            }
            return ResolveValue(site, namedWorkItemTypes ?? Array.Empty<string>());
        }

        private LiteralResolution ResolvePath(LiteralSite site, TfsNodeStructureType nodeType)
        {
            if (_nodeStructure == null)
            {
                return LiteralResolution.Unchanged(site.Value);
            }
            ResolvedTargetPath resolved;
            try
            {
                resolved = _nodeStructure.ResolveTargetPath(site.Value, nodeType);
            }
            catch (Exception ex)
            {
                return new LiteralResolution(site.Value, LiteralOutcome.KeptUnresolved,
                    $"{site.Field} '{site.Value}' could not be mapped to the target ({ex.Message}); the literal is kept as it was");
            }
            if (string.Equals(resolved.TargetUserPath, site.Value, StringComparison.Ordinal))
            {
                return LiteralResolution.Unchanged(site.Value);
            }
            if (resolved.Kind == ResolvedPathKind.Historical)
            {
                return new LiteralResolution(resolved.TargetUserPath, LiteralOutcome.Mapped,
                    $"{site.Field} '{site.Value}' is not in the source tree; it becomes '{resolved.TargetUserPath}' under the historical path, as on the migrated work items");
            }
            return new LiteralResolution(resolved.TargetUserPath, LiteralOutcome.Mapped);
        }

        private LiteralResolution ResolveValue(LiteralSite site, IReadOnlyCollection<string> namedWorkItemTypes)
        {
            if (!_valueMaps.TryGetValue(site.Field, out var entries))
            {
                return LiteralResolution.Unchanged(site.Value);
            }
            var applicable = namedWorkItemTypes.Count == 0
                ? entries
                : entries.Where(e => e.WorkItemType == AllTypes || namedWorkItemTypes.Contains(e.WorkItemType, StringComparer.OrdinalIgnoreCase)).ToList();

            var mapped = new List<string>();
            var defaulted = new List<string>();
            var defaultRefused = false;
            foreach (var (_, map) in applicable)
            {
                var hit = map.valueMapping?.FirstOrDefault(kv => string.Equals(kv.Key, site.Value, StringComparison.Ordinal));
                if (hit?.Key != null)
                {
                    mapped.Add(hit.Value.Value);
                }
                else if (!string.IsNullOrWhiteSpace(map.defaultValue))
                {
                    if (site.Kind == LiteralComparisonKind.Positive)
                    {
                        defaulted.Add(map.defaultValue);
                    }
                    else
                    {
                        defaultRefused = true;
                    }
                }
            }

            var candidates = mapped.Concat(defaulted).Distinct(StringComparer.Ordinal).ToList();
            if (candidates.Count > 1)
            {
                return new LiteralResolution(site.Value, LiteralOutcome.KeptConflict,
                    $"{site.Field} '{site.Value}' maps to different values for different work item types ({string.Join(", ", candidates.Select(c => $"'{c}'"))}) and the query names no single type; the maps conflict, so the literal is kept as it was");
            }
            if (candidates.Count == 1)
            {
                var value = candidates[0];
                if (string.Equals(value, site.Value, StringComparison.Ordinal))
                {
                    return LiteralResolution.Unchanged(site.Value);
                }
                return mapped.Count > 0
                    ? new LiteralResolution(value, LiteralOutcome.Mapped)
                    : new LiteralResolution(value, LiteralOutcome.Defaulted, $"{site.Field} '{site.Value}' is not in the value map; the default value '{value}' is used");
            }
            if (defaultRefused)
            {
                return new LiteralResolution(site.Value, LiteralOutcome.KeptUnresolved,
                    $"{site.Field} '{site.Value}' is not in the value map and is used in a negative comparison, where the default value would change the result; the literal is kept as it was");
            }
            return LiteralResolution.Unchanged(site.Value);
        }
    }
}
