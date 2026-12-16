using Microsoft.VisualStudio.TestTools.UnitTesting;
using MigrationTools.Tools;
using static MigrationTools.Tests.Tools.HistoricalPathTestSupport;

namespace MigrationTools.Tests.Tools
{
    /// <summary>#3509: where a revision's area or iteration path lands. It depends on the mappings, the options and the source tree only.</summary>
    [TestClass, TestCategory("L0")]
    public class TfsNodeStructureHistoricalPathTests
    {
        private static TfsNodeStructureTool ToolWith(System.Action<TfsNodeStructureToolOptions> configure = null, string[] sourceAreas = null, string[] sourceIterations = null) =>
            Tool(TargetWith(), configure, sourceAreas, sourceIterations);

        [TestMethod, TestCategory("L0")]
        public void ResolveTargetPath_SourceProjectRoot_IsInTheSourceTree_SoNotHistorical()
        {
            var tool = ToolWith(sourceAreas: new[] { "SrcProj" });

            var resolved = tool.ResolveTargetPath("SrcProj", TfsNodeStructureType.Area);

            Assert.AreNotEqual(ResolvedPathKind.Historical, resolved.Kind);
            Assert.AreEqual("TgtProj", resolved.TargetUserPath);
        }

        [TestMethod, TestCategory("L0")]
        public void ObsoleteOptionNames_AreWarnedOncePerRun()
        {
#pragma warning disable CS0618 // the old name is what this test sets
            var tool = ToolWith(o => o.ShouldCreateMissingRevisionPaths = true);
#pragma warning restore CS0618

            Assert.AreEqual(1, tool.LogObsoleteOptionNames());
            Assert.AreEqual(0, tool.LogObsoleteOptionNames());
        }

        // Derivation (research R4, contracts/configuration.md "Path examples")

        [TestMethod, TestCategory("L0")]
        [DataRow(@"SrcProj\Team A\Old", @"TgtProj\Historical\Team A\Old")]
        [DataRow(@"SrcProj", @"TgtProj\Historical")]
        [DataRow(@"OtherProj\Area51\Team", @"TgtProj\Historical\OtherProj\Area51\Team")]
        [DataRow(@"SrcProj\\Team A\", @"TgtProj\Historical\Team A")]
        [DataRow(@"SrcProj\Historical\X", @"TgtProj\Historical\Historical\X")]
        [DataRow(@"srcproj\TEAM a\old", @"TgtProj\Historical\TEAM a\old")]
        public void ResolveTargetPath_GoneFromSource_IsPlacedUnderHistorical(string source, string expected)
        {
            var tool = ToolWith(sourceAreas: new string[0]);

            var resolved = tool.ResolveTargetPath(source, TfsNodeStructureType.Area);

            Assert.AreEqual(ResolvedPathKind.Historical, resolved.Kind);
            Assert.AreEqual(expected, resolved.TargetUserPath);
        }

        [TestMethod, TestCategory("L0")]
        public void ResolveTargetPath_TwoForeignProjects_DoNotMerge()
        {
            var tool = ToolWith();

            var a = tool.ResolveTargetPath(@"ProjA\Team", TfsNodeStructureType.Area).TargetUserPath;
            var b = tool.ResolveTargetPath(@"ProjB\Team", TfsNodeStructureType.Area).TargetUserPath;

            Assert.AreEqual(@"TgtProj\Historical\ProjA\Team", a);
            Assert.AreEqual(@"TgtProj\Historical\ProjB\Team", b);
        }

        [TestMethod, TestCategory("L0")]
        public void ResolveTargetPath_ConfiguredHistoricalPath_ReplacesHistorical()
        {
            var tool = ToolWith(o => o.HistoricalPath = @"Archive\Old");

            var resolved = tool.ResolveTargetPath(@"SrcProj\Gone", TfsNodeStructureType.Area);

            Assert.AreEqual(@"TgtProj\Archive\Old\Gone", resolved.TargetUserPath);
        }

        // Source-node rule (FR-002, FR-003, FR-005, FR-008a)

        [TestMethod, TestCategory("L0")]
        [DataRow(TfsNodeStructureType.Area)]
        [DataRow(TfsNodeStructureType.Iteration)]
        public void ResolveTargetPath_PathStillInSource_IsNeverHistorical(TfsNodeStructureType type)
        {
            var tree = new[] { "SrcProj", @"SrcProj\Team A" };
            var tool = ToolWith(sourceAreas: tree, sourceIterations: tree);

            var resolved = tool.ResolveTargetPath(@"srcproj\team a\", type);

            Assert.AreEqual(ResolvedPathKind.ProjectRenamed, resolved.Kind);
            Assert.AreEqual(@"TgtProj\team a\", resolved.TargetUserPath);
        }

        [TestMethod, TestCategory("L0")]
        public void ResolveTargetPath_AreaAndIterationTreesAreSeparate()
        {
            var tool = ToolWith(sourceAreas: new[] { "SrcProj", @"SrcProj\Team A" }, sourceIterations: new[] { "SrcProj" });

            Assert.AreEqual(ResolvedPathKind.ProjectRenamed, tool.ResolveTargetPath(@"SrcProj\Team A", TfsNodeStructureType.Area).Kind);
            Assert.AreEqual(ResolvedPathKind.Historical, tool.ResolveTargetPath(@"SrcProj\Team A", TfsNodeStructureType.Iteration).Kind);
        }

        [TestMethod, TestCategory("L0")]
        public void ResolveTargetPath_FilterExcludingGonePath_StillHistorical_AndFilteredPathStillInSourceIsNot()
        {
            var tool = ToolWith(o => o.Areas.Filters.Add(@"SrcProj\Other"), new[] { "SrcProj", @"SrcProj\Filtered" });

            Assert.AreEqual(ResolvedPathKind.Historical, tool.ResolveTargetPath(@"SrcProj\Gone", TfsNodeStructureType.Area).Kind);
            Assert.AreEqual(ResolvedPathKind.ProjectRenamed, tool.ResolveTargetPath(@"SrcProj\Filtered", TfsNodeStructureType.Area).Kind);
        }

        [TestMethod, TestCategory("L0")]
        public void ResolveTargetPath_TargetState_NeverChangesTheResult()
        {
            var empty = Tool(TargetWith(), sourceAreas: new string[0]);
            var holdingIt = Tool(TargetWith(@"\TgtProj\Area\Gone", @"\TgtProj\Area\Historical\Gone"), sourceAreas: new string[0]);

            Assert.AreEqual(
                empty.ResolveTargetPath(@"SrcProj\Gone", TfsNodeStructureType.Area).TargetUserPath,
                holdingIt.ResolveTargetPath(@"SrcProj\Gone", TfsNodeStructureType.Area).TargetUserPath);
            Assert.AreEqual(ResolvedPathKind.Historical, holdingIt.ResolveTargetPath(@"SrcProj\Gone", TfsNodeStructureType.Area).Kind);
        }

        // Mappings win, StopRun is today's behaviour (FR-004, FR-007)

        [TestMethod, TestCategory("L0")]
        public void ResolveTargetPath_MappingMatches_IsMapped_EvenWhenGoneFromSource()
        {
            var tool = ToolWith(o => o.Areas.Mappings.Add(new NodeMapping { Match = @"^SrcProj\\Gone(.*)$", Replacement = @"TgtProj\Moved$1" }), new string[0]);

            var resolved = tool.ResolveTargetPath(@"SrcProj\Gone\Child", TfsNodeStructureType.Area);

            Assert.AreEqual(ResolvedPathKind.Mapped, resolved.Kind);
            Assert.AreEqual(@"TgtProj\Moved\Child", resolved.TargetUserPath);
        }

        [TestMethod, TestCategory("L0")]
        public void ResolveTargetPath_StopRun_BehavesAsGetNewNodeName()
        {
            var tool = ToolWith(o => o.RemovedPaths = RemovedPathsHandling.StopRun, new string[0]);

            var resolved = tool.ResolveTargetPath(@"SrcProj\Gone", TfsNodeStructureType.Area);

            Assert.AreEqual(ResolvedPathKind.ProjectRenamed, resolved.Kind);
            Assert.AreEqual(tool.GetNewNodeName(@"SrcProj\Gone", TfsNodeStructureType.Area), resolved.TargetUserPath);
            Assert.ThrowsExactly<MigrationTools.FieldMaps.NodePathNotAnchoredException>(() => tool.ResolveTargetPath(@"Foreign\Team", TfsNodeStructureType.Area));
        }

        // The save step and the check call the same function, so for non-historical input the answer is GetNewNodeName's (FR-010, T014)

        [TestMethod, TestCategory("L0")]
        public void ResolveTargetPath_MappedAndProjectRenamed_EqualGetNewNodeName()
        {
            var tool = ToolWith(o => o.Areas.Mappings.Add(new NodeMapping { Match = @"^SrcProj\\Old(.*)$", Replacement = @"TgtProj\New$1" }), new[] { "SrcProj", @"SrcProj\Here" });

            foreach (var path in new[] { @"SrcProj\Old\X", @"SrcProj\Here", "SrcProj" })
            {
                Assert.AreEqual(tool.GetNewNodeName(path, TfsNodeStructureType.Area), tool.ResolveTargetPath(path, TfsNodeStructureType.Area).TargetUserPath, path);
            }
        }
    }
}
