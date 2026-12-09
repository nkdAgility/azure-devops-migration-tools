using System.Linq;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace MigrationTools.Processors.Tests
{
    [TestClass]
    public class EmbeddedHtmlToolSwitchesTests
    {
        [TestMethod, TestCategory("L0")]
        public void Runs_WhenToolEnabledAndFixHtmlAttachmentLinksTrue_IsTrue()
        {
            Assert.IsTrue(EmbeddedHtmlToolSwitches.Runs(fixHtmlAttachmentLinks: true, toolEnabled: true));
        }

        [TestMethod, TestCategory("L0")]
        public void Runs_WhenToolDisabled_IsFalse()
        {
            Assert.IsFalse(EmbeddedHtmlToolSwitches.Runs(fixHtmlAttachmentLinks: true, toolEnabled: false));
        }

        [TestMethod, TestCategory("L0")]
        public void Runs_WhenFixHtmlAttachmentLinksFalse_IsFalse()
        {
            Assert.IsFalse(EmbeddedHtmlToolSwitches.Runs(fixHtmlAttachmentLinks: false, toolEnabled: true));
        }

        [TestMethod, TestCategory("L0")]
        public void Warnings_WhenBothToolsRun_IsEmpty()
        {
            Assert.AreEqual(0, EmbeddedHtmlToolSwitches.Warnings(imagesRun: true, linksRun: true, hasFixHtmlAttachmentLinks: true).Count);
        }

        [TestMethod, TestCategory("L0")]
        public void Warnings_WhenImagesToolDoesNotRun_WarnsImagesStayAtSource()
        {
            var warnings = EmbeddedHtmlToolSwitches.Warnings(imagesRun: false, linksRun: true, hasFixHtmlAttachmentLinks: true);

            Assert.AreEqual(1, warnings.Count);
            StringAssert.StartsWith(warnings[0], "Embedded images will not be migrated");
            StringAssert.Contains(warnings[0], "FixHtmlAttachmentLinks");
        }

        [TestMethod, TestCategory("L0")]
        public void Warnings_WhenLinksToolDoesNotRun_WarnsMentionsStayAtSource()
        {
            var warnings = EmbeddedHtmlToolSwitches.Warnings(imagesRun: true, linksRun: false, hasFixHtmlAttachmentLinks: true);

            Assert.AreEqual(1, warnings.Count);
            StringAssert.StartsWith(warnings[0], "Embedded mention links will not be fixed");
        }

        [TestMethod, TestCategory("L0")]
        public void Warnings_ForProcessorWithoutFixHtmlAttachmentLinks_DoesNotNameTheOption()
        {
            var warnings = EmbeddedHtmlToolSwitches.Warnings(imagesRun: false, linksRun: false, hasFixHtmlAttachmentLinks: false);

            Assert.AreEqual(2, warnings.Count);
            Assert.IsFalse(warnings.Any(w => w.Contains("FixHtmlAttachmentLinks")));
        }
    }
}
