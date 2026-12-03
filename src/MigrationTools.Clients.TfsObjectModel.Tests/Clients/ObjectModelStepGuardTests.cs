using System;
using System.Threading;
using Microsoft.VisualStudio.TestTools.UnitTesting;
using MigrationTools.Clients;
using MigrationTools.Exceptions;

namespace MigrationTools.Tests.Clients
{
    [TestClass]
    public class ObjectModelStepGuardTests
    {
        private static readonly TimeSpan Tick = TimeSpan.FromMilliseconds(20);

        [TestMethod, TestCategory("L0")]
        public void Run_NodeMigrationPastTimeLimit_StopsNamingTheStep()
        {
            using var release = new ManualResetEventSlim();
            var ex = Assert.ThrowsExactly<MigrationRunStoppedException>(() =>
                ObjectModelStepGuard.Run("Node structure migration", "https://dev.azure.com/org", () => { release.Wait(); return 0; }, TimeSpan.FromMilliseconds(100), long.MaxValue, Tick, () => 0));
            release.Set();
            StringAssert.Contains(ex.Message, "Node structure migration");
            StringAssert.Contains(ex.Message, "did not finish within");
        }

        [TestMethod, TestCategory("L0")]
        public void Run_RefreshCacheGrowsPastLimit_StopsNamingTheStep()
        {
            using var release = new ManualResetEventSlim();
            long size = 0;
            var ex = Assert.ThrowsExactly<MigrationRunStoppedException>(() =>
                ObjectModelStepGuard.Run("Work item store refresh", "https://dev.azure.com/org", () => { release.Wait(); return 0; }, TimeSpan.FromMinutes(5), 1000, Tick, () => Interlocked.Add(ref size, 600)));
            release.Set();
            StringAssert.Contains(ex.Message, "Work item store refresh");
            StringAssert.Contains(ex.Message, "cache");
        }

        [TestMethod, TestCategory("L0")]
        public void Run_StepFinishes_ReturnsItsResult()
        {
            Assert.AreEqual(42, ObjectModelStepGuard.Run("Node structure migration", "org", () => 42, TimeSpan.FromSeconds(5), 100, Tick, () => 0));
        }
    }
}
