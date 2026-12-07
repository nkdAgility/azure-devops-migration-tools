using Microsoft.VisualStudio.TestTools.UnitTesting;
using MigrationTools.Processors;

namespace MigrationTools.Tests.Processors
{
    /// <summary>
    /// #3424: an attachment already on the target must be recognised, or it is added again and the save can fail
    /// with TF237137 "File attachment already exists".
    /// </summary>
    [TestClass]
    public class AttachmentMatchTests
    {
        [TestMethod, TestCategory("L0")]
        public void IsSameFile_MarkerOnTarget_Matches()
        {
            Assert.IsTrue(AttachmentDiff.IsSameFile(42, "a.png", "", "a.png", "[originalId:42]"));
        }

        [TestMethod, TestCategory("L0")]
        public void IsSameFile_NameSavedInSafeForm_MatchesByMarker()
        {
            Assert.IsTrue(AttachmentDiff.IsSameFile(42, "notes?v1.txt", "", "notes_v1.txt", "[originalId:42]"));
        }

        [TestMethod, TestCategory("L0")]
        public void IsSameFile_NameSavedInSafeFormWithoutMarker_MatchesByNameAndComment()
        {
            Assert.IsTrue(AttachmentDiff.IsSameFile(42, "notes?v1.txt", "spec", "NOTES_V1.txt", "spec"));
        }

        [TestMethod, TestCategory("L0")]
        public void IsSameFile_LongCommentStoredWithoutMarker_MatchesByNameAndStoredComment()
        {
            string source = "[originalId:7] " + new string('x', 250);
            string stored = new string('x', 250);
            Assert.IsTrue(AttachmentDiff.IsSameFile(42, "a.png", source, "a.png", stored));
        }

        [TestMethod, TestCategory("L0")]
        public void IsSameFile_NullComments_DoNotThrow()
        {
            Assert.IsTrue(AttachmentDiff.IsSameFile(42, "a.png", null, "a.png", null));
            Assert.IsFalse(AttachmentDiff.IsSameFile(42, "a.png", null, "b.png", null));
        }

        [TestMethod, TestCategory("L0")]
        public void IsSameFile_DifferentFileWithSameName_DoesNotMatch()
        {
            Assert.IsFalse(AttachmentDiff.IsSameFile(42, "a.png", "", "a.png", "[originalId:43]"));
        }

        [TestMethod, TestCategory("L0")]
        public void IsSameFile_MarkerForLongerId_DoesNotMatch()
        {
            Assert.IsFalse(AttachmentDiff.IsSameFile(4, "a.png", "", "b.png", "[originalId:42]"));
        }

        [TestMethod, TestCategory("L0")]
        public void StoredComment_FitsWithMarker_KeepsMarker()
        {
            Assert.AreEqual("spec [originalId:42]", AttachmentDiff.StoredComment("spec [originalId:7]", 42));
            Assert.AreEqual("[originalId:42]", AttachmentDiff.StoredComment("", 42));
            Assert.AreEqual("[originalId:42]", AttachmentDiff.StoredComment(null, 42));
        }

        [TestMethod, TestCategory("L0")]
        public void SafeFileName_ReplacesCharactersWindowsDoesNotAllow()
        {
            Assert.AreEqual("notes_v1.txt", AttachmentDiff.SafeFileName("notes?v1.txt"));
        }

        [TestMethod, TestCategory("L0")]
        public void FirstMissing_TargetHoldsSafeName_Null()
        {
            Assert.IsNull(AttachmentDiff.FirstMissing(new[] { ("notes?v1.txt", 15L) }, new[] { ("notes_v1.txt", 15L) }));
        }
    }
}
