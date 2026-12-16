using System.Linq;
using Microsoft.VisualStudio.TestTools.UnitTesting;
using MigrationTools.Processors.Infrastructure;

namespace MigrationTools.Processors.Tests
{
    [TestClass()]
    public class WiqlLiteralTokenizerTests
    {
        private static WiqlLiterals Find(string wiql)
        {
            Assert.IsTrue(WiqlLiteralTokenizer.TryFindLiterals(wiql, out var literals));
            return literals;
        }

        [DataTestMethod, TestCategory("L0")]
        [DataRow("[System.State] = 'Doing'", false)]
        [DataRow("[System.State] <> 'Doing'", true)]
        [DataRow("[System.AreaPath] UNDER 'Doing'", false)]
        [DataRow("[System.AreaPath] NOT UNDER 'Doing'", true)]
        [DataRow("[System.State] EVER 'Doing'", false)]
        [DataRow("[System.State] WAS EVER 'Doing'", false)]
        [DataRow("System.State = 'Doing'", false)]
        [DataRow("system.state was ever 'Doing'", false)]
        [DataRow("System.AreaPath not under 'Doing'", true)]
        [DataRow("[Source].[System.State] = 'Doing'", false)]
        public void SingleLiteral_IsFoundWithItsKindAndSpan(string clause, bool negative)
        {
            var wiql = "SELECT [System.Id] FROM WorkItems WHERE " + clause;
            var site = Find(wiql).Sites.Single();
            Assert.AreEqual(negative ? LiteralComparisonKind.Negative : LiteralComparisonKind.Positive, site.Kind);
            Assert.AreEqual("Doing", site.Value);
            Assert.AreEqual("'Doing'", wiql.Substring(site.Start, site.Length));
            StringAssert.Matches(site.Field, new System.Text.RegularExpressions.Regex(@"^(?i)System\.(State|AreaPath)$"));
        }

        [DataTestMethod, TestCategory("L0")]
        [DataRow("[System.State] IN ('A', 'B')", false)]
        [DataRow("[System.State] NOT IN ('A','B')", true)]
        [DataRow("system.state in ( 'A' , 'B' )", false)]
        public void List_EachEntryIsASite(string clause, bool negative)
        {
            var literals = Find("WHERE " + clause);
            CollectionAssert.AreEqual(new[] { "A", "B" }, literals.Sites.Select(s => s.Value).ToArray());
            Assert.IsTrue(literals.Sites.All(s => s.Kind == (negative ? LiteralComparisonKind.Negative : LiteralComparisonKind.Positive)));
            Assert.AreEqual(1, literals.Lists.Count);
            Assert.IsTrue(literals.Lists[0].OnlyStrings);
        }

        [TestMethod, TestCategory("L0")]
        public void EscapedQuote_IsUnescapedInValueAndKeptInSpan()
        {
            var wiql = "WHERE [System.Title] = 'O''Brien'";
            var site = Find(wiql).Sites.Single();
            Assert.AreEqual("O'Brien", site.Value);
            Assert.AreEqual("'O''Brien'", wiql.Substring(site.Start, site.Length));
        }

        [TestMethod, TestCategory("L0")]
        public void CommaAndParenthesisInsideAString_AreStringContent()
        {
            var literals = Find("WHERE [System.State] IN ('a, b', 'c) d') AND [System.Title] = 'x'");
            CollectionAssert.AreEqual(new[] { "a, b", "c) d", "x" }, literals.Sites.Select(s => s.Value).ToArray());
        }

        [TestMethod, TestCategory("L0")]
        public void OrderByAsofModeMacrosFieldReferencesNumbersAndDates_AreNotSites()
        {
            var wiql = "SELECT [System.Id] FROM WorkItemLinks WHERE [System.AssignedTo] = @Me AND [System.ChangedDate] > @Today - 1 "
                + "AND [System.Title] = [System.Description] AND [System.Priority] = 2 AND [System.IterationPath] = @CurrentIteration('[Src]\\Team') "
                + "AND [System.AreaPath] IN @TeamAreas('[Src]\\Team') ORDER BY [System.Id] ASOF '2024-01-01' MODE (Recursive)";
            Assert.AreEqual(0, Find(wiql).Sites.Count);
        }

        [TestMethod, TestCategory("L0")]
        public void ListWithAMacro_IsNotOnlyStrings()
        {
            var literals = Find("WHERE [System.AssignedTo] IN ('a', @Me)");
            Assert.AreEqual(1, literals.Sites.Count);
            Assert.IsFalse(literals.Lists[0].OnlyStrings);
        }

        [TestMethod, TestCategory("L0")]
        public void MacroArgumentInsideAList_IsNotASite()
        {
            var literals = Find("WHERE [System.AreaPath] IN (@TeamAreas('[Src]\\Team'), 'Src\\Other') AND [System.Title] = 'x'");
            CollectionAssert.AreEqual(new[] { "Src\\Other", "x" }, literals.Sites.Select(s => s.Value).ToArray());
            Assert.IsFalse(literals.Lists[0].OnlyStrings);
        }

        [TestMethod, TestCategory("L0")]
        public void NamedWorkItemTypes_AreCollectedFromPositiveComparisons()
        {
            var literals = Find("WHERE [System.WorkItemType] IN ('Bug', 'Task') AND [System.WorkItemType] <> 'Epic'");
            CollectionAssert.AreEquivalent(new[] { "Bug", "Task" }, literals.NamedWorkItemTypes.ToArray());
        }

        [DataTestMethod, TestCategory("L0")]
        [DataRow("WHERE [System.Title] = 'unterminated")]
        [DataRow("WHERE [System.Title = 'x'")]
        public void UnreadableQuery_ReportsFailure(string wiql)
        {
            Assert.IsFalse(WiqlLiteralTokenizer.TryFindLiterals(wiql, out _));
        }
    }
}
