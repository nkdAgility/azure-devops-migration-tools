using System;
using System.IO;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging.Abstractions;
using Microsoft.VisualStudio.TestTools.UnitTesting;
using MigrationTools.Services.Shadows;
using MigrationTools.Tools;

namespace MigrationTools.Tests.Tools
{
    [TestClass]
    public class TfsAttachmentToolExportFolderTests
    {
        private string _basePath;

        [TestInitialize]
        public void Setup()
        {
            _basePath = Path.Combine(Path.GetTempPath(), "amt-att-" + Guid.NewGuid().ToString("N").Substring(0, 8));
            Directory.CreateDirectory(_basePath);
        }

        [TestCleanup]
        public void Cleanup()
        {
            try { Directory.Delete(_basePath, true); } catch (IOException) { }
        }

        private TfsAttachmentTool CreateTool()
        {
            var options = Microsoft.Extensions.Options.Options.Create(new TfsAttachmentToolOptions { ExportBasePath = _basePath });
            return new TfsAttachmentTool(options, new ServiceCollection().BuildServiceProvider(), NullLogger<TfsAttachmentTool>.Instance, new TelemetryLoggerFake());
        }

        [TestMethod, TestCategory("L0")]
        public void PrepareExportFolder_NoEarlierFolder_ReturnsEmptyFolderForTheWorkItem()
        {
            string folder = CreateTool().PrepareExportFolder(969);

            Assert.AreEqual(Path.Combine(_basePath, "969"), folder);
            Assert.IsTrue(Directory.Exists(folder));
            Assert.IsEmpty(Directory.GetFileSystemEntries(folder));
        }

        [TestMethod, TestCategory("L0")]
        public void PrepareExportFolder_EarlierFolderHasLockedFile_ReturnsAnEmptyFolderInsteadOfThrowing()
        {
            string oldFolder = Path.Combine(_basePath, "969");
            string lockedFile = Path.Combine(oldFolder, "1", "Issue-969.zip");
            Directory.CreateDirectory(Path.GetDirectoryName(lockedFile));
            using (new FileStream(lockedFile, FileMode.Create, FileAccess.ReadWrite, FileShare.None))
            {
                string folder = CreateTool().PrepareExportFolder(969);

                Assert.IsTrue(Directory.Exists(folder));
                Assert.AreNotEqual(oldFolder, folder);
                Assert.IsEmpty(Directory.GetFileSystemEntries(folder));
            }
        }

        [TestMethod, TestCategory("L0")]
        public void PrepareExportFolder_CalledTwiceWhileLocked_ReturnsADifferentFolderEachTime()
        {
            string lockedFile = Path.Combine(_basePath, "969", "1", "Issue-969.zip");
            Directory.CreateDirectory(Path.GetDirectoryName(lockedFile));
            using (new FileStream(lockedFile, FileMode.Create, FileAccess.ReadWrite, FileShare.None))
            {
                var tool = CreateTool();
                string first = tool.PrepareExportFolder(969);
                File.WriteAllText(Path.Combine(first, "stale.txt"), "x");
                string second = tool.PrepareExportFolder(969);

                Assert.AreNotEqual(first, second);
                Assert.IsEmpty(Directory.GetFileSystemEntries(second));
            }
        }
    }
}
