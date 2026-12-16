using System.Linq;
using Microsoft.TeamFoundation.Server;
using Microsoft.VisualStudio.TestTools.UnitTesting;
using MigrationTools.Exceptions;
using MigrationTools.Tools;
using Moq;
using static MigrationTools.Tests.Tools.HistoricalPathTestSupport;

namespace MigrationTools.Tests.Tools
{
    /// <summary>#3509: the check creates or reuses the node under Historical and no longer reports the path as missing.</summary>
    [TestClass, TestCategory("L0")]
    public class TfsNodeStructureHistoricalCheckTests
    {
        private const string AreaField = "System.AreaPath";
        private const string IterationField = "System.IterationPath";

        [TestMethod, TestCategory("L0")]
        public void Check_GonePath_CreatesHistoricalNodesWithoutDates_AndIsNotMissing()
        {
            var target = TargetWith();
            var tool = Tool(target, sourceAreas: new[] { "SrcProj" }, sourceIterations: new[] { "SrcProj" });

            var missing = tool.CheckForMissingPaths(WorkItemsOn(IterationField, @"SrcProj\Sprint Old"), TfsNodeStructureType.Iteration, null);

            Assert.AreEqual(0, missing.Count);
            target.Verify(s => s.CreateNode("Historical", @"uri:\TgtProj\Iteration"), Times.Once);
            target.Verify(s => s.CreateNode("Sprint Old", @"uri:\TgtProj\Iteration\Historical"), Times.Once);
            target.Verify(s => s.SetIterationDates(It.IsAny<string>(), It.IsAny<System.DateTime?>(), It.IsAny<System.DateTime?>()), Times.Never);
            Assert.AreEqual(1, tool.PlacedUnderHistorical);
            Assert.AreEqual(1, tool.HistoricalNodesCreated);
            Assert.AreEqual(0, tool.ResolvedToExisting);
        }

        [TestMethod, TestCategory("L0")]
        public void Check_CreateMissingPathsOffAndFiltersExcluding_StillCreatesHistorical()
        {
            var target = TargetWith();
            var tool = Tool(target, o => { o.CreateMissingPaths = false; o.Areas.Filters.Add(@"SrcProj\Nothing"); });

            var missing = tool.CheckForMissingPaths(WorkItemsOn(AreaField, @"SrcProj\Gone"), TfsNodeStructureType.Area, null);

            Assert.AreEqual(0, missing.Count);
            target.Verify(s => s.CreateNode("Gone", @"uri:\TgtProj\Area\Historical"), Times.Once);
        }

        [TestMethod, TestCategory("L0")]
        public void Check_SecondPassOverExistingHistorical_ReusesAndCreatesNothing()
        {
            var target = TargetWith(@"\TgtProj\Area\Historical", @"\TgtProj\Area\Historical\Gone");
            var tool = Tool(target);

            var missing = tool.CheckForMissingPaths(WorkItemsOn(AreaField, @"SrcProj\Gone"), TfsNodeStructureType.Area, null);

            Assert.AreEqual(0, missing.Count);
            target.Verify(s => s.CreateNode(It.IsAny<string>(), It.IsAny<string>()), Times.Never);
            Assert.AreEqual(1, tool.PlacedUnderHistorical);
            Assert.AreEqual(0, tool.HistoricalNodesCreated);
        }

        [TestMethod, TestCategory("L0")]
        public void Check_CountsDistinctPaths_AndKeepsExistingApart()
        {
            var target = TargetWith(@"\TgtProj\Area\Here");
            var tool = Tool(target, sourceAreas: new[] { "SrcProj", @"SrcProj\Here" });
            var items = WorkItemsOn(AreaField, @"SrcProj\Here", @"SrcProj\Gone", @"SrcProj\Gone", @"SrcProj\Gone\Child");

            var missing = tool.CheckForMissingPaths(items, TfsNodeStructureType.Area, null);

            Assert.AreEqual(0, missing.Count);
            Assert.AreEqual(2, tool.PlacedUnderHistorical);
            Assert.AreEqual(1, tool.ResolvedToExisting);
            Assert.AreEqual(2, tool.HistoricalNodesCreated);
        }

        [TestMethod, TestCategory("L0")]
        public void Check_UnanchoredPath_IsPlacedUnderHistoricalWithItsProject()
        {
            var target = TargetWith();
            var tool = Tool(target);

            var missing = tool.CheckForMissingPaths(WorkItemsOn(AreaField, @"OtherProj\Team"), TfsNodeStructureType.Area, null);

            Assert.AreEqual(0, missing.Count);
            target.Verify(s => s.CreateNode("Team", @"uri:\TgtProj\Area\Historical\OtherProj"), Times.Once);
        }

        [TestMethod, TestCategory("L0")]
        public void Check_MappedPathMissingOnTarget_IsStillReportedAsBefore()
        {
            var target = TargetWith();
            var tool = Tool(target, o => o.Areas.Mappings.Add(new NodeMapping { Match = @"^SrcProj\\Old(.*)$", Replacement = @"TgtProj\New$1" }), new string[0]);

            var missing = tool.CheckForMissingPaths(WorkItemsOn(AreaField, @"SrcProj\Old\X"), TfsNodeStructureType.Area, null);

            Assert.AreEqual(1, missing.Count);
            Assert.AreEqual(@"TgtProj\New\X", missing[0].targetPath);
            target.Verify(s => s.CreateNode(It.IsAny<string>(), It.IsAny<string>()), Times.Never);
            Assert.AreEqual(0, tool.PlacedUnderHistorical);
        }

        [TestMethod, TestCategory("L0")]
        public void Check_MappedPathMissingOnTarget_CreatedWhenCreateMissingPathsOn()
        {
            var target = TargetWith();
            var tool = Tool(target, o =>
            {
                o.CreateMissingPaths = true;
                o.Areas.Mappings.Add(new NodeMapping { Match = @"^SrcProj\\Old(.*)$", Replacement = @"TgtProj\New$1" });
            }, new string[0]);

            var missing = tool.CheckForMissingPaths(WorkItemsOn(AreaField, @"SrcProj\Old\X", @"SrcProj\Gone"), TfsNodeStructureType.Area, null);

            Assert.AreEqual(0, missing.Count);
            target.Verify(s => s.CreateNode("New", @"uri:\TgtProj\Area"), Times.Once);
            target.Verify(s => s.CreateNode("Gone", @"uri:\TgtProj\Area\Historical"), Times.Once);
            Assert.AreEqual(1, tool.PlacedUnderHistorical);
        }

        [TestMethod, TestCategory("L0")]
        public void Check_CreationFails_StopsNamingSourceAndDerivedPath()
        {
            var target = TargetWith();
            target.Setup(s => s.CreateNode(It.IsAny<string>(), It.IsAny<string>())).Throws(new CommonStructureSubsystemException("TF200000: node name not allowed"));
            var tool = Tool(target);

            var ex = Assert.ThrowsExactly<MigrationRunStoppedException>(() =>
                tool.CheckForMissingPaths(WorkItemsOn(AreaField, @"SrcProj\Gone"), TfsNodeStructureType.Area, null));

            StringAssert.Contains(ex.Message, @"SrcProj\Gone");
            StringAssert.Contains(ex.Message, @"\TgtProj\Area\Historical\Gone");
        }

        // RemovedPaths: StopRun is identical to main (FR-007)

        [TestMethod, TestCategory("L0")]
        public void StopRun_UnmappedAbsentPath_IsMissing_AndNothingCreated()
        {
            var target = TargetWith();
            var tool = Tool(target, o => o.RemovedPaths = RemovedPathsHandling.StopRun, new string[0]);

            var missing = tool.CheckForMissingPaths(WorkItemsOn(AreaField, @"SrcProj\Gone"), TfsNodeStructureType.Area, null);

            Assert.AreEqual(1, missing.Count);
            Assert.AreEqual(@"TgtProj\Gone", missing[0].targetPath);
            target.Verify(s => s.CreateNode(It.IsAny<string>(), It.IsAny<string>()), Times.Never);
            Assert.IsTrue(tool.ValidateTargetNodesExist(missing));
        }

        [TestMethod, TestCategory("L0")]
        public void StopRun_UnanchoredPath_IsReportedUnanchored()
        {
            var tool = Tool(TargetWith(), o => o.RemovedPaths = RemovedPathsHandling.StopRun);

            var missing = tool.CheckForMissingPaths(WorkItemsOn(AreaField, @"OtherProj\Team"), TfsNodeStructureType.Area, null);

            Assert.AreEqual(1, missing.Count);
            Assert.IsFalse(missing[0].anchored);
        }

        [TestMethod, TestCategory("L0")]
        public void StopRun_InvalidHistoricalPath_IsIgnored()
        {
            var tool = Tool(TargetWith(), o => { o.RemovedPaths = RemovedPathsHandling.StopRun; o.HistoricalPath = "a/b"; }, new string[0]);

            var missing = tool.CheckForMissingPaths(WorkItemsOn(AreaField, @"SrcProj\Gone"), TfsNodeStructureType.Area, null);

            Assert.AreEqual(1, missing.Count);
        }

        [TestMethod, TestCategory("L0")]
        public void RemovedPaths_OptionOmitted_PlacesUnderHistorical()
        {
            Assert.AreEqual(RemovedPathsHandling.PlaceUnderHistorical, new TfsNodeStructureToolOptions().RemovedPaths);
            var tool = Tool(TargetWith());
            Assert.AreEqual(0, tool.CheckForMissingPaths(WorkItemsOn(AreaField, @"SrcProj\Gone"), TfsNodeStructureType.Area, null).Count);
        }
    }
}
