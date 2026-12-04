using System;
using System.Collections.Generic;
using System.IO;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.TeamFoundation.Client;
using Microsoft.VisualStudio.TestTools.UnitTesting;
using MigrationTools.Clients;

namespace MigrationTools.Tests.Clients
{
    [TestClass]
    [DoNotParallelize]
    public class ObjectModelCacheLocationTests
    {
        private string _saved;
        private string _folder;

        [TestInitialize]
        public void SaveState()
        {
            _saved = ObjectModelCacheLocation.OverrideFolder;
            _folder = Path.Combine(Path.GetTempPath(), "amt-cache-test-" + Guid.NewGuid().ToString("N").Substring(0, 8));
        }

        [TestCleanup]
        public void RestoreState()
        {
            ObjectModelCacheLocation.Reset();
            if (_saved != null) { ObjectModelCacheLocation.Apply(_saved); }
            if (Directory.Exists(_folder)) { Directory.Delete(_folder, true); }
        }

        [TestMethod, TestCategory("L0")]
        public void Apply_Unset_UsesSharedFolder()
        {
            ObjectModelCacheLocation.Reset();

            ObjectModelCacheLocation.Apply((string)null);

            Assert.IsNull(ObjectModelCacheLocation.OverrideFolder);
            StringAssert.EndsWith(TfsConnection.ClientSettingsDirectory, Path.Combine("Azure DevOps", "11.0"));
            Assert.AreEqual(ObjectModelCacheLocation.SharedFolder, ObjectModelStepGuard.CacheFolder);
        }

        [TestMethod, TestCategory("L0")]
        public void Apply_Set_MovesClientFolderAndWatchdog()
        {
            ObjectModelCacheLocation.Apply(_folder);

            Assert.AreEqual(_folder, TfsConnection.ClientSettingsDirectory);
            Assert.AreEqual(Path.Combine(_folder, "Cache"), TfsConnection.ClientCacheDirectory);
            Assert.AreEqual(_folder, ObjectModelStepGuard.CacheFolder);
            Assert.IsTrue(Directory.Exists(_folder));
        }

        [TestMethod, TestCategory("L0")]
        public void Apply_FolderCannotBeCreated_FailsNamingTheSetting()
        {
            Directory.CreateDirectory(_folder);
            var file = Path.Combine(_folder, "a-file");
            File.WriteAllText(file, "x");

            var ex = Assert.ThrowsExactly<InvalidOperationException>(() => ObjectModelCacheLocation.Apply(Path.Combine(file, "cache")));

            StringAssert.Contains(ex.Message, ObjectModelCacheLocation.SettingKey);
        }

        [TestMethod, TestCategory("L0")]
        public void ServiceRegistration_AppliesSettingBeforeAnyConnection()
        {
            ObjectModelCacheLocation.Reset();
            var configuration = new ConfigurationBuilder()
                .AddInMemoryCollection(new Dictionary<string, string> { [ObjectModelCacheLocation.SettingKey] = _folder })
                .Build();

            new ServiceCollection().AddMigrationToolServicesForClientAzureDevOpsObjectModel(configuration);

            Assert.AreEqual(_folder, TfsConnection.ClientSettingsDirectory);
        }

        [TestMethod, TestCategory("L0")]
        public void Watchdog_OtherProcessGrowsSharedFolder_DoesNotCountWhenSet()
        {
            ObjectModelCacheLocation.Apply(_folder);
            long ownSize = 0;

            var result = ObjectModelStepGuard.Run("step", "org", () => "done", TimeSpan.FromSeconds(5), 100, TimeSpan.FromMilliseconds(20),
                () => ObjectModelStepGuard.CacheFolder == _folder ? ownSize : long.MaxValue);

            Assert.AreEqual("done", result);
        }
    }
}
