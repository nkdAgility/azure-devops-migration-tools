using System;
using System.Collections.Generic;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;
using Microsoft.Extensions.Logging;

namespace MigrationTools.Processors.Infrastructure
{
    /// <summary>
    /// Rewrites the WIQL of a shared query so that it points at the target project. Team-scoped macros such as
    /// <c>@CurrentIteration('[Project]\Team')</c> and <c>@TeamAreas</c> carry the project name in square brackets,
    /// which the plain <c>'Project</c> replacement does not reach.
    /// </summary>
    public static class SharedQueryWiqlRewriter
    {
        // Only the argument of a team-scoped macro is a team reference; other '[x]\y' string literals are left alone.
        private static readonly Regex TeamReference = new Regex(@"(?<macro>@(?:CurrentIteration|TeamAreas)\s*\(\s*)'\[(?<project>[^\]]+)\]\\(?<team>[^']+)'", RegexOptions.Compiled | RegexOptions.IgnoreCase);
        private static readonly Regex TeamId = new Regex(@"\s*<id:[^>]*>$", RegexOptions.Compiled);

        public static string Rewrite(string wiql, string sourceProject, string targetProject, bool prefixProjectToNodes, IDictionary<string, string> fieldMappings)
        {
            // the ' should only items at the start of areapath etc.; WIQL is case-insensitive
            var fixedQueryText = Regex.Replace(wiql, "'" + Regex.Escape(sourceProject), "'" + targetProject.Replace("$", "$$"), RegexOptions.IgnoreCase);

            if (prefixProjectToNodes)
            {
                // we need to inject the team name as a folder in the structure too
                fixedQueryText = fixedQueryText.Replace($"{targetProject}\\", $"{targetProject}\\{sourceProject}\\");
            }

            // team context, e.g. @CurrentIteration('[Source]\Team') becomes @CurrentIteration('[Target]\Team')
            // the server may append the source team id, e.g. '[Source]\Team <id:guid>', which is meaningless in the target
            fixedQueryText = TeamReference.Replace(fixedQueryText, m => IsProject(m, sourceProject)
                ? $"{m.Groups["macro"].Value}'[{targetProject}]\\{TeamId.Replace(m.Groups["team"].Value, string.Empty)}'"
                : m.Value);

            if (fieldMappings != null)
            {
                foreach (var sourceField in fieldMappings.Keys)
                {
                    fixedQueryText = fixedQueryText.Replace(sourceField, fieldMappings[sourceField]);
                }
            }
            return fixedQueryText;
        }

        /// <summary>
        /// Rewrites the WIQL as <see cref="Rewrite(string, string, string, bool, IDictionary{string, string})"/> does, but first
        /// resolves every quoted literal compared with a field through <paramref name="resolver"/>. The text steps then run only
        /// on the text outside the literals the resolver changed. A <c>null</c> resolver gives the same text as the other overload.
        /// </summary>
        internal static QueryRewriteResult Rewrite(string wiql, string sourceProject, string targetProject, bool prefixProjectToNodes, IDictionary<string, string> fieldMappings, IQueryLiteralResolver resolver)
        {
            var messages = new List<QueryRewriteMessage>();
            if (resolver == null)
            {
                return new QueryRewriteResult(Rewrite(wiql, sourceProject, targetProject, prefixProjectToNodes, fieldMappings), 0, messages);
            }
            if (!WiqlLiteralTokenizer.TryFindLiterals(wiql, out var literals))
            {
                messages.Add(new QueryRewriteMessage(LogLevel.Warning, "the query text could not be read (an unterminated string or field name), so its paths and values were not mapped"));
                return new QueryRewriteResult(Rewrite(wiql, sourceProject, targetProject, prefixProjectToNodes, fieldMappings), 1, messages);
            }

            var kept = 0;
            var finalValues = new Dictionary<LiteralSite, string>();
            var replacements = new List<(int Start, int Length, string Text)>();
            foreach (var site in literals.Sites)
            {
                var resolution = resolver.Resolve(site, literals.TypesFor(site));
                finalValues[site] = site.Value;
                if (resolution.IsKept)
                {
                    kept++;
                }
                if (resolution.Warning != null)
                {
                    messages.Add(new QueryRewriteMessage(resolution.Outcome == LiteralOutcome.Defaulted ? LogLevel.Information : LogLevel.Warning, resolution.Warning));
                }
                if ((resolution.Outcome == LiteralOutcome.Mapped || resolution.Outcome == LiteralOutcome.Defaulted) && resolution.NewValue != site.Value)
                {
                    var value = IsPathField(site.Field) && prefixProjectToNodes ? PrefixProject(resolution.NewValue, sourceProject, targetProject) : resolution.NewValue;
                    if (resolution.Warning == null)
                    {
                        messages.Add(new QueryRewriteMessage(LogLevel.Debug, $"{site.Field} '{site.Value}' becomes '{value}'"));
                    }
                    finalValues[site] = value;
                    replacements.Add((site.Start, site.Length, WiqlLiteralTokenizer.Quote(value)));
                }
            }

            foreach (var list in literals.Lists.Where(l => l.OnlyStrings && l.Sites.Any(s => finalValues[s] != s.Value)))
            {
                var seen = new HashSet<string>(StringComparer.Ordinal);
                for (var i = 0; i < list.Sites.Count; i++)
                {
                    var site = list.Sites[i];
                    if (seen.Add(finalValues[site]) || i == 0)
                    {
                        continue;
                    }
                    // drop the separator before the duplicate together with it; the previous entry stays or is dropped on its own
                    var previousEnd = list.Sites[i - 1].End;
                    replacements.RemoveAll(r => r.Start == site.Start);
                    replacements.Add((previousEnd, site.End - previousEnd, string.Empty));
                }
            }

            var text = new StringBuilder();
            var position = 0;
            foreach (var r in replacements.OrderBy(r => r.Start))
            {
                text.Append(Rewrite(wiql.Substring(position, r.Start - position), sourceProject, targetProject, prefixProjectToNodes, fieldMappings));
                text.Append(r.Text);
                position = r.Start + r.Length;
            }
            text.Append(Rewrite(wiql.Substring(position), sourceProject, targetProject, prefixProjectToNodes, fieldMappings));
            return new QueryRewriteResult(text.ToString(), kept, messages);
        }

        private static bool IsPathField(string field) =>
            string.Equals(field, QueryLiteralResolver.AreaPathField, StringComparison.OrdinalIgnoreCase)
            || string.Equals(field, QueryLiteralResolver.IterationPathField, StringComparison.OrdinalIgnoreCase);

        private static string PrefixProject(string path, string sourceProject, string targetProject)
        {
            var targetRoot = targetProject + "\\";
            if (!path.StartsWith(targetRoot, StringComparison.OrdinalIgnoreCase) || path.StartsWith(targetRoot + sourceProject + "\\", StringComparison.OrdinalIgnoreCase)
                || string.Equals(path, targetRoot + sourceProject, StringComparison.OrdinalIgnoreCase))
            {
                return path;
            }
            return path.Substring(0, targetRoot.Length) + sourceProject + "\\" + path.Substring(targetRoot.Length);
        }

        public static string ReplaceTeam(string wiql, string project, string fromTeam, string toTeam)
        {
            return TeamReference.Replace(wiql, m => IsProject(m, project) && string.Equals(m.Groups["team"].Value, fromTeam, StringComparison.OrdinalIgnoreCase)
                ? $"{m.Groups["macro"].Value}'[{project}]\\{toTeam}'"
                : m.Value);
        }

        public static IEnumerable<string> GetReferencedTeams(string wiql, string project)
        {
            return TeamReference.Matches(wiql).Cast<Match>()
                .Where(m => IsProject(m, project))
                .Select(m => TeamId.Replace(m.Groups["team"].Value, string.Empty))
                .Distinct(StringComparer.OrdinalIgnoreCase);
        }

        private static bool IsProject(Match match, string project)
        {
            return string.Equals(match.Groups["project"].Value, project, StringComparison.OrdinalIgnoreCase);
        }
    }
}
