using System.Collections.Generic;
using System.Linq;
using Microsoft.VisualStudio.TestTools.UnitTesting;
using MigrationTools.DataContracts;

namespace MigrationTools.Processors.Tests
{
    [TestClass]
    public class SelectWorkItemsByIdTests
    {
        private static List<WorkItemData> QueryResult() => new List<WorkItemData>
        {
            new WorkItemData { Id = "10" },
            new WorkItemData { Id = "11" },
            new WorkItemData { Id = "12" },
        };

        [TestMethod, TestCategory("L0")]
        public void SelectWorkItemsById_KeepsOnlyListedIds_InQueryOrder()
        {
            var selected = TfsWorkItemMigrationProcessor.SelectWorkItemsById(QueryResult(), new List<int> { 12, 10 }, out var notFound);

            CollectionAssert.AreEqual(new[] { "10", "12" }, selected.Select(w => w.Id).ToArray());
            Assert.AreEqual(0, notFound.Count);
        }

        [TestMethod, TestCategory("L0")]
        public void SelectWorkItemsById_ReportsListedIdsTheQueryDidNotReturn()
        {
            var selected = TfsWorkItemMigrationProcessor.SelectWorkItemsById(QueryResult(), new List<int> { 11, 99, 99 }, out var notFound);

            CollectionAssert.AreEqual(new[] { "11" }, selected.Select(w => w.Id).ToArray());
            CollectionAssert.AreEqual(new[] { 99 }, notFound);
        }

        [TestMethod, TestCategory("L0")]
        public void SelectWorkItemsById_NullIds_KeepsWholeQueryResult()
        {
            var selected = TfsWorkItemMigrationProcessor.SelectWorkItemsById(QueryResult(), null, out var notFound);

            CollectionAssert.AreEqual(new[] { "10", "11", "12" }, selected.Select(w => w.Id).ToArray());
            Assert.AreEqual(0, notFound.Count);
        }

        [TestMethod, TestCategory("L0")]
        public void SelectWorkItemsById_EmptyIds_KeepsWholeQueryResult()
        {
            var selected = TfsWorkItemMigrationProcessor.SelectWorkItemsById(QueryResult(), new List<int>(), out var notFound);

            CollectionAssert.AreEqual(new[] { "10", "11", "12" }, selected.Select(w => w.Id).ToArray());
            Assert.AreEqual(0, notFound.Count);
        }

        [TestMethod, TestCategory("L0")]
        public void SelectWorkItemsById_NoneFound_ReturnsEmpty()
        {
            var selected = TfsWorkItemMigrationProcessor.SelectWorkItemsById(QueryResult(), new List<int> { 1, 2 }, out var notFound);

            Assert.AreEqual(0, selected.Count);
            CollectionAssert.AreEqual(new[] { 1, 2 }, notFound);
        }
    }
}
