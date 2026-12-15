using System;
using System.Collections.Generic;
using Microsoft.Extensions.Configuration;
using Microsoft.VisualStudio.TestTools.UnitTesting;
using MigrationTools.Tools;

namespace MigrationTools.Tests.Tools
{
    /// <summary>#3509: the three renamed options still bind under their old names (JSON and environment variables), and warn once each.</summary>
    [TestClass, TestCategory("L0")]
    public class TfsNodeStructureOptionsBindingTests
    {
        private static TfsNodeStructureToolOptions Bind(Dictionary<string, string> values)
        {
            var configuration = new ConfigurationBuilder().AddInMemoryCollection(values).Build();
            var options = new TfsNodeStructureToolOptions();
            configuration.Bind(options);
            return options;
        }

        [TestMethod, TestCategory("L0")]
        public void OldNamesOnly_BindToTheNewProperties()
        {
            var o = Bind(new Dictionary<string, string>
            {
                ["ShouldCreateMissingRevisionPaths"] = "true",
                ["ReplicateAllExistingNodes"] = "true",
                ["MigrateRootNodes"] = "true"
            });

            Assert.IsTrue(o.CreateMissingPathsEnabled);
            Assert.IsTrue(o.CopyAllSourceNodesEnabled);
            Assert.IsTrue(o.IncludeRootNodeEnabled);
            Assert.AreEqual(3, o.ObsoleteNameWarnings().Count);
        }

        [TestMethod, TestCategory("L0")]
        public void OldNamesOnly_ViaEnvironmentVariable_Bind()
        {
            const string prefix = "MT3509_";
            Environment.SetEnvironmentVariable(prefix + "Tool__ShouldCreateMissingRevisionPaths", "true");
            try
            {
                var configuration = new ConfigurationBuilder().AddEnvironmentVariables(prefix).Build();
                var options = new TfsNodeStructureToolOptions();
                configuration.GetSection("Tool").Bind(options);

                Assert.IsTrue(options.CreateMissingPathsEnabled);
                Assert.AreEqual(1, options.ObsoleteNameWarnings().Count);
            }
            finally
            {
                Environment.SetEnvironmentVariable(prefix + "Tool__ShouldCreateMissingRevisionPaths", null);
            }
        }

        [TestMethod, TestCategory("L0")]
        public void NewNamesOnly_Bind_AndWarnNothing()
        {
            var o = Bind(new Dictionary<string, string>
            {
                ["CreateMissingPaths"] = "true",
                ["CopyAllSourceNodes"] = "true",
                ["IncludeRootNode"] = "true"
            });

            Assert.IsTrue(o.CreateMissingPathsEnabled);
            Assert.IsTrue(o.CopyAllSourceNodesEnabled);
            Assert.IsTrue(o.IncludeRootNodeEnabled);
            Assert.AreEqual(0, o.ObsoleteNameWarnings().Count);
        }

        [TestMethod, TestCategory("L0")]
        public void BothNamesSetEqual_AreTrue_AndWarnToRemoveTheOldOne()
        {
            var o = Bind(new Dictionary<string, string> { ["CreateMissingPaths"] = "true", ["ShouldCreateMissingRevisionPaths"] = "true" });

            Assert.IsTrue(o.CreateMissingPathsEnabled);
            Assert.AreEqual(1, o.ObsoleteNameWarnings().Count);
        }

        [TestMethod, TestCategory("L0")]
        public void BothNamesSetDifferent_NewWins_AndWarns()
        {
            var o = Bind(new Dictionary<string, string> { ["CreateMissingPaths"] = "false", ["ShouldCreateMissingRevisionPaths"] = "true" });

            Assert.IsFalse(o.CreateMissingPathsEnabled);
            var warnings = o.ObsoleteNameWarnings();
            Assert.AreEqual(1, warnings.Count);
            StringAssert.Contains(warnings[0], "different values");
        }

        [TestMethod, TestCategory("L0")]
        public void NeitherSet_DefaultsToFalse_AndWarnsNothing()
        {
            var o = Bind(new Dictionary<string, string>());

            Assert.IsFalse(o.CreateMissingPathsEnabled);
            Assert.IsFalse(o.CopyAllSourceNodesEnabled);
            Assert.IsFalse(o.IncludeRootNodeEnabled);
            Assert.AreEqual(0, o.ObsoleteNameWarnings().Count);
        }

        [TestMethod, TestCategory("L0")]
        public void OldNameSetToFalse_StillWarns_AndNewNameStaysFalse()
        {
            var o = Bind(new Dictionary<string, string> { ["MigrateRootNodes"] = "false" });

            Assert.IsFalse(o.IncludeRootNodeEnabled);
            var warnings = o.ObsoleteNameWarnings();
            Assert.AreEqual(1, warnings.Count);
            StringAssert.Contains(warnings[0], "IncludeRootNode");
        }

        [TestMethod, TestCategory("L0")]
        public void OneWarningPerOldNameUsed()
        {
            var o = Bind(new Dictionary<string, string>
            {
                ["ShouldCreateMissingRevisionPaths"] = "true",
                ["ReplicateAllExistingNodes"] = "false",
                ["MigrateRootNodes"] = "true"
            });

            Assert.AreEqual(3, o.ObsoleteNameWarnings().Count);
        }

        [TestMethod, TestCategory("L0")]
        public void RemovedPaths_BindsFromString()
        {
            var o = Bind(new Dictionary<string, string> { ["RemovedPaths"] = "StopRun", ["HistoricalPath"] = @"Archive\Old" });

            Assert.AreEqual(RemovedPathsHandling.StopRun, o.RemovedPaths);
            Assert.AreEqual(@"Archive\Old", o.HistoricalPath);
        }
    }
}
