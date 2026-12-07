using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.RegularExpressions;

namespace MigrationTools.Processors
{
    public static class AttachmentDiff
    {
        /// <summary>Azure DevOps keeps at most this many characters of an attachment comment.</summary>
        public const int MaxCommentLength = 255;

        private static readonly Regex OriginalIdMarker = new Regex(@"\[originalId:\d+\]", RegexOptions.Compiled);

        /// <summary>
        /// The name an attachment is saved under on the target: the source name with every character Windows does not
        /// allow in a file name replaced by '_', because the file is downloaded to disk before it is attached.
        /// </summary>
        public static string SafeFileName(string name)
            => string.Join("_", (name ?? string.Empty).Split(Path.GetInvalidFileNameChars()));

        /// <summary>
        /// The comment a migrated attachment is saved with: the source comment without any earlier markers, followed by
        /// this source file's [originalId:N] marker, or without the marker when both do not fit.
        /// </summary>
        public static string StoredComment(string sourceComment, int sourceId)
        {
            string marker = RevisionArtifactDiff.AttachmentOriginalIdMarker(sourceId);
            if (string.IsNullOrEmpty(sourceComment))
            {
                return marker;
            }
            string original = StripMarkers(sourceComment);
            string withMarker = original + " " + marker;
            return withMarker.Length > MaxCommentLength ? original : withMarker;
        }

        /// <summary>
        /// Whether a target attachment is the migrated copy of a source attachment (#3424). Its [originalId:N] marker
        /// decides, whatever its name. Without the marker (a long comment, or a target from an older version) it is
        /// the same file when its name is the source name or its saved form and its comment is the source comment.
        /// </summary>
        public static bool IsSameFile(int sourceId, string sourceName, string sourceComment, string targetName, string targetComment)
        {
            string marker = RevisionArtifactDiff.AttachmentOriginalIdMarker(sourceId);
            if ((targetComment ?? string.Empty).Contains(marker))
            {
                return true;
            }
            if (!SameName(sourceName, targetName))
            {
                return false;
            }
            string target = targetComment ?? string.Empty;
            return target.Equals(sourceComment ?? string.Empty, StringComparison.OrdinalIgnoreCase)
                || target.Equals(StripMarkers(sourceComment), StringComparison.OrdinalIgnoreCase);
        }

        /// <summary>
        /// The first source attachment, by name and size, that the target does not have as often as the source (#3299).
        /// A target name in the saved form of the source name counts (#3424).
        /// </summary>
        /// <returns>The attachment's name, or null when the target has them all.</returns>
        public static string FirstMissing(IEnumerable<(string Name, long Length)> source, IEnumerable<(string Name, long Length)> target)
        {
            var available = target
                .GroupBy(a => (Name: Key(a.Name), a.Length))
                .ToDictionary(g => g.Key, g => g.Count());
            foreach (var attachment in source)
            {
                var key = (Name: Key(attachment.Name), attachment.Length);
                if (!available.TryGetValue(key, out var count) || count == 0)
                {
                    return attachment.Name ?? string.Empty;
                }
                available[key] = count - 1;
            }
            return null;
        }

        private static string Key(string name) => name == null ? null : SafeFileName(name).ToLowerInvariant();

        private static bool SameName(string sourceName, string targetName)
            => string.Equals(targetName, sourceName, StringComparison.OrdinalIgnoreCase)
            || string.Equals(targetName, SafeFileName(sourceName), StringComparison.OrdinalIgnoreCase);

        private static string StripMarkers(string comment)
            => OriginalIdMarker.Replace(comment ?? string.Empty, string.Empty).Trim();
    }
}
