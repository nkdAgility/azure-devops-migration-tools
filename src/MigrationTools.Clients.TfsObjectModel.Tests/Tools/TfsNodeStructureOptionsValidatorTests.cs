using System.Linq;
using Microsoft.Extensions.Options;
using Microsoft.VisualStudio.TestTools.UnitTesting;
using MigrationTools.Tools;

namespace MigrationTools.Tests.Tools
{
    /// <summary>#3509: HistoricalPath must be a path Azure DevOps accepts as node names.</summary>
    [TestClass, TestCategory("L0")]
    public class TfsNodeStructureOptionsValidatorTests
    {
        private static ValidateOptionsResult Validate(string historicalPath, RemovedPathsHandling handling = RemovedPathsHandling.PlaceUnderHistorical) =>
            new TfsNodeStructureToolOptionsValidator().Validate(null, new TfsNodeStructureToolOptions { HistoricalPath = historicalPath, RemovedPaths = handling });

        [TestMethod, TestCategory("L0")]
        public void DefaultOptions_AreValid()
        {
            Assert.IsTrue(new TfsNodeStructureToolOptionsValidator().Validate(null, new TfsNodeStructureToolOptions()).Succeeded);
            Assert.AreEqual("Historical", new TfsNodeStructureToolOptions().HistoricalPath);
            Assert.AreEqual(RemovedPathsHandling.PlaceUnderHistorical, new TfsNodeStructureToolOptions().RemovedPaths);
        }

        [TestMethod, TestCategory("L0")]
        [DataRow("Historical")]
        [DataRow(@"Archive\Before2025")]
        [DataRow("Old Team 1")]
        public void HistoricalPath_Valid_Accepted(string path) => Assert.IsTrue(Validate(path).Succeeded, path);

        [TestMethod, TestCategory("L0")]
        [DataRow("")]
        [DataRow("   ")]
        [DataRow(null)]
        [DataRow(@"\Historical")]
        [DataRow(@"Historical\")]
        [DataRow(@"A\\B")]
        [DataRow(".")]
        [DataRow("..")]
        [DataRow(@"A\..")]
        [DataRow("PRN")]
        [DataRow("aux")]
        [DataRow("NUL")]
        [DataRow("CON")]
        [DataRow("COM1")]
        [DataRow("COM10")]
        [DataRow("LPT9")]
        [DataRow("a/b")]
        [DataRow("a:b")]
        [DataRow("a*b")]
        [DataRow("a?b")]
        [DataRow("a\"b")]
        [DataRow("a<b")]
        [DataRow("a>b")]
        [DataRow("a|b")]
        [DataRow("a#b")]
        [DataRow("a$b")]
        [DataRow("a&b")]
        [DataRow("a+b")]
        [DataRow("a\tb")]
        public void HistoricalPath_Invalid_Rejected(string path)
        {
            var result = Validate(path);
            Assert.IsTrue(result.Failed, $"'{path}' should be rejected");
            StringAssert.Contains(result.FailureMessage, "HistoricalPath");
        }

        [TestMethod, TestCategory("L0")]
        public void HistoricalPath_SegmentOver255Characters_Rejected()
        {
            Assert.IsTrue(Validate(new string('a', 255)).Succeeded);
            Assert.IsTrue(Validate(new string('a', 256)).Failed);
        }

        [TestMethod, TestCategory("L0")]
        public void HistoricalPath_TooManyLevels_Rejected()
        {
            // Azure DevOps allows 14 levels: project, Area or Iteration, HistoricalPath, and at least one source level.
            string Levels(int n) => string.Join("\\", Enumerable.Repeat("x", n));
            Assert.IsTrue(Validate(Levels(11)).Succeeded);
            Assert.IsTrue(Validate(Levels(12)).Failed);
        }

        [TestMethod, TestCategory("L0")]
        public void StopRun_InvalidHistoricalPath_NotChecked()
        {
            Assert.IsTrue(Validate("a/b", RemovedPathsHandling.StopRun).Succeeded);
        }
    }
}
