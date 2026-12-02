using System;
using System.Threading;
using Microsoft.VisualStudio.TestTools.UnitTesting;
using MigrationTools.Clients;
using MigrationTools.Exceptions;

namespace MigrationTools.Tests.Clients
{
    [TestClass]
    public class WorkItemStoreSetupGuardTests
    {
        private static readonly TimeSpan Tick = TimeSpan.FromMilliseconds(20);

        [TestMethod, TestCategory("L0")]
        public void Run_StoreConnects_ReturnsStore()
        {
            var store = WorkItemStoreSetupGuard.Run(() => "store", "https://dev.azure.com/org", TimeSpan.FromSeconds(5), 100, Tick, () => 0);
            Assert.AreEqual("store", store);
        }

        [TestMethod, TestCategory("L0")]
        public void Run_SetupPassesTimeLimit_StopsNamingTheOrganisation()
        {
            using var release = new ManualResetEventSlim();
            var ex = Assert.ThrowsExactly<MigrationRunStoppedException>(() =>
                WorkItemStoreSetupGuard.Run(() => { release.Wait(); return "store"; }, "https://dev.azure.com/org", TimeSpan.FromMilliseconds(100), long.MaxValue, Tick, () => 0));
            release.Set();
            StringAssert.Contains(ex.Message, "https://dev.azure.com/org");
            StringAssert.Contains(ex.Message, "did not finish within");
            StringAssert.Contains(ex.Message, "project metadata");
        }

        [TestMethod, TestCategory("L0")]
        public void Run_CacheGrowsPastLimit_StopsBeforeTimeLimit()
        {
            using var release = new ManualResetEventSlim();
            long size = 0;
            var ex = Assert.ThrowsExactly<MigrationRunStoppedException>(() =>
                WorkItemStoreSetupGuard.Run(() => { release.Wait(); return "store"; }, "https://dev.azure.com/org", TimeSpan.FromMinutes(5), 1000, Tick, () => Interlocked.Add(ref size, 600)));
            release.Set();
            StringAssert.Contains(ex.Message, "https://dev.azure.com/org");
            StringAssert.Contains(ex.Message, "cache");
        }

        [TestMethod, TestCategory("L0")]
        public void Run_StoreThrows_SameExceptionSurfaces()
        {
            Assert.ThrowsExactly<InvalidOperationException>(() =>
                WorkItemStoreSetupGuard.Run<string>(() => throw new InvalidOperationException("boom"), "org", TimeSpan.FromSeconds(5), 100, Tick, () => 0));
        }
    }
}
