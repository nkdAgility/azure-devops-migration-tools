using System.Collections.Generic;
using System.Linq;
using Microsoft.VisualStudio.TestTools.UnitTesting;
using Microsoft.Extensions.Logging;
using MigrationTools.Processors.Infrastructure;
using MigrationTools.Tests.Tools;
using MigrationTools.Tools;

namespace MigrationTools.Processors.Tests
{
    [TestClass()]
    public class SharedQueryWiqlRewriterTests
    {
        [TestMethod(), TestCategory("L0")]
        public void Rewrite_CurrentIterationTeamContext_PointsAtTargetProject()
        {
            var wiql = @"select [System.Id] from WorkItems where [System.IterationPath] = @CurrentIteration('[Src]\Team B') + 1";
            var result = SharedQueryWiqlRewriter.Rewrite(wiql, "Src", "Tgt", false, null);
            Assert.AreEqual(@"select [System.Id] from WorkItems where [System.IterationPath] = @CurrentIteration('[Tgt]\Team B') + 1", result);
        }

        [TestMethod(), TestCategory("L0")]
        public void Rewrite_IgnoresProjectCasing()
        {
            var wiql = @"[System.AreaPath] under 'src\Area' and [System.IterationPath] = @currentiteration('[SRC]\Team')";
            Assert.AreEqual(@"[System.AreaPath] under 'Tgt\Area' and [System.IterationPath] = @currentiteration('[Tgt]\Team')", SharedQueryWiqlRewriter.Rewrite(wiql, "Src", "Tgt", false, null));
        }

        [TestMethod(), TestCategory("L0")]
        public void Rewrite_LeavesBracketedLiteralsOutsideTeamMacrosAlone()
        {
            var wiql = @"[System.Title] = '[Src]\Team B' and [System.AreaPath] in @TeamAreas('[Src]\Team B')";
            Assert.AreEqual(@"[System.Title] = '[Src]\Team B' and [System.AreaPath] in @TeamAreas('[Tgt]\Team B')", SharedQueryWiqlRewriter.Rewrite(wiql, "Src", "Tgt", false, null));
        }

        [TestMethod(), TestCategory("L0")]
        public void Rewrite_DropsSourceTeamId()
        {
            var wiql = @"= @CurrentIteration('[Src]\Team B <id:daa8efa0-213c-47f3-be65-0fcd439af9ef>')";
            Assert.AreEqual(@"= @CurrentIteration('[Tgt]\Team B')", SharedQueryWiqlRewriter.Rewrite(wiql, "Src", "Tgt", false, null));
        }

        [TestMethod(), TestCategory("L0")]
        public void ReplaceTeam_SwapsTeamInTargetProject()
        {
            var wiql = @"= @CurrentIteration('[Tgt]\Src Team') + 1";
            Assert.AreEqual(@"= @CurrentIteration('[Tgt]\Tgt Team') + 1", SharedQueryWiqlRewriter.ReplaceTeam(wiql, "Tgt", "Src Team", "Tgt Team"));
        }

        [TestMethod(), TestCategory("L0")]
        public void Rewrite_AreaPath_PointsAtTargetProject()
        {
            var wiql = @"select [System.Id] from WorkItems where [System.AreaPath] under 'Src\Area'";
            Assert.AreEqual(@"select [System.Id] from WorkItems where [System.AreaPath] under 'Tgt\Area'", SharedQueryWiqlRewriter.Rewrite(wiql, "Src", "Tgt", false, null));
        }

        [TestMethod(), TestCategory("L0")]
        public void Rewrite_PrefixProjectToNodes_LeavesTeamNameAlone()
        {
            var wiql = @"where [System.AreaPath] under 'Src\Area' and [System.IterationPath] = @CurrentIteration('[Src]\Team')";
            var result = SharedQueryWiqlRewriter.Rewrite(wiql, "Src", "Tgt", true, null);
            Assert.AreEqual(@"where [System.AreaPath] under 'Tgt\Src\Area' and [System.IterationPath] = @CurrentIteration('[Tgt]\Team')", result);
        }

        [TestMethod(), TestCategory("L0")]
        public void Rewrite_AppliesFieldMappings()
        {
            var result = SharedQueryWiqlRewriter.Rewrite("select [Custom.Old] from WorkItems", "Src", "Tgt", false, new Dictionary<string, string> { { "Custom.Old", "Custom.New" } });
            Assert.AreEqual("select [Custom.New] from WorkItems", result);
        }

        [TestMethod(), TestCategory("L0")]
        public void GetReferencedTeams_ReturnsDistinctTeamsForProject()
        {
            var wiql = @"@CurrentIteration('[Tgt]\Team B') and @CurrentIteration('[Tgt]\Team B') - 1 and @TeamAreas('[Other]\X')";
            CollectionAssert.AreEqual(new[] { "Team B" }, SharedQueryWiqlRewriter.GetReferencedTeams(wiql, "Tgt").ToArray());
        }
    }

    [TestClass()]
    public class SharedQueryWiqlRewriterMappingTests
    {
        private const string Src = HistoricalPathTestSupport.Source;
        private const string Tgt = HistoricalPathTestSupport.Target;

        private sealed class UnchangedResolver : IQueryLiteralResolver
        {
            public LiteralResolution Resolve(LiteralSite site, IReadOnlyCollection<string> namedWorkItemTypes) => LiteralResolution.Unchanged(site.Value);
        }

        private static TfsNodeStructureTool PathTool(RemovedPathsHandling removed = RemovedPathsHandling.PlaceUnderHistorical) =>
            HistoricalPathTestSupport.Tool(HistoricalPathTestSupport.TargetWith(), o =>
            {
                o.RemovedPaths = removed;
                o.Areas.Mappings.Add(new NodeMapping { Match = @"^SrcProj\\Team A", Replacement = @"TgtProj\Squad A" });
                o.Iterations.Mappings.Add(new NodeMapping { Match = @"^SrcProj\\Sprint 1", Replacement = @"TgtProj\Iteration 1" });
            },
            sourceAreas: new[] { Src, @"SrcProj\Team A", @"SrcProj\Team B" },
            sourceIterations: new[] { Src, @"SrcProj\Sprint 1" });

        private static QueryLiteralResolver PathResolver(RemovedPathsHandling removed = RemovedPathsHandling.PlaceUnderHistorical) =>
            new QueryLiteralResolver(PathTool(removed), null, null);

        private static FieldValueMapOptions StateMap(string defaultValue = null, string targetField = "System.State", params string[] pairs)
        {
            var mapping = new Dictionary<string, string>();
            for (var i = 0; i < pairs.Length; i += 2) mapping[pairs[i]] = pairs[i + 1];
            return new FieldValueMapOptions { sourceField = "System.State", targetField = targetField, defaultValue = defaultValue, valueMapping = mapping };
        }

        private static QueryLiteralResolver ValueResolver(params (string, FieldValueMapOptions)[] maps) => new QueryLiteralResolver(null, maps, null);

        private static QueryRewriteResult Run(string wiql, IQueryLiteralResolver resolver, bool prefix = false, string source = Src, string target = Tgt) =>
            SharedQueryWiqlRewriter.Rewrite(wiql, source, target, prefix, null, resolver);

        [DataTestMethod, TestCategory("L0")]
        [DataRow("[System.AreaPath] = '{0}'")]
        [DataRow("[System.AreaPath] <> '{0}'")]
        [DataRow("[System.AreaPath] UNDER '{0}'")]
        [DataRow("[System.AreaPath] NOT UNDER '{0}'")]
        [DataRow("[System.AreaPath] IN ('{0}')")]
        [DataRow("[System.AreaPath] NOT IN ('{0}')")]
        [DataRow("[System.AreaPath] EVER '{0}'")]
        [DataRow("[System.AreaPath] WAS EVER '{0}'")]
        [DataRow("System.AreaPath under '{0}'")]
        [DataRow("system.areapath not in ('{0}')")]
        public void AreaPath_EveryForm_FollowsTheMapping(string clause)
        {
            var result = Run("WHERE " + string.Format(clause, @"SrcProj\Team A"), PathResolver());
            Assert.AreEqual("WHERE " + string.Format(clause, @"TgtProj\Squad A"), result.Text);
            Assert.AreEqual(0, result.KeptUnresolved);
        }

        [DataTestMethod, TestCategory("L0")]
        [DataRow("[System.IterationPath] = '{0}'")]
        [DataRow("[System.IterationPath] <> '{0}'")]
        [DataRow("[System.IterationPath] UNDER '{0}'")]
        [DataRow("[System.IterationPath] NOT UNDER '{0}'")]
        [DataRow("[System.IterationPath] IN ('{0}')")]
        [DataRow("[System.IterationPath] NOT IN ('{0}')")]
        [DataRow("[System.IterationPath] EVER '{0}'")]
        [DataRow("System.IterationPath WAS EVER '{0}'")]
        public void IterationPath_EveryForm_FollowsTheMapping(string clause)
        {
            var result = Run("WHERE " + string.Format(clause, @"SrcProj\Sprint 1"), PathResolver());
            Assert.AreEqual("WHERE " + string.Format(clause, @"TgtProj\Iteration 1"), result.Text);
        }

        [TestMethod, TestCategory("L0")]
        public void InList_OnlySomeEntriesMapped()
        {
            var result = Run(@"WHERE [System.AreaPath] IN ('SrcProj\Team A', 'SrcProj\Team B')", PathResolver());
            Assert.AreEqual(@"WHERE [System.AreaPath] IN ('TgtProj\Squad A', 'TgtProj\Team B')", result.Text);
        }

        [TestMethod, TestCategory("L0")]
        public void PathGoneFromSource_UsesHistoricalPathAndWarns()
        {
            var result = Run(@"WHERE [System.AreaPath] = 'SrcProj\Gone'", PathResolver());
            Assert.AreEqual(@"WHERE [System.AreaPath] = 'TgtProj\Historical\Gone'", result.Text);
            Assert.AreEqual(0, result.KeptUnresolved);
            var warning = result.Messages.Single(m => m.Level == LogLevel.Warning).Text;
            StringAssert.Contains(warning, @"SrcProj\Gone");
            StringAssert.Contains(warning, @"TgtProj\Historical\Gone");
        }

        [TestMethod, TestCategory("L0")]
        public void UnresolvablePath_IsKeptWarnedAndCounted()
        {
            var result = Run(@"WHERE [System.AreaPath] = 'Elsewhere\X'", PathResolver(RemovedPathsHandling.StopRun));
            Assert.AreEqual(@"WHERE [System.AreaPath] = 'Elsewhere\X'", result.Text);
            Assert.AreEqual(1, result.KeptUnresolved);
            StringAssert.Contains(result.Messages.Single(m => m.Level == LogLevel.Warning).Text, @"Elsewhere\X");
        }

        [TestMethod, TestCategory("L0")]
        public void MappingThatDoesNotMatch_FallsBackToProjectRename()
        {
            var result = Run(@"WHERE [System.AreaPath] UNDER 'SrcProj\Team B'", PathResolver());
            Assert.AreEqual(@"WHERE [System.AreaPath] UNDER 'TgtProj\Team B'", result.Text);
        }

        [TestMethod, TestCategory("L0")]
        public void PrefixProjectToNodes_DifferentNames_AddsProjectOnce()
        {
            var result = Run(@"WHERE [System.AreaPath] UNDER 'SrcProj\Team B' AND [System.IterationPath] = 'SrcProj\Sprint 1'", PathResolver(), prefix: true);
            Assert.AreEqual(@"WHERE [System.AreaPath] UNDER 'TgtProj\SrcProj\Team B' AND [System.IterationPath] = 'TgtProj\SrcProj\Iteration 1'", result.Text);
        }

        private sealed class FixedResolver : IQueryLiteralResolver
        {
            private readonly string _value;
            public FixedResolver(string value) => _value = value;
            public LiteralResolution Resolve(LiteralSite site, IReadOnlyCollection<string> namedWorkItemTypes) => new LiteralResolution(_value, LiteralOutcome.Mapped);
        }

        [TestMethod, TestCategory("L0")]
        public void PrefixProjectToNodes_MappedToThePrefixedRoot_IsNotPrefixedAgain()
        {
            var result = Run(@"WHERE [System.AreaPath] UNDER 'SrcProj'", new FixedResolver(@"TgtProj\SrcProj"), prefix: true);
            Assert.AreEqual(@"WHERE [System.AreaPath] UNDER 'TgtProj\SrcProj'", result.Text);
        }

        [TestMethod, TestCategory("L0")]
        public void PrefixProjectToNodes_EqualNames_MatchesTheOldOutput()
        {
            var wiql = @"WHERE [System.AreaPath] UNDER 'P\Area'";
            Assert.AreEqual(SharedQueryWiqlRewriter.Rewrite(wiql, "P", "P", true, null), Run(wiql, new UnchangedResolver(), true, "P", "P").Text);
        }

        [DataTestMethod, TestCategory("L0")]
        [DataRow(@"select [System.Id] from WorkItems where [System.AreaPath] under 'Src\Area' and [System.State] in ('A','A') and [System.IterationPath] = @CurrentIteration('[Src]\Team <id:x>') + 1 order by [Custom.Old]", true)]
        [DataRow(@"where [System.Title] = 'O''Brien' and [System.AreaPath] = 'src\x'", false)]
        [DataRow(@"where [System.Title] = 'unterminated", false)]
        public void NoMappings_OutputIsByteIdenticalToTheOldSignature(string wiql, bool prefix)
        {
            var fields = new Dictionary<string, string> { { "Custom.Old", "Custom.New" } };
            var expected = SharedQueryWiqlRewriter.Rewrite(wiql, "Src", "Tgt", prefix, fields);
            Assert.AreEqual(expected, SharedQueryWiqlRewriter.Rewrite(wiql, "Src", "Tgt", prefix, fields, null).Text);
            Assert.AreEqual(expected, SharedQueryWiqlRewriter.Rewrite(wiql, "Src", "Tgt", prefix, fields, new UnchangedResolver()).Text);
            Assert.AreEqual(expected, SharedQueryWiqlRewriter.Rewrite(wiql, "Src", "Tgt", prefix, fields, ValueResolver()).Text);
        }

        [TestMethod, TestCategory("L0")]
        public void UnreadableQuery_IsRewrittenAsBeforeAndCounted()
        {
            var result = Run("where [System.State] = 'Doing", ValueResolver(("*", StateMap(null, "System.State", "Doing", "Active"))));
            Assert.AreEqual("where [System.State] = 'Doing", result.Text);
            Assert.AreEqual(1, result.KeptUnresolved);
            Assert.AreEqual(LogLevel.Warning, result.Messages.Single().Level);
        }

        [DataTestMethod, TestCategory("L0")]
        [DataRow("[System.State] = {0}")]
        [DataRow("[System.State] <> {0}")]
        [DataRow("[System.State] IN ({0})")]
        [DataRow("[System.State] NOT IN ({0})")]
        [DataRow("[System.State] EVER {0}")]
        [DataRow("[System.State] WAS EVER {0}")]
        [DataRow("system.state = {0}")]
        [DataRow("[Microsoft.VSTS.Common.Severity] = {0}")]
        [DataRow("[Microsoft.VSTS.Common.Severity] NOT IN ({0})")]
        public void ValueMap_EveryForm_MapsTheLiteral(string clause)
        {
            var severity = new FieldValueMapOptions { sourceField = "Microsoft.VSTS.Common.Severity", targetField = "Microsoft.VSTS.Common.Severity", valueMapping = new Dictionary<string, string> { { "Doing", "Active" } } };
            var result = Run("WHERE " + string.Format(clause, "'Doing'"), ValueResolver(("*", StateMap(null, "System.State", "Doing", "Active")), ("*", severity)));
            Assert.AreEqual("WHERE " + string.Format(clause, "'Active'"), result.Text);
            Assert.AreEqual(0, result.KeptUnresolved);
        }

        [TestMethod, TestCategory("L0")]
        public void PerTypeMapsThatAgree_Apply()
        {
            var result = Run("WHERE [System.WorkItemType] IN ('Bug', 'Task') AND [System.State] = 'Doing'", ValueResolver(("Bug", StateMap(null, "System.State", "Doing", "Active")), ("Task", StateMap(null, "System.State", "Doing", "Active"))));
            Assert.AreEqual("WHERE [System.WorkItemType] IN ('Bug', 'Task') AND [System.State] = 'Active'", result.Text);
        }

        [TestMethod, TestCategory("L0")]
        public void PerTypeMapsOnly_NoTypeNamed_OtherTypesKeepTheValue_KeepWarnAndCount()
        {
            var result = Run("WHERE [System.State] = 'Doing'", ValueResolver(("Bug", StateMap(null, "System.State", "Doing", "Active")), ("Task", StateMap(null, "System.State", "Doing", "Active"))));
            Assert.AreEqual("WHERE [System.State] = 'Doing'", result.Text);
            Assert.AreEqual(1, result.KeptUnresolved);
        }

        [TestMethod, TestCategory("L0")]
        public void NamedTypeWhoseMapDoesNotMatch_KeepsTheValue_SoTheMapsConflict()
        {
            var result = Run("WHERE [System.WorkItemType] IN ('Bug', 'Task') AND [System.State] = 'Doing'", ValueResolver(("Bug", StateMap(null, "System.State", "Doing", "Active")), ("Task", StateMap(null, "System.State", "Closed", "Done"))));
            Assert.AreEqual("WHERE [System.WorkItemType] IN ('Bug', 'Task') AND [System.State] = 'Doing'", result.Text);
            Assert.AreEqual(1, result.KeptUnresolved);
            StringAssert.Contains(result.Messages.Single().Text, "conflict");
        }

        [DataTestMethod, TestCategory("L0")]
        [DataRow("WHERE [System.WorkItemType] = 'Bug' OR [System.State] = 'Doing'")]
        [DataRow("FROM WorkItemLinks WHERE [Source].[System.WorkItemType] = 'Bug' AND [Target].[System.State] = 'Doing' MODE (MustContain)")]
        public void TypeComparisonThatDoesNotLimitTheLiteral_DoesNotNarrowTheMaps(string wiql)
        {
            var result = Run(wiql, ValueResolver(("Bug", StateMap(null, "System.State", "Doing", "Active")), ("Task", StateMap(null, "System.State", "Doing", "In Progress"))));
            Assert.AreEqual(wiql, result.Text);
            Assert.AreEqual(1, result.KeptUnresolved);
        }

        [TestMethod, TestCategory("L0")]
        public void EachMapLooksUpTheSourceValue_LastWriteWins()
        {
            var result = Run("WHERE [System.WorkItemType] = 'Task' AND [System.State] = 'Doing'", ValueResolver(("*", StateMap(null, "System.State", "Doing", "Active")), ("Task", StateMap(null, "System.State", "Doing", "In Progress"))));
            Assert.AreEqual("WHERE [System.WorkItemType] = 'Task' AND [System.State] = 'In Progress'", result.Text);
        }

        [TestMethod, TestCategory("L0")]
        public void TypeMapConfiguredBeforeAllTypesMap_StillAppliedAfterIt()
        {
            var result = Run("WHERE [System.WorkItemType] = 'Task' AND [System.State] = 'Doing'", ValueResolver(("Task", StateMap(null, "System.State", "Doing", "In Progress")), ("*", StateMap(null, "System.State", "Doing", "Active"))));
            Assert.AreEqual("WHERE [System.WorkItemType] = 'Task' AND [System.State] = 'In Progress'", result.Text);
        }

        [TestMethod, TestCategory("L0")]
        public void NegativeComparison_LaterDefaultSupersedesAnEarlierMapping_KeepWarnAndCount()
        {
            var taskMap = new FieldValueMapOptions { sourceField = "System.State", targetField = "System.State", defaultValue = "New", valueMapping = new Dictionary<string, string> { { "Closed", "Done" } } };
            var result = Run("WHERE [System.WorkItemType] = 'Task' AND [System.State] <> 'Doing'", ValueResolver(("*", StateMap(null, "System.State", "Doing", "Active")), ("Task", taskMap)));
            Assert.AreEqual("WHERE [System.WorkItemType] = 'Task' AND [System.State] <> 'Doing'", result.Text);
            Assert.AreEqual(1, result.KeptUnresolved);
        }

        [DataTestMethod, TestCategory("L0")]
        [DataRow("WHERE NOT [System.State] IN ('Doing')")]
        [DataRow("WHERE NOT ([System.State] = 'Doing')")]
        public void PrefixNot_DefaultIsNotUsed_KeepWarnAndCount(string wiql)
        {
            var map = new FieldValueMapOptions { sourceField = "System.State", targetField = "System.State", defaultValue = "New", valueMapping = new Dictionary<string, string> { { "Closed", "Done" } } };
            var result = Run(wiql, ValueResolver(("*", map)));
            Assert.AreEqual(wiql, result.Text);
            Assert.AreEqual(1, result.KeptUnresolved);
        }

        [TestMethod, TestCategory("L0")]
        public void PrefixNotOnAnotherField_LeavesThisComparisonPositive()
        {
            var map = new FieldValueMapOptions { sourceField = "System.State", targetField = "System.State", defaultValue = "New", valueMapping = new Dictionary<string, string> { { "Closed", "Done" } } };
            var result = Run("WHERE [System.State] = 'Doing' AND NOT [System.Title] CONTAINS 'x'", ValueResolver(("*", map)));
            Assert.AreEqual("WHERE [System.State] = 'New' AND NOT [System.Title] CONTAINS 'x'", result.Text);
        }

        [TestMethod, TestCategory("L0")]
        public void NegatedGroup_LeavesTheComparisonAfterItPositive()
        {
            var map = new FieldValueMapOptions { sourceField = "System.State", targetField = "System.State", defaultValue = "New", valueMapping = new Dictionary<string, string> { { "Closed", "Done" } } };
            var result = Run("WHERE NOT ([System.Title] = 'x') AND [System.State] = 'Doing'", ValueResolver(("*", map)));
            Assert.AreEqual("WHERE NOT ([System.Title] = 'x') AND [System.State] = 'New'", result.Text);
            Assert.AreEqual(0, result.KeptUnresolved);
        }

        [DataTestMethod, TestCategory("L0")]
        [DataRow("WHERE [System.WorkItemType] = 'Bug' AND [System.State] WAS EVER 'Doing'")]
        [DataRow("WHERE [System.WorkItemType] = 'Bug' AND [System.State] EVER 'Doing'")]
        public void HistoricalValue_IsNotNarrowedToTheCurrentType(string wiql)
        {
            var result = Run(wiql, ValueResolver(("Bug", StateMap(null, "System.State", "Doing", "Active")), ("Task", StateMap(null, "System.State", "Doing", "In Progress"))));
            Assert.AreEqual(wiql, result.Text);
            Assert.AreEqual(1, result.KeptUnresolved);
        }

        [DataTestMethod, TestCategory("L0")]
        [DataRow("WHERE [System.WorkItemType] WAS EVER 'Bug' AND [System.State] = 'Doing'")]
        [DataRow("WHERE [System.WorkItemType] EVER 'Bug' AND [System.State] = 'Doing'")]
        [DataRow("WHERE NOT [System.WorkItemType] = 'Bug' AND [System.State] = 'Doing'")]
        public void HistoricalOrNegatedTypeComparison_DoesNotNarrowTheMaps(string wiql)
        {
            var result = Run(wiql, ValueResolver(("Bug", StateMap(null, "System.State", "Doing", "Active")), ("Task", StateMap(null, "System.State", "Doing", "In Progress"))));
            Assert.AreEqual(wiql, result.Text);
            Assert.AreEqual(1, result.KeptUnresolved);
        }

        [TestMethod, TestCategory("L0")]
        public void DoubleQuotedValue_IsMapped()
        {
            var result = Run("WHERE [System.State] = \"Doing\"", ValueResolver(("*", StateMap(null, "System.State", "Doing", "Active"))));
            Assert.AreEqual("WHERE [System.State] = 'Active'", result.Text);
        }

        [TestMethod, TestCategory("L0")]
        public void AllTypesMapThenTypeMap_AppliedInOrder()
        {
            var result = Run("WHERE [System.State] = 'Resolved'", ValueResolver(("*", StateMap(null, "System.State", "Resolved", "Active")), ("User Story", StateMap(null, "System.State", "Closed", "Removed"))));
            Assert.AreEqual("WHERE [System.State] = 'Active'", result.Text);
            Assert.AreEqual(0, result.KeptUnresolved);
        }

        [TestMethod, TestCategory("L0")]
        public void PerTypeMapsThatDisagree_NoTypeNamed_KeepWarnAndCount()
        {
            var result = Run("WHERE [System.State] = 'Doing'", ValueResolver(("Bug", StateMap(null, "System.State", "Doing", "Active")), ("Task", StateMap(null, "System.State", "Doing", "In Progress"))));
            Assert.AreEqual("WHERE [System.State] = 'Doing'", result.Text);
            Assert.AreEqual(1, result.KeptUnresolved);
            StringAssert.Contains(result.Messages.Single().Text, "conflict");
        }

        [TestMethod, TestCategory("L0")]
        public void QueryNamingAType_UsesThatTypesMap()
        {
            var result = Run("WHERE [System.WorkItemType] = 'Task' AND [System.State] = 'Doing'", ValueResolver(("Bug", StateMap(null, "System.State", "Doing", "Active")), ("Task", StateMap(null, "System.State", "Doing", "In Progress"))));
            Assert.AreEqual("WHERE [System.WorkItemType] = 'Task' AND [System.State] = 'In Progress'", result.Text);
            Assert.AreEqual(0, result.KeptUnresolved);
        }

        [TestMethod, TestCategory("L0")]
        public void NoEntryAndNoDefault_UnchangedWithoutWarning()
        {
            var result = Run("WHERE [System.State] = 'Done'", ValueResolver(("*", StateMap(null, "System.State", "Doing", "Active"))));
            Assert.AreEqual("WHERE [System.State] = 'Done'", result.Text);
            Assert.AreEqual(0, result.Messages.Count);
        }

        [DataTestMethod, TestCategory("L0")]
        [DataRow("[System.State] = {0}")]
        [DataRow("[System.State] IN ({0})")]
        [DataRow("[System.State] EVER {0}")]
        [DataRow("[System.State] WAS EVER {0}")]
        public void Default_AppliesToPositiveForms(string clause)
        {
            var result = Run("WHERE " + string.Format(clause, "'Done'"), ValueResolver(("*", StateMap("New", "System.State", "Doing", "Active"))));
            Assert.AreEqual("WHERE " + string.Format(clause, "'New'"), result.Text);
            Assert.AreEqual(0, result.KeptUnresolved);
            Assert.AreEqual(LogLevel.Information, result.Messages.Single().Level);
        }

        [DataTestMethod, TestCategory("L0")]
        [DataRow("[System.State] <> {0}")]
        [DataRow("[System.State] NOT IN ({0})")]
        [DataRow("[System.State] NOT UNDER {0}")]
        public void Default_NeverAppliesToNegativeForms(string clause)
        {
            var result = Run("WHERE " + string.Format(clause, "'Done'"), ValueResolver(("*", StateMap("New", "System.State", "Doing", "Active"))));
            Assert.AreEqual("WHERE " + string.Format(clause, "'Done'"), result.Text);
            Assert.AreEqual(1, result.KeptUnresolved);
            Assert.AreEqual(LogLevel.Warning, result.Messages.Single().Level);
        }

        [DataTestMethod, TestCategory("L0")]
        [DataRow("IN")]
        [DataRow("NOT IN")]
        public void InList_ValuesMappingToOne_AppearOnceInFirstPosition(string op)
        {
            var resolver = ValueResolver(("*", StateMap(null, "System.State", "Doing", "Active", "Ready", "Active")));
            var result = Run($"WHERE [System.State] {op} ('Doing', 'Closed', 'Active', 'Ready') ORDER BY [System.Id]", resolver);
            Assert.AreEqual($"WHERE [System.State] {op} ('Active', 'Closed') ORDER BY [System.Id]", result.Text);
        }

        [TestMethod, TestCategory("L0")]
        public void MacrosFieldReferencesAndUnquotedLiterals_AreUnchanged()
        {
            var wiql = "WHERE [System.State] = @Me AND [System.State] = [System.Reason] AND [System.State] = 5 AND [System.ChangedDate] > @Today";
            Assert.AreEqual(wiql, Run(wiql, ValueResolver(("*", StateMap("New", "System.State", "Doing", "Active")))).Text);
        }

        [TestMethod, TestCategory("L0")]
        public void ValueLookup_IsCaseSensitive()
        {
            var result = Run("WHERE [SYSTEM.STATE] = 'doing'", ValueResolver(("*", StateMap(null, "System.State", "Doing", "Active"))));
            Assert.AreEqual("WHERE [SYSTEM.STATE] = 'doing'", result.Text);
        }

        [TestMethod, TestCategory("L0")]
        public void DifferentTargetField_MapsOnlyTheLiteral()
        {
            var result = Run("WHERE [System.State] = 'Doing'", ValueResolver(("*", StateMap(null, "Custom.State", "Doing", "Active"))));
            Assert.AreEqual("WHERE [System.State] = 'Active'", result.Text);
        }

        [TestMethod, TestCategory("L0")]
        public void MappedValueWithAQuote_IsEscaped()
        {
            var result = Run("WHERE [System.State] = 'Doing'", ValueResolver(("*", StateMap(null, "System.State", "Doing", "Can't start"))));
            Assert.AreEqual("WHERE [System.State] = 'Can''t start'", result.Text);
        }
    }
}