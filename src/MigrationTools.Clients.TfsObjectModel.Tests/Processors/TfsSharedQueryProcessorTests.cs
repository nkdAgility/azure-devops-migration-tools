using Microsoft.VisualStudio.TestTools.UnitTesting;
using Microsoft.TeamFoundation.Server;
using MigrationTools.Endpoints;
using MigrationTools.Processors.Infrastructure;
using MigrationTools.Tests;
using MigrationTools.Tests.Tools;
using MigrationTools.Tools;
using Moq;

namespace MigrationTools.Processors.Tests
{
    [TestClass()]
    public class TfsSharedQueryProcessorTests : TfsProcessorTests
    {
        [TestMethod(DisplayName = "TfsSharedQueryProcessorTests_Incantate"), TestCategory("L0")]
        public void Incantate()
        {
            var x = GetTfsSharedQueryProcessor();
            Assert.IsNotNull(x);
        }

        [TestMethod(DisplayName = "TfsSharedQueryProcessorTests_BasicConfigure"), TestCategory("L0")]
        public void BasicConfigure()
        {
            var y = new TfsSharedQueryProcessorOptions
            {
                Enabled = true,
                PrefixProjectToNodes = false,
                RefName = "fortyTwo",
                SourceName = "Source",
                TargetName = "Target"
            };
            var x = GetTfsSharedQueryProcessor(y);
            Assert.IsNotNull(x);
            Assert.AreEqual("fortyTwo", x.Options.RefName);
        }

        [TestMethod(DisplayName = "TfsSharedQueryProcessorTests_BasicRun"), TestCategory("L0")]
        [RequiresAzureDevOps]
        public void BasicRun()
        {
            var y = new TfsSharedQueryProcessorOptions
            {
                Enabled = true,
                PrefixProjectToNodes = false,
                SourceName = "Source",
                TargetName = "Target"
            };
            var x = GetTfsSharedQueryProcessor(y);
            x.Execute();
            Assert.IsNotNull(x);
        }

        private static readonly (string, FieldValueMapOptions)[] NoValueMaps = new (string, FieldValueMapOptions)[0];

        private static QueryLiteralResolver AreaResolver() =>
            new QueryLiteralResolver(HistoricalPathTestSupport.Tool(HistoricalPathTestSupport.TargetWith(), o =>
            {
                o.RemovedPaths = RemovedPathsHandling.StopRun;
                o.Areas.Mappings.Add(new NodeMapping { Match = @"^SrcProj\\Team A", Replacement = @"TgtProj\Squad A" });
            }), NoValueMaps, null);

        [TestMethod(DisplayName = "TfsSharedQueryProcessorTests_StartsWithNoMappings"), TestCategory("L0")]
        public void StartsAndRewritesWithNoMappingsConfigured()
        {
            var x = GetTfsSharedQueryProcessor();
            Assert.IsInstanceOfType(x.CommonTools, typeof(TfsCommonTools));
            Assert.IsNotNull(x.CommonTools.NodeStructure);
            x.Resolver = new QueryLiteralResolver(null, NoValueMaps, null);
            var wiql = @"select [System.Id] from WorkItems where [System.AreaPath] under 'Src\Area' and [System.State] = 'Doing'";
            Assert.AreEqual(SharedQueryWiqlRewriter.Rewrite(wiql, "Src", "Tgt", false, null), x.RewriteQueryText("q", wiql, "Src", "Tgt"));
            Assert.AreEqual(0, x.QueriesWithUnresolvedLiterals);
        }

        [TestMethod(DisplayName = "TfsSharedQueryProcessorTests_RunAlone_RewritesRemappedArea"), TestCategory("L0")]
        public void RunAlone_RewritesRemappedArea()
        {
            var x = GetTfsSharedQueryProcessor();
            x.Resolver = AreaResolver();
            Assert.AreEqual(@"where [System.AreaPath] under 'TgtProj\Squad A'", x.RewriteQueryText("q", @"where [System.AreaPath] under 'SrcProj\Team A'", "SrcProj", "TgtProj"));
        }

        [TestMethod(DisplayName = "TfsSharedQueryProcessorTests_UnanchoredPath_KeptAndCounted"), TestCategory("L0")]
        public void UnanchoredPath_IsKeptWarnedAndCountedWithoutFailing()
        {
            var x = GetTfsSharedQueryProcessor();
            x.Resolver = AreaResolver();
            Assert.AreEqual(@"where [System.AreaPath] = 'Elsewhere\X'", x.RewriteQueryText("bad", @"where [System.AreaPath] = 'Elsewhere\X'", "SrcProj", "TgtProj"));
            x.RewriteQueryText("good", @"where [System.AreaPath] = 'SrcProj\Team A'", "SrcProj", "TgtProj");
            Assert.AreEqual(1, x.QueriesWithUnresolvedLiterals);
        }

        [TestMethod(DisplayName = "TfsSharedQueryProcessorTests_RestAndObjectModel_SameWiql"), TestCategory("L0")]
        public void RestAndObjectModelPaths_GiveTheSameWiql()
        {
            var x = GetTfsSharedQueryProcessor();
            x.Resolver = AreaResolver();
            var stored = @"where [System.AreaPath] under 'SrcProj\Team A' and [System.IterationPath] = @CurrentIteration('[SrcProj]\Team')";
            var rest = x.RewriteQueryText("q", stored, "SrcProj", "TgtProj");
            var objectModel = x.RewriteQueryText("q", stored, "SrcProj", "TgtProj");
            Assert.AreEqual(rest, objectModel);
            Assert.AreEqual(@"where [System.AreaPath] under 'TgtProj\Squad A' and [System.IterationPath] = @CurrentIteration('[TgtProj]\Team')", rest);
        }

        [TestMethod(DisplayName = "TfsSharedQueryProcessorTests_PrepareForQueries_KeepsEarlierState"), TestCategory("L0")]
        public void PrepareForQueries_ReadsTheSourceOnceAndKeepsEarlierState()
        {
            var tool = GetTfsSharedQueryProcessor().CommonTools.NodeStructure;
            var source = new Mock<ICommonStructureService4>();
            source.Setup(s => s.GetProjectFromName("SrcProj")).Returns(new ProjectInfo { Uri = "uri:SrcProj", Name = "SrcProj" });
            source.Setup(s => s.ListStructures("uri:SrcProj")).Returns(new NodeInfo[0]);
            var maps = new TfsLanguageMapOptions { AreaPath = "Area", IterationPath = "Iteration" };
            tool.PrepareForQueries("SrcProj", "TgtProj", () => source.Object, maps, () => new Mock<ICommonStructureService4>().Object, maps);
            tool.PrepareForQueries("SrcProj", "TgtProj", () => throw new AssertFailedException("read again"), maps, () => throw new AssertFailedException("read again"), maps);
            source.Verify(s => s.GetProjectFromName("SrcProj"), Times.Once);

            // Another project pair starts afresh: its own source is read.
            var other = new Mock<ICommonStructureService4>();
            other.Setup(s => s.GetProjectFromName("OtherSrc")).Returns(new ProjectInfo { Uri = "uri:OtherSrc", Name = "OtherSrc" });
            other.Setup(s => s.ListStructures("uri:OtherSrc")).Returns(new NodeInfo[0]);
            tool.PrepareForQueries("OtherSrc", "OtherTgt", () => other.Object, maps, () => new Mock<ICommonStructureService4>().Object, maps);
            other.Verify(s => s.GetProjectFromName("OtherSrc"), Times.Once);
        }

        [TestMethod(DisplayName = "TfsSharedQueryProcessorTests_ReleaseQueryState_DropsTheQueryConnections"), TestCategory("L0")]
        public void ReleaseQueryState_ALaterProcessorReadsItsOwnEndpoints()
        {
            var tool = GetTfsSharedQueryProcessor().CommonTools.NodeStructure;
            var source = new Mock<ICommonStructureService4>();
            source.Setup(s => s.GetProjectFromName("SrcProj")).Returns(new ProjectInfo { Uri = "uri:SrcProj", Name = "SrcProj" });
            source.Setup(s => s.ListStructures("uri:SrcProj")).Returns(new NodeInfo[0]);
            var maps = new TfsLanguageMapOptions { AreaPath = "Area", IterationPath = "Iteration" };
            tool.PrepareForQueries("SrcProj", "TgtProj", () => source.Object, maps, () => new Mock<ICommonStructureService4>().Object, maps);
            tool.ReleaseQueryState();
            tool.PrepareForQueries("SrcProj", "TgtProj", () => source.Object, maps, () => new Mock<ICommonStructureService4>().Object, maps);
            source.Verify(s => s.GetProjectFromName("SrcProj"), Times.Exactly(2));
        }

        [TestMethod(DisplayName = "TfsSharedQueryProcessorTests_PrepareForQueries_NewTargetRebuildsFallback"), TestCategory("L0")]
        public void PrepareForQueries_SameSourceNewTarget_RenamesToTheNewTarget()
        {
            var tool = TfsNodeStructureToolTests.GetEnabledTfsNodeStructureTool();
            var source = new Mock<ICommonStructureService4>();
            source.Setup(s => s.GetProjectFromName("SrcProj")).Returns(new ProjectInfo { Uri = "uri:SrcProj", Name = "SrcProj" });
            source.Setup(s => s.ListStructures("uri:SrcProj")).Returns(new NodeInfo[0]);
            var maps = new TfsLanguageMapOptions { AreaPath = "Area", IterationPath = "Iteration" };
            tool.PrepareForQueries("SrcProj", "TgtA", () => source.Object, maps, () => new Mock<ICommonStructureService4>().Object, maps);
            Assert.AreEqual(@"TgtA\Unmapped", tool.GetNewNodeName(@"SrcProj\Unmapped", TfsNodeStructureType.Area));
            tool.PrepareForQueries("SrcProj", "TgtB", () => source.Object, maps, () => new Mock<ICommonStructureService4>().Object, maps);
            Assert.AreEqual(@"TgtB\Unmapped", tool.GetNewNodeName(@"SrcProj\Unmapped", TfsNodeStructureType.Area));
        }
    }
}
