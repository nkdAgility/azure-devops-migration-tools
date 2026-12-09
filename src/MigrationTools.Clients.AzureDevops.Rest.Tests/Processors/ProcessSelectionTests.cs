using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using Microsoft.Extensions.Configuration;
using Microsoft.VisualStudio.TestTools.UnitTesting;
using MigrationTools.DataContracts.Process;

namespace MigrationTools.Processors.Tests
{
    [TestClass()]
    public class ProcessSelectionTests
    {
        private static ProcessDefinition Proc(string name, string customization) =>
            new ProcessDefinition { Name = name, Id = name + "-id", CustomizationType = customization };

        private static readonly List<ProcessDefinition> SourceProcesses = new List<ProcessDefinition>
        {
            Proc("Agile", "system"),
            Proc("Scrum", "system"),
            Proc("Custom Agile", "inherited"),
            Proc("Custom Scrum", "inherited"),
        };

        private static List<string> Names(List<SelectedProcess> selected) => selected.Select(s => s.Process.Name).OrderBy(n => n).ToList();

        [TestMethod(), TestCategory("L0")]
        public void Select_ProcessesNull_SelectsEveryCustomProcessWithAllTypes()
        {
            var selected = ProcessSelection.Select(null, SourceProcesses);

            CollectionAssert.AreEqual(new[] { "Custom Agile", "Custom Scrum" }, Names(selected));
            Assert.IsTrue(selected.All(s => s.WorkItemTypes.SequenceEqual(new[] { "*" })));
        }

        [TestMethod(), TestCategory("L0")]
        public void Select_ProcessesEmpty_SelectsEveryCustomProcess()
        {
            var selected = ProcessSelection.Select(new Dictionary<string, List<string>>(), SourceProcesses);

            CollectionAssert.AreEqual(new[] { "Custom Agile", "Custom Scrum" }, Names(selected));
        }

        [TestMethod(), TestCategory("L0")]
        public void Select_Wildcard_AppliesItsTypeListToEveryCustomProcess()
        {
            var selected = ProcessSelection.Select(new Dictionary<string, List<string>> { ["*"] = new List<string> { "Bug" } }, SourceProcesses);

            CollectionAssert.AreEqual(new[] { "Custom Agile", "Custom Scrum" }, Names(selected));
            Assert.IsTrue(selected.All(s => s.WorkItemTypes.SequenceEqual(new[] { "Bug" })));
        }

        [TestMethod(), TestCategory("L0")]
        public void Select_NamedProcess_SelectsOnlyThatProcess()
        {
            var missing = new List<string>();
            var selected = ProcessSelection.Select(
                new Dictionary<string, List<string>> { ["custom agile"] = new List<string> { "Task" }, ["Nope"] = new List<string> { "*" } },
                SourceProcesses, missing.Add);

            CollectionAssert.AreEqual(new[] { "Custom Agile" }, Names(selected));
            CollectionAssert.AreEqual(new[] { "Task" }, selected[0].WorkItemTypes);
            CollectionAssert.AreEqual(new[] { "Nope" }, missing);
        }

        [TestMethod(), TestCategory("L0")]
        public void Select_NamedProcessWithWildcard_NamedTypeListWins()
        {
            var selected = ProcessSelection.Select(
                new Dictionary<string, List<string>> { ["*"] = new List<string> { "*" }, ["Custom Scrum"] = new List<string> { "Bug" } },
                SourceProcesses);

            CollectionAssert.AreEqual(new[] { "Custom Agile", "Custom Scrum" }, Names(selected));
            CollectionAssert.AreEqual(new[] { "Bug" }, selected.Single(s => s.Process.Name == "Custom Scrum").WorkItemTypes);
        }

        [TestMethod(), TestCategory("L0")]
        public void Options_OmittedFromConfig_DefaultToEmpty()
        {
            var options = Bind("{ \"ProcessDefinitionProcessor\": { \"MaxDegreeOfParallelism\": 1 } }");

            Assert.IsNotNull(options.Processes);
            Assert.AreEqual(0, options.Processes.Count);
            Assert.IsNotNull(options.ProcessMaps);
            Assert.AreEqual(0, options.ProcessMaps.Count);
        }

        [TestMethod(), TestCategory("L0")]
        public void Options_ExplicitNullInConfig_SelectsEveryCustomProcessAndMapsNothing()
        {
            var options = Bind("{ \"ProcessDefinitionProcessor\": { \"Processes\": null, \"ProcessMaps\": null } }");

            var selected = ProcessSelection.Select(options.Processes, SourceProcesses);

            CollectionAssert.AreEqual(new[] { "Custom Agile", "Custom Scrum" }, Names(selected));
            Assert.AreEqual("Custom Agile", ProcessDefinitionSync.ResolveTargetProcessName(options.ProcessMaps, "Custom Agile"));
        }

        [TestMethod(), TestCategory("L0")]
        public void ProcessMaps_WithProcessesOmitted_MapsEachSelectedProcess()
        {
            var maps = new Dictionary<string, string> { ["Custom Agile"] = "Target Agile" };

            var targets = ProcessSelection.Select(null, SourceProcesses)
                .Select(s => ProcessDefinitionSync.ResolveTargetProcessName(maps, s.Process.Name))
                .OrderBy(n => n).ToList();

            CollectionAssert.AreEqual(new[] { "Custom Scrum", "Target Agile" }, targets);
        }

        [TestMethod(), TestCategory("L0")]
        public void ProcessMaps_KeyCasingDiffersFromServerName_StillMaps()
        {
            var maps = ProcessSelection.CaseInsensitive(new Dictionary<string, string> { ["custom agile"] = "Target Agile" });

            var selected = ProcessSelection.Select(new Dictionary<string, List<string>> { ["custom agile"] = new List<string> { "*" } }, SourceProcesses);

            Assert.AreEqual("Target Agile", ProcessDefinitionSync.ResolveTargetProcessName(maps, selected.Single().Process.Name));
        }

        [TestMethod(), TestCategory("L0")]
        public void WorkItemTypeKey_SameTypeNameInTwoProcesses_KeysDiffer()
        {
            Assert.AreNotEqual(
                ProcessSelection.WorkItemTypeKey("Custom Agile-id", "Bug"),
                ProcessSelection.WorkItemTypeKey("Custom Scrum-id", "Bug"));
        }

        private static ProcessDefinitionProcessorOptions Bind(string json)
        {
            var config = new ConfigurationBuilder().AddJsonStream(new MemoryStream(Encoding.UTF8.GetBytes(json))).Build();
            var options = new ProcessDefinitionProcessorOptions();
            config.GetSection("ProcessDefinitionProcessor").Bind(options);
            return options;
        }
    }
}
