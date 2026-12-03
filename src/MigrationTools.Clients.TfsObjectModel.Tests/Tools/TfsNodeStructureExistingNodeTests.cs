using System;
using System.Collections.Generic;
using System.Xml;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.TeamFoundation.Server;
using Microsoft.VisualStudio.TestTools.UnitTesting;
using MigrationTools.Shadows;
using MigrationTools.Tools;
using Moq;

namespace MigrationTools.Tests.Tools
{
    /// <summary>
    /// #3408: finding a node the target already has must not ask the server for it, because each lookup can make the
    /// object model download the project tree again.
    /// </summary>
    [TestClass]
    public class TfsNodeStructureExistingNodeTests
    {
        private const string AreaRoot = @"\Target\Area";
        private const string ExistingArea = @"\Target\Area\pool-leftovers";

        [TestMethod, TestCategory("L0")]
        public void GetOrCreateNode_ExistingTargetArea_FoundWithoutLookupOrCreate()
        {
            var service = TargetWith(ExistingArea);
            var tool = Tool(service.Object);

            var node = tool.GetOrCreateNode(ExistingArea, null, null);

            Assert.AreEqual(ExistingArea, node.Path);
            service.Verify(s => s.GetNodeFromPath(ExistingArea), Times.Never);
            service.Verify(s => s.CreateNode(It.IsAny<string>(), It.IsAny<string>()), Times.Never);
            service.Verify(s => s.GetNodesXml(It.IsAny<string[]>(), true), Times.Once);
        }

        [TestMethod, TestCategory("L0")]
        public void GetOrCreateNode_ExistingTargetAreaManyTimes_TreeReadOnce()
        {
            var service = TargetWith(ExistingArea);
            var tool = Tool(service.Object);

            for (int i = 0; i < 50; i++) { tool.GetOrCreateNode(ExistingArea, null, null); }

            service.Verify(s => s.GetNodesXml(It.IsAny<string[]>(), true), Times.Once);
            service.Verify(s => s.GetNodeFromPath(It.IsAny<string>()), Times.Once); // the root, once
        }

        [TestMethod, TestCategory("L0")]
        public void GetOrCreateNode_MissingChildOfExistingArea_CreatedOnceThenFromMemory()
        {
            const string child = ExistingArea + @"\New";
            var service = TargetWith(ExistingArea);
            service.Setup(s => s.CreateNode("New", "uri:" + ExistingArea)).Returns("uri:" + child);
            service.Setup(s => s.GetNode("uri:" + child)).Returns(Node(child));
            var tool = Tool(service.Object);

            tool.GetOrCreateNode(child, null, null);
            var again = tool.GetOrCreateNode(child, null, null);

            Assert.AreEqual(child, again.Path);
            service.Verify(s => s.CreateNode("New", "uri:" + ExistingArea), Times.Once);
            service.Verify(s => s.GetNodeFromPath(child), Times.Never);
        }

        [TestMethod, TestCategory("L0")]
        public void GetOrCreateNode_ExistingIteration_StillGetsSourceDates()
        {
            const string iteration = @"\Target\Iteration\Sprint 1";
            var service = TargetWith(iteration, @"\Target\Iteration");
            var tool = Tool(service.Object);
            var start = new DateTime(2026, 1, 1);
            var finish = new DateTime(2026, 1, 14);

            tool.GetOrCreateNode(iteration, start, finish);

            service.Verify(s => s.SetIterationDates("uri:" + iteration, start, finish), Times.Once);
        }

        [TestMethod, TestCategory("L0")]
        public void FindTargetNode_PathNotInTree_ThrowsWithoutLookup()
        {
            var service = TargetWith(ExistingArea);
            var tool = Tool(service.Object);

            Assert.ThrowsExactly<CommonStructureSubsystemException>(() => tool.FindTargetNode(AreaRoot + @"\missing"));
            service.Verify(s => s.GetNodeFromPath(AreaRoot + @"\missing"), Times.Never);
        }

        private static Mock<ICommonStructureService4> TargetWith(string existingPath, string root = AreaRoot)
        {
            var service = new Mock<ICommonStructureService4>(MockBehavior.Loose);
            service.Setup(s => s.GetNodeFromPath(root)).Returns(Node(root));
            var doc = new XmlDocument();
            var nodes = doc.CreateElement("Nodes");
            doc.AppendChild(nodes);
            var rootElement = Element(doc, root);
            nodes.AppendChild(rootElement);
            var children = doc.CreateElement("Children");
            rootElement.AppendChild(children);
            children.AppendChild(Element(doc, existingPath));
            service.Setup(s => s.GetNodesXml(It.Is<string[]>(u => u.Length == 1 && u[0] == "uri:" + root), true)).Returns(nodes);
            return service;
        }

        private static XmlElement Element(XmlDocument doc, string path)
        {
            var e = doc.CreateElement("Node");
            e.SetAttribute("NodeID", "uri:" + path);
            e.SetAttribute("Name", path.Substring(path.LastIndexOf('\\') + 1));
            e.SetAttribute("Path", path);
            e.SetAttribute("StructureType", "ProjectModelHierarchy");
            return e;
        }

        private static NodeInfo Node(string path) =>
            new NodeInfo("uri:" + path, path.Substring(path.LastIndexOf('\\') + 1), "ProjectModelHierarchy", new Property[0], "", "", path);

        private static TfsNodeStructureTool Tool(ICommonStructureService4 target)
        {
            var services = new ServiceCollection();
            services.AddMigrationToolServicesForUnitTests();
            services.AddSingleton<TfsNodeStructureTool>();
            services.Configure<TfsNodeStructureToolOptions>(o => { o.Enabled = true; o.Areas = new NodeOptions(); o.Iterations = new NodeOptions(); });
            var tool = services.BuildServiceProvider().GetRequiredService<TfsNodeStructureTool>();
            tool.ApplySettings(new TfsNodeStructureToolSettings { SourceProjectName = "Source", TargetProjectName = "Target", FoundNodes = new Dictionary<string, bool>() });
            tool.UseTargetStructureService(target, "Target");
            return tool;
        }
    }
}
