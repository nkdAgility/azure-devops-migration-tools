using System;
using System.IO;
using System.Linq;
using Microsoft.VisualStudio.TestTools.UnitTesting;
using MigrationTools.Processors;
using MigrationTools.Services;

namespace MigrationTools.Tests.Processors
{
    [TestClass]
    public class RevisionStateTests
    {
        [TestMethod, TestCategory("L0")]
        public void Matches_SameState_DoesNotRunTheFieldMaps()
        {
            var mapped = false;
            Assert.IsTrue(RevisionState.Matches("Active", "Active", () => { mapped = true; return "Resolved"; }));
            Assert.IsFalse(mapped, "an in-sync revision must not read the source again");
        }

        [TestMethod, TestCategory("L0")]
        public void Matches_StateTheFieldMapsGive_Passes()
        {
            Assert.IsTrue(RevisionState.Matches("Active", "Resolved", () => "Resolved"));
        }

        [TestMethod, TestCategory("L0")]
        public void Matches_StateNoMapGives_Fails()
        {
            Assert.IsFalse(RevisionState.Matches("Active", "Closed", () => "Resolved"));
        }

        [TestMethod, TestCategory("L0")]
        public void Matches_NoMapChangesState_WrongStateStillFails()
        {
            Assert.IsFalse(RevisionState.Matches("Active", "Resolved", () => "Active"));
        }

        [TestMethod, TestCategory("L0")]
        public void ReviewLog_Muted_RecordsAndMarksNothing()
        {
            var folder = Path.Combine(Path.GetTempPath(), "amt-3404-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(folder);
            try
            {
                using (var log = new WorkItemReviewLog(folder))
                {
                    using (log.BeginItem("12", "Bug", 3))
                    {
                        using (log.Mute())
                        {
                            log.MarkFieldMapRan("Field map M (a b)");
                            log.Record(WorkItemReviewCategory.FieldMapFailed, true, "Field map M (a b) failed: boom", "fix");
                        }
                        log.Record(WorkItemReviewCategory.Failed, "after", "fix");
                    }
                    var entries = WorkItemReviewLog.ReadEntries(log.FilePath).ToList();
                    Assert.AreEqual(1, entries.Count, "only the entry written after the mute ends");
                    Assert.AreEqual("after", entries[0].Reason);
                }
            }
            finally
            {
                Directory.Delete(folder, true);
            }
        }
    }
}
