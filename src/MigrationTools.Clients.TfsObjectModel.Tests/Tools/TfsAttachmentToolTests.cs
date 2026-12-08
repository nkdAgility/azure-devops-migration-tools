using System;
using System.IO;
using Microsoft.VisualStudio.TestTools.UnitTesting;
using MigrationTools.Tools;

namespace MigrationTools.Tests.Tools
{
    [TestClass]
    public class TfsAttachmentToolTests
    {
        private const string Folder = @"c:\temp\WorkItemAttachmentExport\75867\31106786";

        private static string LongName(int length, string extension = ".msg") => new string('L', length - extension.Length) + extension;

        [TestMethod, TestCategory("L0")]
        public void GetExportFilePath_ShortPath_IsUnchanged()
        {
            Assert.AreEqual(Path.Combine(Folder, "mail.msg"), TfsAttachmentTool.GetExportFilePath(Folder, "mail.msg"));
        }

        [TestMethod, TestCategory("L0")]
        public void GetExportFilePath_PathJustUnderLimit_IsUnchanged()
        {
            string name = LongName(TfsAttachmentTool.MaxPath - 1 - Folder.Length - 1);
            string path = TfsAttachmentTool.GetExportFilePath(Folder, name);
            Assert.AreEqual(TfsAttachmentTool.MaxPath - 1, path.Length);
            Assert.IsFalse(path.StartsWith(@"\\?\", StringComparison.Ordinal));
        }

        [TestMethod, TestCategory("L0")]
        public void GetExportFilePath_PathOverLimit_KeepsFullNameInExtendedLengthForm()
        {
            string name = LongName(234);
            string path = TfsAttachmentTool.GetExportFilePath(Folder, name);
            Assert.AreEqual(@"\\?\" + Path.Combine(Folder, name), path);
            Assert.AreEqual(name, Path.GetFileName(path));
        }

        [TestMethod, TestCategory("L0")]
        public void GetExportFilePath_UncPathOverLimit_UsesUncExtendedLengthForm()
        {
            string name = LongName(234);
            string path = TfsAttachmentTool.GetExportFilePath(@"\\server\share\export\1\2", name);
            Assert.AreEqual(@"\\?\UNC\server\share\export\1\2\" + name, path);
        }

        [TestMethod, TestCategory("L0")]
        public void GetExportFilePath_NameOverFileSystemLimit_Throws()
        {
            Assert.ThrowsExactly<PathTooLongException>(() => TfsAttachmentTool.GetExportFilePath(Folder, LongName(TfsAttachmentTool.MaxFileNameLength + 1)));
        }

        [TestMethod, TestCategory("L1")]
        public void GetExportFilePath_PathOverLimit_FileCanBeWrittenAndReadBack()
        {
            string folder = Path.Combine(Path.GetTempPath(), "amt3405-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(folder);
            try
            {
                string source = Path.Combine(folder, "source.msg");
                File.WriteAllText(source, "attachment");
                string name = LongName(Math.Max(TfsAttachmentTool.MaxPath - folder.Length, 10) + 5);
                string path = TfsAttachmentTool.GetExportFilePath(folder, name);

                File.Copy(source, path, true);

                Assert.IsTrue(File.Exists(path));
                Assert.AreEqual("attachment", File.ReadAllText(path));
                Assert.AreEqual(name, new FileInfo(path).Name);

                Directory.Delete(TfsAttachmentTool.ToExtendedLengthPath(folder), true);
                Assert.IsFalse(Directory.Exists(folder));
            }
            finally
            {
                if (Directory.Exists(folder)) Directory.Delete(@"\\?\" + folder, true);
            }
        }
    }
}
