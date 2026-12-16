using System;
using System.Collections.Generic;
using System.Linq;
using System.Xml;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.TeamFoundation.Server;
using MigrationTools.DataContracts;
using MigrationTools.Endpoints;
using MigrationTools.Shadows;
using MigrationTools.Tools;
using Moq;

namespace MigrationTools.Tests.Tools
{
    /// <summary>Builds a node structure tool over a fake target tree and a fake source tree (source project SrcProj, target TgtProj).</summary>
    internal static class HistoricalPathTestSupport
    {
        public const string Source = "SrcProj";
        public const string Target = "TgtProj";

        public static TfsNodeStructureTool Tool(Mock<ICommonStructureService4> target, Action<TfsNodeStructureToolOptions> configure = null, string[] sourceAreas = null, string[] sourceIterations = null)
        {
            var services = new ServiceCollection();
            services.AddMigrationToolServicesForUnitTests();
            services.AddSingleton<TfsNodeStructureTool>();
            services.Configure<TfsNodeStructureToolOptions>(o =>
            {
                o.Enabled = true;
                o.Areas = new NodeOptions();
                o.Iterations = new NodeOptions();
                configure?.Invoke(o);
            });
            var tool = services.BuildServiceProvider().GetRequiredService<TfsNodeStructureTool>();
            tool.ApplySettings(new TfsNodeStructureToolSettings { SourceProjectName = Source, TargetProjectName = Target, FoundNodes = new Dictionary<string, bool>() });
            tool.UseTargetStructureService(target.Object, Target);
            var maps = new TfsLanguageMapOptions { AreaPath = "Area", IterationPath = "Iteration" };
            tool.UseLanguageMaps(maps, maps);
            tool.UseSourceTree(TfsNodeStructureType.Area, sourceAreas ?? new[] { Source });
            tool.UseSourceTree(TfsNodeStructureType.Iteration, sourceIterations ?? new[] { Source });
            return tool;
        }

        /// <summary>A target whose Area and Iteration trees hold the given system paths and that creates any node asked of it.</summary>
        public static Mock<ICommonStructureService4> TargetWith(params string[] existingSystemPaths)
        {
            var service = new Mock<ICommonStructureService4>(MockBehavior.Loose);
            service.Setup(s => s.GetNodeFromPath(It.IsAny<string>())).Throws(new CommonStructureSubsystemException("not found"));
            foreach (var structure in new[] { "Area", "Iteration" })
            {
                var root = $@"\{Target}\{structure}";
                var doc = new XmlDocument();
                var nodes = doc.CreateElement("Nodes");
                doc.AppendChild(nodes);
                var rootElement = Element(doc, root);
                nodes.AppendChild(rootElement);
                var children = doc.CreateElement("Children");
                rootElement.AppendChild(children);
                foreach (var path in existingSystemPaths.Where(p => p.StartsWith(root + "\\", StringComparison.OrdinalIgnoreCase)))
                {
                    children.AppendChild(Element(doc, path));
                }
                service.Setup(s => s.GetNodeFromPath(root)).Returns(Node(root));
                service.Setup(s => s.GetNodesXml(It.Is<string[]>(u => u.Length == 1 && u[0] == "uri:" + root), true)).Returns(nodes);
            }
            service.Setup(s => s.CreateNode(It.IsAny<string>(), It.IsAny<string>()))
                .Returns((string name, string parentUri) => parentUri + "\\" + name);
            service.Setup(s => s.GetNode(It.IsAny<string>())).Returns((string uri) => Node(uri.Substring("uri:".Length)));
            return service;
        }

        public static List<WorkItemData> WorkItemsOn(string fieldName, params string[] paths)
        {
            var revisions = new SortedDictionary<int, RevisionItem>();
            var id = 1;
            foreach (var path in paths)
            {
                revisions[id] = new RevisionItem
                {
                    WorkItemId = id,
                    Fields = new Dictionary<string, FieldItem> { [fieldName] = new FieldItem { Value = path } }
                };
                id++;
            }
            return new List<WorkItemData> { new WorkItemData { Revisions = revisions } };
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

        public static NodeInfo Node(string path) =>
            new NodeInfo("uri:" + path, path.Substring(path.LastIndexOf('\\') + 1), "ProjectModelHierarchy", new Property[0], "", "", path);
    }
}
