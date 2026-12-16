using System;
using System.Collections.Generic;
using System.Linq;
using System.Text;

namespace MigrationTools.Processors.Infrastructure
{
    internal enum WiqlTokenKind
    {
        /// <summary>A bracketed name, e.g. <c>[System.AreaPath]</c>; <see cref="WiqlToken.Value"/> holds it without brackets.</summary>
        Field,

        /// <summary>A bare name: a keyword or an unbracketed field.</summary>
        Word,

        /// <summary>A single-quoted string; <see cref="WiqlToken.Value"/> holds it unescaped.</summary>
        String,

        Number,
        Operator,
        Punctuation,
        Macro,
        Other
    }

    internal sealed class WiqlToken
    {
        public WiqlToken(WiqlTokenKind kind, int start, int length, string value)
        {
            Kind = kind;
            Start = start;
            Length = length;
            Value = value;
        }

        public WiqlTokenKind Kind { get; }
        public int Start { get; }
        public int Length { get; }
        public string Value { get; }

        public bool Is(WiqlTokenKind kind, string value) => Kind == kind && string.Equals(Value, value, StringComparison.OrdinalIgnoreCase);

        public override string ToString() => $"{Kind}:{Value}";
    }

    /// <summary>A parenthesised list of literals after <c>IN</c> or <c>NOT IN</c>.</summary>
    internal sealed class LiteralList
    {
        public LiteralList(IReadOnlyList<LiteralSite> sites, bool onlyStrings)
        {
            Sites = sites;
            OnlyStrings = onlyStrings;
        }

        public IReadOnlyList<LiteralSite> Sites { get; }

        /// <summary>False when the list also holds macros, numbers or other entries.</summary>
        public bool OnlyStrings { get; }
    }

    internal sealed class WiqlLiterals
    {
        public WiqlLiterals(IReadOnlyList<LiteralSite> sites, IReadOnlyList<LiteralList> lists, IReadOnlyCollection<string> namedWorkItemTypes, ISet<int> historicalStarts = null)
        {
            Sites = sites;
            Lists = lists;
            NamedWorkItemTypes = namedWorkItemTypes;
            HistoricalStarts = historicalStarts ?? new HashSet<int>();
        }

        /// <summary>The starts of the literals compared with <c>EVER</c> or <c>WAS EVER</c>: they can match a revision of any type.</summary>
        public ISet<int> HistoricalStarts { get; }

        /// <summary>The types to resolve a literal against: none, meaning every type, for a historical comparison.</summary>
        public IReadOnlyCollection<string> TypesFor(LiteralSite site) =>
            HistoricalStarts.Contains(site.Start) ? (IReadOnlyCollection<string>)new string[0] : NamedWorkItemTypes;

        public IReadOnlyList<LiteralSite> Sites { get; }
        public IReadOnlyList<LiteralList> Lists { get; }

        /// <summary>The work item types the query compares <c>System.WorkItemType</c> with.</summary>
        public IReadOnlyCollection<string> NamedWorkItemTypes { get; }
    }

    /// <summary>Splits WIQL into tokens and finds the string literals compared with a field.</summary>
    internal static class WiqlLiteralTokenizer
    {
        private const string WorkItemTypeField = "System.WorkItemType";

        private static readonly HashSet<string> Keywords = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        {
            "SELECT", "FROM", "WHERE", "AND", "OR", "NOT", "ORDER", "BY", "ASC", "DESC", "ASOF", "MODE",
            "IN", "UNDER", "EVER", "WAS", "CONTAINS", "WORDS", "GROUP", "IS", "EMPTY", "LIKE", "TOP"
        };

        public static bool TryTokenize(string wiql, out List<WiqlToken> tokens)
        {
            tokens = new List<WiqlToken>();
            var i = 0;
            while (i < wiql.Length)
            {
                var c = wiql[i];
                if (char.IsWhiteSpace(c))
                {
                    i++;
                }
                else if (c == '[')
                {
                    var close = wiql.IndexOf(']', i + 1);
                    if (close < 0) return false;
                    tokens.Add(new WiqlToken(WiqlTokenKind.Field, i, close - i + 1, wiql.Substring(i + 1, close - i - 1)));
                    i = close + 1;
                }
                else if (c == '\'' || c == '"')
                {
                    if (!TryReadQuoted(wiql, i, c, out var end, out var value)) return false;
                    // WIQL takes single or double quotes; a mapped value is written back single-quoted.
                    tokens.Add(new WiqlToken(WiqlTokenKind.String, i, end - i, value));
                    i = end;
                }
                else if (c == '@')
                {
                    var end = ReadWhile(wiql, i + 1, ch => char.IsLetterOrDigit(ch) || ch == '_');
                    tokens.Add(new WiqlToken(WiqlTokenKind.Macro, i, end - i, wiql.Substring(i, end - i)));
                    i = end;
                }
                else if (char.IsDigit(c))
                {
                    var end = ReadWhile(wiql, i, ch => char.IsLetterOrDigit(ch) || ch == '.' || ch == '-' || ch == ':');
                    tokens.Add(new WiqlToken(WiqlTokenKind.Number, i, end - i, wiql.Substring(i, end - i)));
                    i = end;
                }
                else if (char.IsLetter(c) || c == '_')
                {
                    var end = ReadWhile(wiql, i, ch => char.IsLetterOrDigit(ch) || ch == '_' || ch == '.');
                    tokens.Add(new WiqlToken(WiqlTokenKind.Word, i, end - i, wiql.Substring(i, end - i)));
                    i = end;
                }
                else if (c == '<' || c == '>' || c == '=' || c == '!')
                {
                    var end = ReadWhile(wiql, i, ch => ch == '<' || ch == '>' || ch == '=' || ch == '!');
                    tokens.Add(new WiqlToken(WiqlTokenKind.Operator, i, end - i, wiql.Substring(i, end - i)));
                    i = end;
                }
                else if (c == '(' || c == ')' || c == ',')
                {
                    tokens.Add(new WiqlToken(WiqlTokenKind.Punctuation, i, 1, c.ToString()));
                    i++;
                }
                else
                {
                    tokens.Add(new WiqlToken(WiqlTokenKind.Other, i, 1, c.ToString()));
                    i++;
                }
            }
            return true;
        }

        /// <summary>Finds every quoted literal compared with a field; false when the query cannot be read.</summary>
        public static bool TryFindLiterals(string wiql, out WiqlLiterals literals)
        {
            literals = null;
            if (!TryTokenize(wiql, out var tokens))
            {
                return false;
            }
            var sites = new List<LiteralSite>();
            var lists = new List<LiteralList>();
            var namedTypes = new List<string>();
            var historicalStarts = new HashSet<int>();

            for (var i = 0; i < tokens.Count; i++)
            {
                var token = tokens[i];
                var isField = token.Kind == WiqlTokenKind.Field || (token.Kind == WiqlTokenKind.Word && !Keywords.Contains(token.Value));
                if (!isField || !TryReadOperator(tokens, i + 1, out var kind, out var isList, out var operandIndex))
                {
                    continue;
                }
                var field = token.Value;
                if (isList)
                {
                    if (operandIndex >= tokens.Count || !tokens[operandIndex].Is(WiqlTokenKind.Punctuation, "(")) continue;
                    var listSites = new List<LiteralSite>();
                    var onlyStrings = true;
                    var j = operandIndex + 1;
                    // Only top-level entries are values: a quoted argument inside a macro, such as @TeamAreas('[P]\Team'),
                    // is left to the team-context rewrite.
                    var depth = 0;
                    for (; j < tokens.Count && !(depth == 0 && tokens[j].Is(WiqlTokenKind.Punctuation, ")")); j++)
                    {
                        if (tokens[j].Is(WiqlTokenKind.Punctuation, "("))
                        {
                            depth++;
                            onlyStrings = false;
                        }
                        else if (tokens[j].Is(WiqlTokenKind.Punctuation, ")"))
                        {
                            depth--;
                        }
                        else if (depth > 0)
                        {
                            continue;
                        }
                        else if (tokens[j].Kind == WiqlTokenKind.String)
                        {
                            listSites.Add(Site(field, kind, tokens[j]));
                        }
                        else if (!tokens[j].Is(WiqlTokenKind.Punctuation, ","))
                        {
                            onlyStrings = false;
                        }
                    }
                    sites.AddRange(listSites);
                    lists.Add(new LiteralList(listSites, onlyStrings));
                    AddNamedTypes(field, kind, IsCurrentType(tokens, i + 1), listSites, namedTypes);
                    i = j;
                }
                else if (operandIndex < tokens.Count && tokens[operandIndex].Kind == WiqlTokenKind.String)
                {
                    var site = Site(field, kind, tokens[operandIndex]);
                    sites.Add(site);
                    if (tokens[i + 1].Is(WiqlTokenKind.Word, "EVER") || tokens[i + 1].Is(WiqlTokenKind.Word, "WAS"))
                    {
                        historicalStarts.Add(site.Start);
                    }
                    AddNamedTypes(field, kind, IsCurrentType(tokens, i + 1), new[] { site }, namedTypes);
                    i = operandIndex;
                }
            }
            // A type comparison narrows every literal only when the query is a plain AND of conditions on one work item:
            // under OR, or in a link query (MODE) with separate Source and Target conditions, it does not.
            if (tokens.Any(t => t.Kind == WiqlTokenKind.Word && (string.Equals(t.Value, "OR", StringComparison.OrdinalIgnoreCase) || string.Equals(t.Value, "MODE", StringComparison.OrdinalIgnoreCase))))
            {
                namedTypes.Clear();
            }
            // A NOT before a field negates that one comparison (the server stores NOT UNDER as NOT [field] UNDER); a NOT
            // before a group negates every comparison inside that group, up to its closing parenthesis. A negated literal never
            // takes a map's default, and a negated type comparison narrows nothing.
            var negatedStarts = new HashSet<int>();
            for (var k = 0; k + 1 < tokens.Count; k++)
            {
                if (!tokens[k].Is(WiqlTokenKind.Word, "NOT")) continue;
                var after = tokens[k + 1];
                if (after.Is(WiqlTokenKind.Punctuation, "("))
                {
                    var close = int.MaxValue;
                    for (int m = k + 2, depth = 0; m < tokens.Count; m++)
                    {
                        if (tokens[m].Is(WiqlTokenKind.Punctuation, "(")) depth++;
                        else if (tokens[m].Is(WiqlTokenKind.Punctuation, ")") && depth-- == 0) { close = tokens[m].Start; break; }
                    }
                    var inGroup = sites.Where(s => s.Start > after.Start && s.Start < close).ToList();
                    negatedStarts.UnionWith(inGroup.Select(s => s.Start));
                    foreach (var s in inGroup.Where(s => string.Equals(s.Field, WorkItemTypeField, StringComparison.OrdinalIgnoreCase)))
                    {
                        namedTypes.RemoveAll(n => string.Equals(n, s.Value, StringComparison.OrdinalIgnoreCase));
                    }
                    continue;
                }
                if (after.Kind == WiqlTokenKind.Field || (after.Kind == WiqlTokenKind.Word && !Keywords.Contains(after.Value)))
                {
                    var end = tokens.Skip(k + 2).FirstOrDefault(t => t.Is(WiqlTokenKind.Word, "AND") || t.Is(WiqlTokenKind.Word, "OR") || t.Is(WiqlTokenKind.Word, "ORDER"));
                    var limit = end?.Start ?? int.MaxValue;
                    var hit = sites.Where(s => s.Start > after.Start && s.Start < limit).ToList();
                    negatedStarts.UnionWith(hit.Select(s => s.Start));
                    if (hit.Any(s => string.Equals(s.Field, WorkItemTypeField, StringComparison.OrdinalIgnoreCase)))
                    {
                        foreach (var s in hit) namedTypes.RemoveAll(n => string.Equals(n, s.Value, StringComparison.OrdinalIgnoreCase));
                    }
                }
            }
            if (negatedStarts.Count > 0)
            {
                var negated = sites.ToDictionary(s => s.Start, s => negatedStarts.Contains(s.Start) ? new LiteralSite(s.Field, LiteralComparisonKind.Negative, s.Start, s.Length, s.Value) : s);
                sites = sites.Select(s => negated[s.Start]).ToList();
                lists = lists.Select(l => new LiteralList(l.Sites.Select(s => negated[s.Start]).ToList(), l.OnlyStrings)).ToList();
            }
            literals = new WiqlLiterals(sites, lists, namedTypes.Distinct(StringComparer.OrdinalIgnoreCase).ToList(), historicalStarts);
            return true;
        }

        // Only = and IN name the current type; EVER and WAS EVER match an earlier type and narrow nothing.
        private static bool IsCurrentType(List<WiqlToken> tokens, int i) =>
            i < tokens.Count && (tokens[i].Is(WiqlTokenKind.Operator, "=") || tokens[i].Is(WiqlTokenKind.Word, "IN"));

        private static void AddNamedTypes(string field, LiteralComparisonKind kind, bool currentType, IEnumerable<LiteralSite> sites, List<string> namedTypes)
        {
            if (kind == LiteralComparisonKind.Positive && currentType &&string.Equals(field, WorkItemTypeField, StringComparison.OrdinalIgnoreCase))
            {
                namedTypes.AddRange(sites.Select(s => s.Value));
            }
        }

        private static LiteralSite Site(string field, LiteralComparisonKind kind, WiqlToken literal) =>
            new LiteralSite(field, kind, literal.Start, literal.Length, literal.Value);

        private static bool TryReadOperator(List<WiqlToken> tokens, int i, out LiteralComparisonKind kind, out bool isList, out int operandIndex)
        {
            kind = LiteralComparisonKind.Positive;
            isList = false;
            operandIndex = i + 1;
            if (i >= tokens.Count) return false;
            var t = tokens[i];
            var next = i + 1 < tokens.Count ? tokens[i + 1] : null;
            if (t.Is(WiqlTokenKind.Operator, "=")) return true;
            if (t.Is(WiqlTokenKind.Operator, "<>"))
            {
                kind = LiteralComparisonKind.Negative;
                return true;
            }
            if (t.Is(WiqlTokenKind.Word, "UNDER") || t.Is(WiqlTokenKind.Word, "EVER")) return true;
            if (t.Is(WiqlTokenKind.Word, "IN"))
            {
                isList = true;
                return true;
            }
            if (t.Is(WiqlTokenKind.Word, "WAS") && next != null && next.Is(WiqlTokenKind.Word, "EVER"))
            {
                operandIndex = i + 2;
                return true;
            }
            if (t.Is(WiqlTokenKind.Word, "NOT") && next != null && (next.Is(WiqlTokenKind.Word, "UNDER") || next.Is(WiqlTokenKind.Word, "IN")))
            {
                kind = LiteralComparisonKind.Negative;
                isList = next.Is(WiqlTokenKind.Word, "IN");
                operandIndex = i + 2;
                return true;
            }
            return false;
        }

        private static bool TryReadQuoted(string text, int start, char quote, out int end, out string value)
        {
            var sb = new StringBuilder();
            var i = start + 1;
            while (i < text.Length)
            {
                if (text[i] == quote)
                {
                    if (i + 1 < text.Length && text[i + 1] == quote)
                    {
                        sb.Append(quote);
                        i += 2;
                        continue;
                    }
                    end = i + 1;
                    value = sb.ToString();
                    return true;
                }
                sb.Append(text[i]);
                i++;
            }
            end = text.Length;
            value = null;
            return false;
        }

        private static int ReadWhile(string text, int i, Func<char, bool> predicate)
        {
            while (i < text.Length && predicate(text[i])) i++;
            return i;
        }

        public static string Quote(string value) => "'" + value.Replace("'", "''") + "'";
    }
}
