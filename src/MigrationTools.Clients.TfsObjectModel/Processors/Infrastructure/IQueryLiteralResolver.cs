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
            // Each work item type the literal can select gets the value its own maps give it, as FieldMappingTool applies
            // them to a work item: the "*" maps, then that type's maps, in order. A type whose maps do not match keeps the
            // value. With no type named, every type with its own map counts, and so does any other type ("*" maps only).
            var typesWithMaps = entries.Select(e => e.WorkItemType).Where(t => t != AllTypes).Distinct(StringComparer.OrdinalIgnoreCase).ToList();
            var types = namedWorkItemTypes.Count > 0
                ? namedWorkItemTypes.ToList()
                : typesWithMaps.Concat(new[] { AllTypes }).ToList();

            var outcomes = new List<string>();
            var usedMapping = false;
            var defaultRefused = false;
            foreach (var type in types)
            {
                var value = site.Value;
                var lastWriteRefused = false;
                // FieldMappingTool applies every "*" map before the type's own maps, whatever the configuration order.
                foreach (var (_, map) in entries.Where(e => e.WorkItemType == AllTypes || (type != AllTypes && string.Equals(e.WorkItemType, type, StringComparison.OrdinalIgnoreCase)))
                    .OrderBy(e => e.WorkItemType == AllTypes ? 0 : 1))
                {
                    // FieldValueMap reads the source field, never the value an earlier map wrote: each map looks up the
                    // original literal and the last one that writes wins.
                    var hit = map.valueMapping?.FirstOrDefault(kv => string.Equals(kv.Key, site.Value, StringComparison.Ordinal));
                    if (hit?.Key != null)
                    {
                        value = hit.Value.Value;
                        usedMapping = true;
                        lastWriteRefused = false;
                    }
                    else if (!string.IsNullOrWhiteSpace(map.defaultValue))
                    {
                        if (site.Kind == LiteralComparisonKind.Positive)
                        {
                            value = map.defaultValue;
                        }
                        else
                        {
                            // The default is this type's last write so far; a negative comparison cannot use it.
                            lastWriteRefused = true;
                        }
                    }
                }
                defaultRefused |= lastWriteRefused;
                outcomes.Add(value);
            }
            if (defaultRefused)
            {
                return new LiteralResolution(site.Value, LiteralOutcome.KeptUnresolved,
                    $"{site.Field} '{site.Value}' is used in a negative comparison and a value map's default value is the last write for a work item type it can select; the default would change the result, so the literal is kept as it was");
            }
            var candidates = outcomes.Distinct(StringComparer.Ordinal).ToList();
            if (candidates.Count > 1)
            {
                return new LiteralResolution(site.Value, LiteralOutcome.KeptConflict,
                    $"{site.Field} '{site.Value}' becomes different values for different work item types ({string.Join(", ", candidates.Select(c => $"'{c}'"))}) and the query does not limit it to one type; the maps conflict, so the literal is kept as it was");
            }
            var result = candidates.Count == 1 ? candidates[0] : site.Value;
            if (!string.Equals(result, site.Value, StringComparison.Ordinal))
            {
                return usedMapping
                    ? new LiteralResolution(result, LiteralOutcome.Mapped)
                    : new LiteralResolution(result, LiteralOutcome.Defaulted, $"{site.Field} '{site.Value}' is not in the value map; the default value '{result}' is used");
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
