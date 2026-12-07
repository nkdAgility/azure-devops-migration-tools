using System;
using System.Linq;
using Microsoft.TeamFoundation.WorkItemTracking.Client;
using Microsoft.VisualStudio.TestTools.UnitTesting;
using MigrationTools.Processors;

namespace MigrationTools.Tests.Processors
{
    [TestClass]
    public class StateStampedFieldsTests
    {
        private static readonly DateTime Closed = new DateTime(2023, 5, 17, 9, 30, 0, DateTimeKind.Utc);

        [TestMethod, TestCategory("L0")]
        public void Fields_IncludeEveryStateStampedDateAndByField()
        {
            CollectionAssert.AreEquivalent(new[]
            {
                StateStampedFields.CommonActivatedDate, StateStampedFields.CommonResolvedDate, StateStampedFields.CommonStateChangeDate,
                StateStampedFields.CommonActivatedBy, StateStampedFields.CommonResolvedBy, StateStampedFields.CommonClosedBy
            }, StateStampedFields.Fields.ToList());
        }

        [TestMethod, TestCategory("L0")]
        public void FieldsOnType_NewTypeWithoutResolvedFields_DoesNotExpectThem()
        {
            var newType = new[] { StateStampedFields.CommonClosedDate, StateStampedFields.CommonActivatedDate, StateStampedFields.CommonStateChangeDate };

            var fields = StateStampedFields.FieldsOnType(newType.Contains);

            CollectionAssert.AreEquivalent(newType, fields.ToList());
            CollectionAssert.DoesNotContain(fields.ToList(), StateStampedFields.CommonResolvedDate);
            CollectionAssert.DoesNotContain(fields.ToList(), StateStampedFields.CommonResolvedBy);
        }

        [TestMethod, TestCategory("L0")]
        public void FieldsOnType_NewTypeWithAFieldTheOldTypeLacked_ExpectsIt()
        {
            var newType = new[] { StateStampedFields.SystemClosedDate, StateStampedFields.CommonResolvedDate, StateStampedFields.CommonResolvedBy };

            var fields = StateStampedFields.FieldsOnType(newType.Contains);

            CollectionAssert.AreEquivalent(newType, fields.ToList());
        }

        [TestMethod, TestCategory("L0")]
        public void FieldsOnType_BothClosedDates_PrefersCommon()
        {
            var fields = StateStampedFields.FieldsOnType(new[] { StateStampedFields.CommonClosedDate, StateStampedFields.SystemClosedDate }.Contains);

            CollectionAssert.AreEqual(new[] { StateStampedFields.CommonClosedDate }, fields.ToList());
        }

        [TestMethod, TestCategory("L0")]
        public void NotSavedMessage_Correction_NamesTheSaveTypeStateAndProcess()
        {
            var message = StateStampedFields.NotSavedMessage(37, StateStampedSave.Correction, "Bug", "Done", "'Scrum' (system)",
                new[] { "Microsoft.VSTS.Common.ResolvedDate saved as '' but the source is '18.11.2026 09:08:07'" });

            Assert.AreEqual("target revision 37 was not saved with the source's state-stamped values in a re-run's correction of the current values (target type 'Bug', state 'Done', process 'Scrum' (system)): Microsoft.VSTS.Common.ResolvedDate saved as '' but the source is '18.11.2026 09:08:07'.", message);
        }

        [TestMethod, TestCategory("L0")]
        public void NotStoredMessage_ServerHoldsTheValues_DoesNotFail()
        {
            // The object model's copy read ResolvedDate as empty in Committed, but Azure DevOps stored it (#3403).
            var message = StateStampedFields.NotStoredMessage(3, 2, StateStampedSave.Replay, "Bug", "Committed", "p",
                new (string, object, object, IdentityMatch)[]
                {
                    ("Microsoft.VSTS.Common.ResolvedDate", "2026-12-07T10:00:00Z", "2026-12-07T10:00:00Z", IdentityMatch.Same),
                    ("Microsoft.VSTS.Common.ResolvedBy", "Ann", "Ann <ann@x>", IdentityMatch.Unproven),
                });

            Assert.IsNull(message);
        }

        [TestMethod, TestCategory("L0")]
        public void CopyDifferenceAlone_DoesNotFail_ServerDifferenceDoes()
        {
            // The object model's copy after the save reads ResolvedDate as empty in Committed.
            var copy = StateStampedFields.CopyDifferences(new (string, object, object, IdentityMatch)[]
            {
                ("Microsoft.VSTS.Common.ResolvedDate", "2026-12-07T10:00:00Z", null, IdentityMatch.Different),
            });
            Assert.AreEqual(1, copy.Count, "the copy's difference is reported for the log");

            // Azure DevOps stored the value: no failure.
            Assert.IsNull(StateStampedFields.NotStoredMessage(3, 2, StateStampedSave.Replay, "Bug", "Committed", "p",
                new (string, object, object, IdentityMatch)[] { ("Microsoft.VSTS.Common.ResolvedDate", "2026-12-07T10:00:00Z", "2026-12-07T10:00:00Z", IdentityMatch.Same) }));

            // Azure DevOps did not store it: the work item fails.
            Assert.IsNotNull(StateStampedFields.NotStoredMessage(3, 2, StateStampedSave.Replay, "Bug", "Committed", "p",
                new (string, object, object, IdentityMatch)[] { ("Microsoft.VSTS.Common.ResolvedDate", "2026-12-07T10:00:00Z", null, IdentityMatch.Different) }));
        }

        [TestMethod, TestCategory("L0")]
        public void NotStoredMessage_ServerLacksAValue_NamesTheSaveTypeStateAndProcess()
        {
            var message = StateStampedFields.NotStoredMessage(3, 2, StateStampedSave.Replay, "Bug", "Committed", "'Scrum' (system)",
                new (string, object, object, IdentityMatch)[]
                {
                    ("Microsoft.VSTS.Common.ResolvedDate", "2026-12-07T10:00:00Z", null, IdentityMatch.Different),
                    ("Microsoft.VSTS.Common.ResolvedBy", "Ann", "Ann", IdentityMatch.Same),
                });

            Assert.AreEqual("target revision 3 was not saved with the source's state-stamped values in the replay of a source revision (target type 'Bug', state 'Committed', process 'Scrum' (system)): Microsoft.VSTS.Common.ResolvedDate reads back from the server as '' but source revision 2 has '2026-12-07T10:00:00Z'.", message);
        }

        [TestMethod, TestCategory("L0")]
        public void NotSavedMessage_EachSave_IsNamed()
        {
            StringAssert.Contains(StateStampedFields.NotSavedMessage(1, StateStampedSave.Replay, "Bug", "Active", "p", new[] { "x" }), "in the replay of a source revision");
            StringAssert.Contains(StateStampedFields.NotSavedMessage(1, StateStampedSave.TypeChange, "Bug", "Active", "p", new[] { "x" }), "in the work item type change");
        }

        [TestMethod, TestCategory("L0")]
        public void NotSavedMessage_ProcessNotRead_SaysUnknown()
        {
            StringAssert.Contains(StateStampedFields.NotSavedMessage(4, StateStampedSave.Replay, "Bug", "Resolved", null, new[] { "x" }), "process unknown");
        }

        [TestMethod, TestCategory("L0")]
        public void SameValue_FieldTheNewTypeHasReadBackEmpty_StillDifferent()
        {
            // The type-change filter removes only fields the new type lacks; one it has that comes back empty still fails.
            Assert.IsFalse(StateStampedFields.SameValue(Closed, null));
            Assert.AreEqual(IdentityMatch.Different, StateStampedFields.CompareIdentity("Person A <a@example.com>", "", _ => null));
        }

        [TestMethod, TestCategory("L0")]
        public void IsCatchUpSave_SameAuthorOneSecondLater_True()
        {
            Assert.IsTrue(StateStampedFields.IsCatchUpSave(Closed, "Person A", Closed.AddSeconds(1), "Person A", replaysSourceRevision: false));
        }

        [TestMethod, TestCategory("L0")]
        public void IsCatchUpSave_RevisionReplaysASourceRevision_False()
        {
            Assert.IsFalse(StateStampedFields.IsCatchUpSave(Closed, "Person A", Closed.AddSeconds(1), "Person A", replaysSourceRevision: true));
        }

        [TestMethod, TestCategory("L0")]
        public void IsCatchUpSave_OtherAuthor_False()
        {
            Assert.IsFalse(StateStampedFields.IsCatchUpSave(Closed, "Person A", Closed.AddSeconds(1), "Migration", replaysSourceRevision: false));
        }

        [TestMethod, TestCategory("L0")]
        public void IsCatchUpSave_NotOneSecondLater_False()
        {
            Assert.IsFalse(StateStampedFields.IsCatchUpSave(Closed, "Person A", Closed.AddSeconds(2), "Person A", replaysSourceRevision: false));
            Assert.IsFalse(StateStampedFields.IsCatchUpSave(Closed, "Person A", Closed.AddMinutes(3), "Person A", replaysSourceRevision: false));
        }

        [TestMethod, TestCategory("L0")]
        public void IsCatchUpSave_LocalAndUtcDates_ComparedAsUtc()
        {
            Assert.IsTrue(StateStampedFields.IsCatchUpSave(Closed.ToLocalTime(), "Person A", Closed.AddSeconds(1), "person a", replaysSourceRevision: false));
        }

        private const string Mapped = "Person A <TENANT\\person-a@example.invalid>";

        private static System.Collections.Generic.IReadOnlyList<System.Collections.Generic.IReadOnlyCollection<string>> Accounts(params string[][] uniqueNames) => uniqueNames;

        [TestMethod, TestCategory("L0")]
        public void CompareIdentity_MappedValueAgainstBareDisplayNameOfTheSameAccount_IsSame()
        {
            // #3290: the mapping file gives 'Display <tenant\upn>'; the object model reads the target back as 'Display'.
            var match = StateStampedFields.CompareIdentity(Mapped, "Person A",
                name => name == "Person A" ? Accounts(new[] { "person-a@example.invalid" }) : null);
            Assert.AreEqual(IdentityMatch.Same, match);
        }

        [TestMethod, TestCategory("L0")]
        public void CompareIdentity_BareDisplayNameOfADifferentAccount_IsDifferent()
        {
            var match = StateStampedFields.CompareIdentity(Mapped, "Person B",
                name => Accounts(new[] { "person-b@example.invalid", "TENANT\\person-b@example.invalid" }));
            Assert.AreEqual(IdentityMatch.Different, match);
        }

        [TestMethod, TestCategory("L0")]
        public void CompareIdentity_SameDisplayNameButAnotherAccount_IsDifferent()
        {
            var match = StateStampedFields.CompareIdentity(Mapped, "Person A", name => Accounts(new[] { "someone-else@example.invalid" }));
            Assert.AreEqual(IdentityMatch.Different, match);
        }

        [TestMethod, TestCategory("L0")]
        public void CompareIdentity_AccountCannotBeRead_IsUnproven()
        {
            Assert.AreEqual(IdentityMatch.Unproven, StateStampedFields.CompareIdentity(Mapped, "Person A", name => null));
            Assert.AreEqual(IdentityMatch.Unproven, StateStampedFields.CompareIdentity(Mapped, "Person A", name => Accounts()));
        }

        [TestMethod, TestCategory("L0")]
        public void CompareIdentity_DisplayNameSharedByTheMappedAccountAndAnother_IsUnproven()
        {
            var match = StateStampedFields.CompareIdentity(Mapped, "Person A",
                name => Accounts(new[] { "person-a@example.invalid" }, new[] { "other@example.invalid" }));
            Assert.AreEqual(IdentityMatch.Unproven, match);
        }

        [TestMethod, TestCategory("L0")]
        public void CompareIdentity_BothQualifiedWithDifferentAccounts_IsDifferentWithoutALookup()
        {
            var match = StateStampedFields.CompareIdentity(Mapped, "Person A <TENANT\\other@example.invalid>",
                name => throw new AssertFailedException("no lookup expected"));
            Assert.AreEqual(IdentityMatch.Different, match);
        }

        [TestMethod, TestCategory("L0")]
        public void CompareIdentity_BothQualifiedSameUpnWithAndWithoutDomain_IsSame()
        {
            Assert.AreEqual(IdentityMatch.Same, StateStampedFields.CompareIdentity(Mapped, "Person A <person-a@example.invalid>", name => null));
        }

        [TestMethod, TestCategory("L0")]
        public void CompareIdentity_BareAccountAgainstBareDisplayName_ResolvesTheDisplayName()
        {
            Assert.AreEqual(IdentityMatch.Same, StateStampedFields.CompareIdentity("person-a@example.invalid", "Person A",
                name => name == "Person A" ? Accounts(new[] { "person-a@example.invalid" }) : null));
            Assert.AreEqual(IdentityMatch.Different, StateStampedFields.CompareIdentity("person-a@example.invalid", "Person B",
                name => Accounts(new[] { "person-b@example.invalid" })));
        }

        [TestMethod, TestCategory("L0")]
        public void CompareIdentity_AccountsOnBothSides_CompareWithoutALookup()
        {
            Func<string, System.Collections.Generic.IReadOnlyList<System.Collections.Generic.IReadOnlyCollection<string>>> noLookup =
                name => throw new AssertFailedException("no lookup expected");
            Assert.AreEqual(IdentityMatch.Same, StateStampedFields.CompareIdentity("person-a@example.invalid", "Person A <TENANT\\person-a@example.invalid>", noLookup));
            Assert.AreEqual(IdentityMatch.Different, StateStampedFields.CompareIdentity("DOMAINA\\person <DOMAINA\\person>", "Person <DOMAINB\\person>", noLookup));
            Assert.AreEqual(IdentityMatch.Same, StateStampedFields.CompareIdentity("TENANT\\person-a@example.invalid", "PERSON-A@example.invalid", noLookup));
        }

        [TestMethod, TestCategory("L0")]
        public void CompareIdentity_TwoDifferentBareAccounts_AreResolvedThroughTheLookup()
        {
            Assert.AreEqual(IdentityMatch.Same, StateStampedFields.CompareIdentity("person-a@example.invalid", "alias@example.invalid",
                name => name == "alias@example.invalid" ? Accounts(new[] { "person-a@example.invalid" }) : Accounts()));
            Assert.AreEqual(IdentityMatch.Different, StateStampedFields.CompareIdentity("person-a@example.invalid", "person-b@example.invalid", name => Accounts()));
            Assert.AreEqual(IdentityMatch.Different, StateStampedFields.CompareIdentity("person-a@example.invalid", "person-b@example.invalid",
                name => name == "person-b@example.invalid" ? Accounts(new[] { "person-b@example.invalid" }) : Accounts()));
            Assert.AreEqual(IdentityMatch.Unproven, StateStampedFields.CompareIdentity("person-a@example.invalid", "person-b@example.invalid", name => null));
        }

        [TestMethod, TestCategory("L0")]
        public void CompareIdentity_BareAccountsWhoseLookupsDisagree_IsUnproven()
        {
            // The saved value is also another account's display name, the expected value a display name of the saved account.
            var match = StateStampedFields.CompareIdentity("alias@example.invalid", "person-a@example.invalid",
                name => name == "person-a@example.invalid" ? Accounts(new[] { "person-b@example.invalid" })
                    : name == "alias@example.invalid" ? Accounts(new[] { "person-a@example.invalid" }) : Accounts());
            Assert.AreEqual(IdentityMatch.Unproven, match);
        }

        [TestMethod, TestCategory("L0")]
        public void CompareIdentity_BareAccountsWithTheSecondLookupUnavailable_IsUnproven()
        {
            var match = StateStampedFields.CompareIdentity("alias@example.invalid", "person@example.invalid",
                name => name == "person@example.invalid" ? Accounts(new[] { "other@example.invalid" }) : null);
            Assert.AreEqual(IdentityMatch.Unproven, match);
        }

        [TestMethod, TestCategory("L0")]
        public void CompareIdentity_EmailShapedValueAgainstAnotherAccount_IsResolvedThroughTheLookup()
        {
            // An account-shaped value may be a display name, so a difference is checked before it is reported.
            Assert.AreEqual(IdentityMatch.Same, StateStampedFields.CompareIdentity("Person A <person-a@example.invalid>", "alias@example.invalid",
                name => name == "alias@example.invalid" ? Accounts(new[] { "person-a@example.invalid" }) : null));
            Assert.AreEqual(IdentityMatch.Different, StateStampedFields.CompareIdentity("Person A <person-a@example.invalid>", "person-b@example.invalid", name => Accounts()));
            Assert.AreEqual(IdentityMatch.Different, StateStampedFields.CompareIdentity("person-a@example.invalid", "Person B <person-b@example.invalid>", name => Accounts()));
            Assert.AreEqual(IdentityMatch.Unproven, StateStampedFields.CompareIdentity("person-a@example.invalid", "Person B <person-b@example.invalid>", name => null));
        }

        [TestMethod, TestCategory("L0")]
        public void CompareIdentity_TwoDifferentBareDisplayNames_IsDifferentWithoutALookup()
        {
            Assert.AreEqual(IdentityMatch.Different, StateStampedFields.CompareIdentity("Person A", "Person B",
                name => throw new AssertFailedException("no lookup expected")));
        }

        [TestMethod, TestCategory("L0")]
        public void CompareIdentity_SourceEmptyTargetSet_IsDifferent()
        {
            Assert.AreEqual(IdentityMatch.Different, StateStampedFields.CompareIdentity(null, "Person A", name => Accounts(new[] { "x@example.invalid" })));
        }

        [TestMethod, TestCategory("L0")]
        public void SameUniqueName_DomainQualifiedUpnMatchesBareUpn_ButNotBareAccounts()
        {
            Assert.IsTrue(StateStampedFields.SameUniqueName("TENANT\\person-a@example.invalid", "PERSON-A@example.invalid"));
            Assert.IsFalse(StateStampedFields.SameUniqueName("DOMAINA\\person", "DOMAINB\\person"));
        }

        [TestMethod, TestCategory("L0")]
        public void SameValue_SameInstantInAnotherKind_IsSame()
        {
            Assert.IsTrue(StateStampedFields.SameValue(Closed, Closed.ToLocalTime()));
        }

        [TestMethod, TestCategory("L0")]
        public void SameValue_TargetStampedWithMigrationTime_IsNotSame()
        {
            Assert.IsFalse(StateStampedFields.SameValue(Closed, Closed.AddDays(400)));
        }

        [TestMethod, TestCategory("L0")]
        public void SameValue_SourceEmptyTargetStamped_IsNotSame()
        {
            // Parity both ways: a value the target stamped where the source has none is wrong (#3270, fault C).
            Assert.IsFalse(StateStampedFields.SameValue(null, "Migration Account <migration@example.invalid>"));
            Assert.IsFalse(StateStampedFields.SameValue(DBNull.Value, Closed));
        }

        [TestMethod, TestCategory("L0")]
        public void SameValue_EmptyForms_AreSame()
        {
            Assert.IsTrue(StateStampedFields.SameValue(null, DBNull.Value));
            Assert.IsTrue(StateStampedFields.SameValue("", null));
        }

        [TestMethod, TestCategory("L0")]
        public void SameValue_IdentityStrings_CompareOrdinal()
        {
            Assert.IsTrue(StateStampedFields.SameValue("Ghost Person <ghost@example.invalid>", "Ghost Person <ghost@example.invalid>"));
            Assert.IsFalse(StateStampedFields.SameValue("Ghost Person <ghost@example.invalid>", "Migration Account <migration@example.invalid>"));
            Assert.IsFalse(StateStampedFields.SameValue("ghost person", "Ghost Person"));
        }

        [TestMethod, TestCategory("L0")]
        public void SameIdentity_BareDisplayNameAgainstQualified_IsNotProvenSame()
        {
            // The object model qualifies only display names shared by several accounts, so a bare name cannot say which.
            Assert.IsFalse(StateStampedFields.SameValue("Ghost Person", "Ghost Person <ghost@example.invalid>", true));
            Assert.IsFalse(StateStampedFields.SameValue("Ghost Person", "Ghost Person <other@example.invalid>", true));
            Assert.IsFalse(StateStampedFields.SameValue("Ghost Person <ghost@example.invalid>", "Ghost Person", true));
        }

        [TestMethod, TestCategory("L0")]
        public void SameIdentity_SameAccount_MatchesInEveryProvableForm()
        {
            Assert.IsTrue(StateStampedFields.SameValue("Ghost Person", "Ghost Person", true));
            Assert.IsTrue(StateStampedFields.SameValue("Ghost Person <ghost@example.invalid>", "Ghost Person <ghost@example.invalid>", true));
            Assert.IsTrue(StateStampedFields.SameValue("ghost@example.invalid", "Ghost Person <ghost@example.invalid>", true));
        }

        [TestMethod, TestCategory("L0")]
        public void SameIdentity_MappedByEmail_MatchesQualifiedReadBack()
        {
            Assert.IsTrue(StateStampedFields.SameValue("ghost@example.invalid", "Ghost Person <GHOST@example.invalid>", true));
        }

        [TestMethod, TestCategory("L0")]
        public void SameIdentity_SameDisplayNameDifferentAccount_IsNotSame()
        {
            Assert.IsFalse(StateStampedFields.SameValue("Ghost Person <ghost@example.invalid>", "Ghost Person <other@example.invalid>", true));
            Assert.IsFalse(StateStampedFields.SameValue("Ghost Person", "Migration Account <migration@example.invalid>", true));
        }

        [TestMethod, TestCategory("L0")]
        public void SameIdentity_EmptyOnlyMatchesEmpty()
        {
            Assert.IsTrue(StateStampedFields.SameValue(null, "", true));
            Assert.IsFalse(StateStampedFields.SameValue(null, "Migration Account <migration@example.invalid>", true));
        }

        [TestMethod, TestCategory("L0")]
        public void IsFieldCannotBeChangedError_TF26194AnywhereInChain_ReturnsTrue()
        {
            var ex = new Exception("save failed", new Exception("TF26194: The value for the field 'Closed Date' cannot be changed."));
            Assert.IsTrue(StateStampedFields.IsFieldCannotBeChangedError(ex));
        }

        [TestMethod, TestCategory("L0")]
        public void IsFieldCannotBeChangedError_OtherErrors_ReturnFalse()
        {
            Assert.IsFalse(StateStampedFields.IsFieldCannotBeChangedError(new Exception("TF237124: Work Item is not ready to save")));
            Assert.IsFalse(StateStampedFields.IsFieldCannotBeChangedError(null));
        }

        [TestMethod, TestCategory("L0")]
        public void ResolveClosedDateField_PrefersCommon()
        {
            Assert.AreEqual(StateStampedFields.CommonClosedDate, StateStampedFields.ResolveClosedDateField(true, true));
            Assert.AreEqual(StateStampedFields.SystemClosedDate, StateStampedFields.ResolveClosedDateField(false, true));
            Assert.IsNull(StateStampedFields.ResolveClosedDateField(false, false));
        }

        [TestMethod, TestCategory("L0")]
        public void ToInternalDate_LocalAndUtc_GiveTheSameUtcInstant()
        {
            var local = Closed.ToLocalTime();
            Assert.AreEqual(Closed, ObjectModelFieldWriter.ToInternalDate(local));
            Assert.AreEqual(DateTimeKind.Utc, ObjectModelFieldWriter.ToInternalDate(local).Kind);
            Assert.AreEqual(Closed, ObjectModelFieldWriter.ToInternalDate(Closed));
        }

        [TestMethod, TestCategory("L0")]
        public void ObjectModelFieldWriter_InternalSetterExistsInShippedObjectModel()
        {
            // The migration stops before migrating if this setter is missing; this catches an object model upgrade that removes it.
            Assert.IsTrue(ObjectModelFieldWriter.IsAvailable, $"WorkItem.SetFieldValue(int, object, FieldFlags) not found in {typeof(WorkItem).Assembly.FullName}");
        }
    }
}
