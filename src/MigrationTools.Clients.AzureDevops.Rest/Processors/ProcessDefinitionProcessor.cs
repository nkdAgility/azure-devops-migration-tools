using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Diagnostics;
using System.Linq;
using System.Reflection;
using System.Threading.Tasks;
using Microsoft.Extensions.Logging;
using MigrationTools.DataContracts;
using MigrationTools.DataContracts.Pipelines;
using MigrationTools.DataContracts.Process;
using MigrationTools.Endpoints;
using MigrationTools.Enrichers;
using Task = System.Threading.Tasks.Task;
using MigrationTools.Processors.Infrastructure;
using MigrationTools.Options;
using Microsoft.Extensions.Options;
using MigrationTools.Tools;

namespace MigrationTools.Processors
{

    internal class ProcessorModel
    {
        public Dictionary<string, ProcessDefinitionModel> ProcessDefinitions { get; set; } = new Dictionary<string, ProcessDefinitionModel>();
        public Dictionary<string, WorkItemTypeModel> WorkItemTypes { get; set; } = new Dictionary<string, WorkItemTypeModel>();
        public Dictionary<string, WorkItemTypeField> WorkItemFields { get; set; } = new Dictionary<string, WorkItemTypeField>();
        public Dictionary<string, WorkItemBehavior> WorkItemBehaviors { get; set; } = new Dictionary<string, WorkItemBehavior>();
        public Dictionary<string, WorkItemPage> WorkItemPages { get; set; } = new Dictionary<string, WorkItemPage>();
        public Dictionary<string, WorkItemGroup> WorkItemGroups { get; set; } = new Dictionary<string, WorkItemGroup>();
        public Dictionary<string, WorkItemControl> WorkItemControls { get; set; } = new Dictionary<string, WorkItemControl>();
    }
    /// <summary>
    /// Model that carries meta and state of an individual process definition
    /// </summary>
    public class ProcessDefinitionModel
    {
        public string MappedFrom { get; set; }
        public ProcessDefinition Process { get; set; }
        public List<WorkItemTypeModel> WorkItemTypes { get; set; }
        public List<WorkItemBehavior> WorkItemBehaviors { get; set; }
    }
    /// <summary>
    /// Model that carries meta and state of an individual work item type
    /// </summary>
    public class WorkItemTypeModel
    {
        public WorkItemType WorkItemType { get; set; }
        public List<WorkItemTypeField> Fields { get; set; } = new List<WorkItemTypeField>();
        public Dictionary<string, WorkItemState> States { get; set; } = new Dictionary<string, WorkItemState>();
        public Dictionary<string, WorkItemRule> Rules { get; set; } = new Dictionary<string, WorkItemRule>();
        public Dictionary<string, WorkItemTypeBehavior> Behaviors { get; set; } = new Dictionary<string, WorkItemTypeBehavior>();
        public WorkItemLayout Layout { get; internal set; }
    }

    /// <summary>
    /// Process definition processor used to keep processes between two orgs in sync
    /// </summary>
    /// <status>Beta</status>
    /// <processingtarget>Pipelines</processingtarget>
    public partial class ProcessDefinitionProcessor : Processor
    {
        private ProcessorModel SourceModel;
        private ProcessorModel TargetModel;
        private Dictionary<string, WorkItemField> SourceFields = new Dictionary<string, WorkItemField>();

        private WorkItemLayout SourceLayout { get; set; }

        private Dictionary<string, WorkItemField> TargetFields = new Dictionary<string, WorkItemField>();

        public ProcessDefinitionProcessor(IOptions<ProcessDefinitionProcessorOptions> options, CommonTools commonTools, ProcessorEnricherContainer processorEnrichers, IServiceProvider services, ITelemetryLogger telemetry, ILogger<Processor> logger) : base(options, commonTools, processorEnrichers, services, telemetry, logger)
        {
            SourceModel = new ProcessorModel();
            TargetModel = new ProcessorModel();
        }

        private WorkItemLayout TargetLayout { get; set; }



        public new ProcessDefinitionProcessorOptions Options => (ProcessDefinitionProcessorOptions)base.Options;

        public new AzureDevOpsEndpoint Source => (AzureDevOpsEndpoint)base.Source;

        public new AzureDevOpsEndpoint Target => (AzureDevOpsEndpoint)base.Target;

        protected override void InternalExecute()
        {
            Log.LogInformation("Processor::InternalExecute::Start");
            EnsureConfigured();
            Synchronize().GetAwaiter().GetResult();
            Log.LogInformation("Processor::InternalExecute::End");
        }


        private void EnsureConfigured()
        {
            Log.LogInformation("Processor::EnsureConfigured");
            if (Options == null)
            {
                throw new Exception("You must call Configure() first");
            }
            if (Source is not AzureDevOpsEndpoint)
            {
                throw new Exception("The Source endpoint configured must be of type AzureDevOpsEndpoint");
            }
            if (Target is not AzureDevOpsEndpoint)
            {
                throw new Exception("The Target endpoint configured must be of type AzureDevOpsEndpoint");
            }

            Options.Processes ??= new Dictionary<string, List<string>>();
            Options.ProcessMaps = ProcessSelection.CaseInsensitive(Options.ProcessMaps);

            if (Source.Options.Name == Target.Options.Name)
            {
                throw new Exception("Source and Target need to be defined independently for parallel processing to work.");
            }
        }
        private async Task Synchronize()
        {
            try
            {
                // The target processes are found from the source processes selected, so the source is read first.
                await BuildSourceModel();
                await BuildTargetModel();
                Log.LogInformation("Source and target data models established.");

                Log.LogInformation("Synchronizing organization level fields.");
                // We've got all the target and sources data.. let's start syncronizing
                await SourceFields.Values.ParallelForEachAsync(Math.Max(1, Options.MaxDegreeOfParallelism), async (sourceField) =>
                {
                    if (sourceField.ReferenceName.StartsWith("System.") || sourceField.ReferenceName.StartsWith("Microsoft."))
                    {
                        return;
                    }
                    WorkItemField targetField;
                    lock (TargetFields) { TargetFields.TryGetValue(sourceField.ReferenceName, out targetField); }
                    if (sourceField.IsPicklist)
                    {
                        await SyncPicklistField(sourceField, targetField);
                    }
                    else if (targetField == null)
                    {
                        await SyncDefinitionType<WorkItemField>(TargetFields, sourceField, null);
                    }
                });

                // One process at a time: the work item type, page and group dictionaries of the target model are shared and not thread-safe.
                foreach (var sourceProc in SourceModel.ProcessDefinitions.Values)
                {
                    await SyncProcess(sourceProc);
                }

                if (Target.FailedSyncWrites > 0)
                {
                    Log.LogError("{FailedWrites} process definition change(s) were rejected by [{Target}]; see the errors above. Marking the run as failed.", Target.FailedSyncWrites, Target.Options.Name);
                    CompletedWithErrors = true;
                }
                if (_skippedPicklistFields > 0)
                {
                    Log.LogError("{SkippedFields} picklist field(s) were not created or updated on [{Target}] because a picklist could not be read or created; see the errors above. Marking the run as failed.", _skippedPicklistFields, Target.Options.Name);
                    CompletedWithErrors = true;
                }
            }
            catch (Exception ex)
            {
                Log.LogError(ex, "Failed to synchronize processes.");
                throw;
            }
        }

        private int _skippedPicklistFields;

        /// <summary>
        /// A field created without its picklist becomes plain text and cannot be converted later (#3241), so the list
        /// is created first and the field is never created without it. An existing target field or list is only added to.
        /// </summary>
        private async Task SyncPicklistField(WorkItemField sourceField, WorkItemField targetField)
        {
            if (string.IsNullOrEmpty(sourceField.PicklistId))
            {
                Log.LogError("Field [{Field}] is a picklist on [{Source}] but has no picklist id. It is not synced to [{Target}], so that it is not created as plain text.", sourceField.ReferenceName, Source.Options.Name, Target.Options.Name);
                System.Threading.Interlocked.Increment(ref _skippedPicklistFields);
                return;
            }
            var sourceList = await Source.GetPicklistAsync(sourceField.PicklistId);
            if (sourceList == null)
            {
                Log.LogError("Unable to read the picklist of field [{Field}] from [{Source}]. The field is not created on [{Target}], so that it is not created as plain text.", sourceField.ReferenceName, Source.Options.Name, Target.Options.Name);
                System.Threading.Interlocked.Increment(ref _skippedPicklistFields);
                return;
            }

            var targetListId = targetField != null && targetField.IsPicklist ? targetField.PicklistId : null;
            if (string.IsNullOrEmpty(targetListId))
            {
                await SyncPicklistFieldWithTarget(sourceField, sourceList, targetField);
                return;
            }
            // Fields can share a target list; each read-plan-write of one list must see the previous one's items.
            var listLock = _targetListLocks.GetOrAdd(targetListId, _ => new System.Threading.SemaphoreSlim(1, 1));
            await listLock.WaitAsync();
            try
            {
                await SyncPicklistFieldWithTarget(sourceField, sourceList, targetField);
            }
            finally
            {
                listLock.Release();
            }
        }

        private readonly ConcurrentDictionary<string, System.Threading.SemaphoreSlim> _targetListLocks = new ConcurrentDictionary<string, System.Threading.SemaphoreSlim>(StringComparer.OrdinalIgnoreCase);

        private async Task SyncPicklistFieldWithTarget(WorkItemField sourceField, WorkItemPicklist sourceList, WorkItemField targetField)
        {
            WorkItemPicklist targetList = null;
            if (targetField != null && targetField.IsPicklist && !string.IsNullOrEmpty(targetField.PicklistId))
            {
                targetList = await Target.GetPicklistAsync(targetField.PicklistId);
                if (targetList == null)
                {
                    Log.LogError("Unable to read the picklist of field [{Field}] on [{Target}], so the source values it may lack cannot be added. The field is left unchanged.", sourceField.ReferenceName, Target.Options.Name);
                    System.Threading.Interlocked.Increment(ref _skippedPicklistFields);
                    return;
                }
                // A list read straight after this run updated it can still return the old items, which a second
                // field sharing the list would then write back (#3241, shared-list run).
                if (_writtenTargetLists.TryGetValue(targetList.Id, out var written))
                {
                    targetList.Items = PicklistSync.Union(written.Items, targetList.Items);
                }
            }

            var plan = PicklistSync.Plan(sourceList, targetField, targetList);
            switch (plan.Action)
            {
                case PicklistFieldAction.CreateListAndField:
                    var createdList = await Target.SyncDefinition(PicklistSync.NewTargetList(sourceList), null);
                    if (string.IsNullOrEmpty(createdList?.Id))
                    {
                        Log.LogError("Unable to create the picklist for field [{Field}] on [{Target}]. The field is not created, so that it is not created as plain text.", sourceField.ReferenceName, Target.Options.Name);
                        System.Threading.Interlocked.Increment(ref _skippedPicklistFields);
                        return;
                    }
                    var fieldToCreate = sourceField.CloneAsNew();
                    fieldToCreate.PicklistId = createdList.Id;
                    await SyncDefinitionType<WorkItemField>(TargetFields, fieldToCreate, null);
                    // A field's Id is its reference name, so it is set even when the create was rejected; read it back.
                    var (readSucceeded, createdField) = await Target.GetFieldAsync(sourceField.ReferenceName);
                    if (!readSucceeded)
                    {
                        System.Threading.Interlocked.Increment(ref _skippedPicklistFields);
                        Log.LogError("Unable to confirm that field [{Field}] was created on [{Target}] with picklist [{Picklist}]. The list is kept, as the field may use it.", sourceField.ReferenceName, Target.Options.Name, createdList.Name);
                        return;
                    }
                    if (!string.Equals(createdField?.PicklistId, createdList.Id, StringComparison.OrdinalIgnoreCase))
                    {
                        lock (TargetFields) { TargetFields.Remove(sourceField.ReferenceName); }
                        System.Threading.Interlocked.Increment(ref _skippedPicklistFields);
                        // Each retry would otherwise leave another unused list behind (2,048 per organisation).
                        var removed = await Target.DeletePicklistAsync(createdList.Id);
                        Log.LogError("Field [{Field}] could not be created on [{Target}] with its picklist; see the error above. The new picklist [{Picklist}] {Outcome}.", sourceField.ReferenceName, Target.Options.Name, createdList.Name, removed ? "was deleted again" : "is unused and could not be deleted");
                        return;
                    }
                    Log.LogInformation("Created picklist field [{Field}] on [{Target}] with {Count} {Type} value(s){Suggested}.", sourceField.ReferenceName, Target.Options.Name, createdList.Items?.Count ?? 0, sourceList.Type, sourceList.IsSuggested ? ", suggested" : "");
                    return;
                case PicklistFieldAction.TargetFieldIsNotPicklist:
                    Log.LogWarning("Field [{Field}] already exists on [{Target}] as {TargetType} without a picklist, but on [{Source}] it is a picklist of [{Values}]. It is left unchanged: converting it would mean deleting the field and its data. Work items migrated into it keep their values as text.", sourceField.ReferenceName, Target.Options.Name, targetField.Type, Source.Options.Name, string.Join(", ", sourceList.Items ?? new List<string>()));
                    return;
                case PicklistFieldAction.TypeMismatch:
                    Log.LogWarning("Field [{Field}] uses a {TargetType} picklist on [{Target}] but a {SourceType} picklist on [{Source}]. A picklist's type cannot be changed, so it is left unchanged.", sourceField.ReferenceName, targetList.Type, Target.Options.Name, sourceList.Type, Source.Options.Name);
                    return;
            }

            if (plan.TargetOnlyItems.Count > 0 || plan.IsSuggestedDiffers)
            {
                Log.LogWarning("Field [{Field}] already exists on [{Target}] with a picklist that differs from [{Source}]. Its values not in the source [{TargetOnly}] and its suggested setting ({TargetSuggested}) are kept.", sourceField.ReferenceName, Target.Options.Name, Source.Options.Name, string.Join(", ", plan.TargetOnlyItems), targetList.IsSuggested);
            }
            if (plan.Action == PicklistFieldAction.AddMissingItems)
            {
                Log.LogWarning("Adding the source values [{Missing}] to the existing picklist of field [{Field}] on [{Target}].", string.Join(", ", plan.MissingItems), sourceField.ReferenceName, Target.Options.Name);
                // SyncDefinition returns the changed list even when the service rejects it, so check the update itself.
                var updatedList = PicklistSync.WithItemsAdded(targetList, plan.MissingItems);
                var accepted = (await Target.UpdateApiDefinitionsAsync(new[] { updatedList })).Count > 0;
                if (!accepted)
                {
                    Log.LogError("Unable to add the source values [{Missing}] to the picklist of field [{Field}] on [{Target}]; see the error above.", string.Join(", ", plan.MissingItems), sourceField.ReferenceName, Target.Options.Name);
                    System.Threading.Interlocked.Increment(ref _skippedPicklistFields);
                }
                PicklistSync.RecordWrite(_writtenTargetLists, updatedList, accepted);
            }
        }

        private readonly ConcurrentDictionary<string, WorkItemPicklist> _writtenTargetLists = new ConcurrentDictionary<string, WorkItemPicklist>(StringComparer.OrdinalIgnoreCase);

        private async Task SyncProcess(ProcessDefinitionModel sourceProc)
        {
            Log.LogInformation($"Starting sync of process [{sourceProc.Process.Name}] in [{Source.Options.Name}].");

            var targetProc = TargetModel.ProcessDefinitions.FirstOrDefault(tgtProc => tgtProc.Value.MappedFrom.Equals(sourceProc.Process.Name, StringComparison.OrdinalIgnoreCase)).Value ?? new ProcessDefinitionModel()
            {
                MappedFrom = sourceProc.Process.Name
            };
            if (targetProc.Process == null)
            {
                var targetProcessName = ProcessDefinitionSync.ResolveTargetProcessName(Options.ProcessMaps, sourceProc.Process.Name);
                var newProcess = sourceProc.Process.CloneAsNew();
                if (!targetProcessName.Equals(sourceProc.Process.Name, StringComparison.OrdinalIgnoreCase))
                {
                    newProcess.Name = targetProcessName;
                    newProcess.ReferenceName = null;
                }
                targetProc.Process = await Target.SyncDefinition(newProcess, null);
            }
            else
            {
                targetProc.Process = await Target.SyncDefinition(sourceProc.Process, targetProc.Process);
            }
            if (string.IsNullOrEmpty(targetProc.Process?.Id))
            {
                Log.LogError("Unable to create or find the target process for [{SourceProcess}]. Skipping its behaviors and work item types.", sourceProc.Process.Name);
                return;
            }

            // A newly created process already has its system and inherited behaviors.
            targetProc.WorkItemBehaviors ??= (await Target.GetApiDefinitionsAsync<WorkItemBehavior>(new string[] { targetProc.Process.Id })).ToList();

            foreach (var sourceBehavior in sourceProc.WorkItemBehaviors.Where(b => !b.IsSystem))
            {
                var targetBehavior = ProcessDefinitionSync.FindTargetBehavior(targetProc.WorkItemBehaviors, sourceBehavior);
                if (targetBehavior == null && sourceBehavior.IsInherited)
                {
                    Log.LogWarning("Inherited behavior [{Behavior}] ({ReferenceName}) does not exist in the target process [{TargetProcess}] and cannot be created. Skipping it.", sourceBehavior.Name, sourceBehavior.ReferenceName, targetProc.Process.Name);
                    continue;
                }
                var syncedBehavior = await SyncDefinitionType(TargetModel.WorkItemBehaviors, sourceBehavior, targetBehavior, targetProc.Process.Id);
                if (targetBehavior == null && !string.IsNullOrEmpty(syncedBehavior?.Id))
                {
                    targetProc.WorkItemBehaviors.Add(syncedBehavior);
                }
            }

            foreach (var sourceWit in sourceProc.WorkItemTypes)
            {
                await SyncWorkItemType(sourceWit, targetProc.Process.Id);
            }

            Log.LogInformation($"Completed sync of process [{Source.Options.Name}::{sourceProc.Process.Name}] in [{Target.Options.Name}::{targetProc.Process.Name}].");
        }

        private async Task SyncWorkItemType(WorkItemTypeModel sourceWit, string processId)
        {
            if (sourceWit.WorkItemType.IsSystem)
            {
                Log.LogInformation("Work item type [{WorkItemType}] is not customised in [{Source}]. Nothing to sync.", sourceWit.WorkItemType.Name, Source.Options.Name);
                return;
            }

            TargetModel.WorkItemTypes.TryGetValue(WitKey(processId, sourceWit.WorkItemType.Name), out var targetWit);
            if (ProcessDefinitionSync.NeedsTargetWorkItemTypeCreated(sourceWit.WorkItemType, targetWit?.WorkItemType))
            {
                targetWit = new WorkItemTypeModel()
                {
                    WorkItemType = await Target.SyncDefinition(sourceWit.WorkItemType, null, processId)
                };
                if (string.IsNullOrEmpty(targetWit.WorkItemType.Id))
                {
                    Log.LogError("Unable to create work item type [{WorkItemType}] in [{Target}]. Skipping its states, fields, rules and layout.", sourceWit.WorkItemType.Name, Target.Options.Name);
                    return;
                }
                TargetModel.WorkItemTypes[WitKey(processId, sourceWit.WorkItemType.Name)] = targetWit;
                await LoadWorkItemTypeDetails(TargetModel, targetWit, Target, processId);
            }
            else
            {
                targetWit.WorkItemType = await Target.SyncDefinition(sourceWit.WorkItemType, targetWit.WorkItemType, processId);
            }

            foreach (var state in sourceWit.States.Where(x => x.Value.CustomizationType == "custom"))
            {
                if (state.Value.StateCategory == "Completed")
                {
                    Log.LogWarning($"Cannot modify [Completed] category on work item state [{state.Value.Name}] on wit type [{sourceWit.WorkItemType.ReferenceName}].");
                }
                else
                {
                    await SyncDefinitionType<WorkItemState>(
                        targetWit.States, state.Value,
                        targetWit.States.Values.FirstOrDefault(x => x.Name == state.Value.Name),
                        processId, targetWit.WorkItemType.ReferenceName);
                }
            }
            // System fields come with the parent type and reject writes (VS403307), like system rules (#3210).
            foreach (var sourceField in sourceWit.Fields.Where(f => !f.IsSystem))
            {
                SourceFields.TryGetValue(sourceField.ReferenceName, out var sourceOrgField);
                WorkItemField targetOrgField;
                lock (TargetFields) { TargetFields.TryGetValue(sourceField.ReferenceName, out targetOrgField); }
                var targetTypeDiffers = PicklistSync.TypesDiffer(sourceOrgField, targetOrgField);
                if (targetTypeDiffers && !string.IsNullOrEmpty(sourceField.DefaultValue))
                {
                    Log.LogWarning("Field [{Field}] is {TargetType} on [{Target}] but {SourceType} on [{Source}], so its default [{Default}] on [{WorkItemType}] is not copied.", sourceField.ReferenceName, targetOrgField.Type, Target.Options.Name, sourceOrgField.Type, Source.Options.Name, sourceField.DefaultValue, sourceWit.WorkItemType.Name);
                }
                var field = PicklistSync.WithoutListValues(sourceField, sourceOrgField?.IsPicklist == true, targetTypeDiffers);
                var existingField = targetWit.Fields.FirstOrDefault(x => x.ReferenceName == field.ReferenceName);
                await SyncDefinitionType<WorkItemTypeField>(
                    TargetModel.WorkItemFields,
                    field,
                    existingField,
                    processId, targetWit.WorkItemType.ReferenceName);
            }
            foreach (var rule in sourceWit.Rules.Values.Where(r => r.IsCustom))
            {
                await SyncDefinitionType<WorkItemRule>(
                    targetWit.Rules,
                    rule,
                    targetWit.Rules.Values.FirstOrDefault(x => x.IsCustom && string.Equals(x.Name, rule.Name, StringComparison.OrdinalIgnoreCase)),
                    processId, targetWit.WorkItemType.ReferenceName);
            }
            foreach (var behavior in sourceWit.Behaviors)
            {
                var targetBehavior = targetWit.Behaviors.Values.FirstOrDefault(x => x.Id == behavior.Value.Id);
                // The service fails with TF401349 when re-applying an unchanged inherited association.
                if (targetBehavior != null && targetBehavior.IsDefault == behavior.Value.IsDefault)
                {
                    continue;
                }
                await SyncDefinitionType<WorkItemTypeBehavior>(
                    targetWit.Behaviors,
                    behavior.Value,
                    targetBehavior,
                    processId, targetWit.WorkItemType.ReferenceName);
            }

            #region Sync Pages ...
            // Making sure the pages themselves are in sync is not too hard.. let's do them first
            foreach (var page in sourceWit.Layout.Pages)
            {
                var targetPage = targetWit.Layout.Pages
                    .FirstOrDefault(x => x.Label.Equals(page.Label, StringComparison.OrdinalIgnoreCase));

                var syncedPage = await SyncDefinitionType<WorkItemPage>(
                    TargetModel.WorkItemPages,
                    page, targetPage,
                    processId, targetWit.WorkItemType.ReferenceName);
                if (targetPage == null && !string.IsNullOrEmpty(syncedPage?.Id))
                {
                    targetWit.Layout.Pages.Add(syncedPage);
                }
            }
            #endregion

            #region Sync Sections and Groups ...
            // Now that we know all the target pages are present we can iterate over what resides on pages..
            // A page's constituent parts is a little more difficult because you need to support an existing
            // group or control that has moved pages, sections or groups

            foreach (var sourcePage in sourceWit.Layout.Pages)
            {
                var targetPage = targetWit.Layout.Pages
                    .FirstOrDefault(x => x.Label.Equals(sourcePage.Label, StringComparison.OrdinalIgnoreCase));
                if (targetPage == null)
                {
                    Log.LogError("Page [{Page}] is missing from work item type [{WorkItemType}] in [{Target}]. Skipping its groups.", sourcePage.Label, targetWit.WorkItemType.Name, Target.Options.Name);
                    continue;
                }

                foreach (var sourceSection in sourcePage.Sections ?? Enumerable.Empty<WorkItemSection>())
                {
                    foreach (var sourceGroup in sourceSection.Groups ?? Enumerable.Empty<WorkItemGroup>())
                    {
                        var sourceControls = sourceGroup.Controls ?? new List<WorkItemControl>();
                        var sourceGroupKey = $"{WitKey(processId, sourceWit.WorkItemType.Name)}::{sourcePage.Label}::{sourceSection.Id}::{sourceGroup.Label}";
                        // first let's see if the target has any inherited group for this source group ..
                        // It will have a group.inherits != null/"" if it is inherited.. you can edit "system" groups
                        if (!sourceGroup.Inherited) // It's a custom group
                        {
                            // look for the group on the flattened set of groups.. remember flat groups are keyed on $"{wit.Name}::{page.Label}::{section.Id}::{group.Label}"
                            var existingGroup = TargetModel.WorkItemGroups.Select(x => new { x.Key, x.Value })
                                .FirstOrDefault(x =>
                                    x.Key.StartsWith($"{WitKey(processId, targetWit.WorkItemType.Name)}::") &&
                                    string.Equals(x.Value.Label, sourceGroup.Label, StringComparison.OrdinalIgnoreCase));

                            if (existingGroup != null)
                            {
                                WorkItemGroup finalTargetGroup = null;
                                WorkItemPage finalTargetPage = null;
                                // here we know the group exists.. we need to check if its on the same page
                                if (sourceGroupKey.Equals(existingGroup.Key, StringComparison.OrdinalIgnoreCase))
                                {
                                    // It's on the same page/section.. no need to move
                                    Log.LogInformation($"Target group [{targetPage.Label}:{existingGroup.Value.Label}] located on same page/section. Skipping group location sync..");
                                    finalTargetPage = targetPage;
                                    finalTargetGroup = existingGroup.Value;
                                }
                                else
                                {
                                    // It's on a different page or section.. we need to move it .. but how can we tell
                                    // if it moved to a different page or just a different section? We split and compare
                                    // Skip the process id at the front of each key, leaving type, page, section and group.
                                    var sourceSplit = sourceGroupKey.Split("::".ToCharArray(), StringSplitOptions.RemoveEmptyEntries).Skip(1).ToArray();
                                    var existingSplit = existingGroup.Key.Split("::".ToCharArray(), StringSplitOptions.RemoveEmptyEntries).Skip(1).ToArray();
                                    var existingPage = targetWit.Layout.Pages.FirstOrDefault(p => p.Label.Equals(existingSplit[1]));

                                    if (sourceSplit[1].Equals(existingSplit[1], StringComparison.OrdinalIgnoreCase))
                                    {
                                        // Its on the same page.. it must be section change.. lets move it to the new section
                                        var tempTargetGroup = existingGroup.Value.CloneAsNew();
                                        tempTargetGroup.Id = existingGroup.Value.Id;
                                        if (await Target.MoveWorkItemGroupWithinPage(
                                            tempTargetGroup, processId, targetWit.WorkItemType.ReferenceName,
                                            targetPage.Id, sourceSplit[2], existingSplit[2]))
                                        {
                                            Log.LogInformation($"Target group [{sourceGroup.Label}] located on same page but different section. Moved from [{sourceSplit[2]}] to [{existingSplit[2]}] ..");
                                        }
                                        else
                                        {
                                            Log.LogError($"Target group [{sourceGroup.Label}] located on same page but different section. Unable to move from [{sourceSplit[2]}] to [{existingSplit[2]}] ..");
                                        }
                                        finalTargetPage = existingPage;
                                        finalTargetGroup = tempTargetGroup;
                                    }
                                    else
                                    {

                                        // Its on a different page .. lets move pages
                                        var tempTargetGroup = existingGroup.Value.CloneAsNew();
                                        tempTargetGroup.Id = existingGroup.Value.Id;
                                        if (await Target.MoveWorkItemGroupToNewPage(
                                            tempTargetGroup, processId, targetWit.WorkItemType.ReferenceName,
                                            targetPage.Id, sourceSplit[2], existingPage.Id, existingSplit[2]))
                                        {
                                            Log.LogInformation($"Target group located on different page. Moved from [{sourceSplit[1]}:{sourceSplit[2]}] to [{existingSplit[1]}:{existingSplit[2]}] ..");
                                        }
                                        else
                                        {
                                            Log.LogError($"Target group located on different page. Unable to move from [{existingSplit[1]}:{existingSplit[2]}] to [{targetPage.Label}:{sourceSplit[2]}]!");
                                        }
                                        finalTargetPage = existingPage;
                                        finalTargetGroup = tempTargetGroup;
                                    }
                                }

                                // Iterate through the source controls and make sure the target has all the controls from source
                                foreach (var sourceControl in sourceControls)
                                {
                                    if (WorkItemGroup.IsHtmlControl(sourceControl))
                                    {
                                        Log.LogWarning($"Skipped HTML control sync [{sourceControl.Label}] as it should have already been migrated as part of the group sync.");
                                    }
                                    else
                                    {
                                        var targetControl = finalTargetGroup.Controls?.FirstOrDefault(ctl => string.Equals(ctl.Id, sourceControl.Id, StringComparison.OrdinalIgnoreCase));

                                        if (targetControl == null)
                                        {
                                            // The page object we hold does not carry its sections, so search every target group of this type (#3218).
                                            var targetWitGroups = TargetModel.WorkItemGroups
                                                .Where(x => x.Key.StartsWith($"{WitKey(processId, targetWit.WorkItemType.Name)}::"))
                                                .Select(x => x.Value);
                                            var oldGroup = ProcessDefinitionSync.FindGroupContainingControl(targetWitGroups, sourceControl.Id, finalTargetGroup);

                                            if (oldGroup == null) // It must be a new control
                                            {
                                                if (await Target.AddWorkItemControlToGroup(sourceControl.CloneAsNew(), processId, targetWit.WorkItemType.ReferenceName, finalTargetGroup.Id, sourceControl.Id))
                                                {
                                                    Log.LogInformation($"Attached control [{sourceControl.Label}] to group [{finalTargetGroup.Label}].");
                                                }
                                                else
                                                {
                                                    Log.LogError($"Failed to attach control [{sourceControl.Label}] to new group [{finalTargetGroup.Label}]!");
                                                }
                                            }
                                            else
                                            {
                                                // It must be control movement between groups
                                                if (await Target.MoveWorkItemControlToOtherGroup(sourceControl.CloneAsNew(), processId, targetWit.WorkItemType.ReferenceName, finalTargetGroup.Id, sourceControl.Id, oldGroup.Id))
                                                {
                                                    Log.LogInformation($"Moved control [{sourceControl.Id}] from [{oldGroup.Label}] to existing group [{finalTargetGroup.Label}].");
                                                }
                                                else
                                                {
                                                    Log.LogError($"Failed to move control [{sourceControl.Id}] from [{oldGroup.Label}] to existing group [{finalTargetGroup.Label}].");
                                                }
                                            }
                                        }
                                        else
                                        {
                                            {
                                                Log.LogInformation($"Target already contains control [{sourceControl.Label}] in proper group [{finalTargetGroup.Label}].");
                                            }
                                        }
                                    }
                                }
                            }
                            else
                            {
                                // Target doesn't have the group at all
                                WorkItemGroup newGroup = await SyncDefinitionType<WorkItemGroup>(TargetModel.WorkItemGroups, sourceGroup,
                                    null, processId, targetWit.WorkItemType.ReferenceName, targetPage.Id, sourceSection.Id);
                                if (string.IsNullOrEmpty(newGroup?.Id))
                                {
                                    Log.LogError("Unable to create group [{Group}] on [{WorkItemType}]. Skipping its controls.", sourceGroup.Label, targetWit.WorkItemType.Name);
                                    continue;
                                }

                                foreach (var sourceControl in sourceControls.Where(c => !WorkItemGroup.IsHtmlControl(c)))
                                {
                                    if (await Target.AddWorkItemControlToGroup(sourceControl.CloneAsNew(), processId, targetWit.WorkItemType.ReferenceName, newGroup.Id, sourceControl.Id))
                                    {
                                        Log.LogInformation($"Attached control [{sourceControl.Label}] to new group [{newGroup.Label}].");
                                    }
                                    else
                                    {
                                        Log.LogError($"Failed to attach control [{sourceControl.Label}] to new group [{newGroup.Label}]!");
                                    }
                                }
                            }
                        }
                    }
                }
            }

            #endregion

            // The page sync clears the sections on the page objects we hold, so read the groups again first.
            await LoadLayout(TargetModel, targetWit, Target, processId);
            await AddControlsMissingFromInheritedGroups(sourceWit, targetWit, processId);

            // Refresh the target layout so the model reflects the groups and controls added or moved above.
            await LoadLayout(TargetModel, targetWit, Target, processId);

            var visibilityChanges = ProcessDefinitionSync.FindVisibilityChanges(sourceWit.Layout, targetWit.Layout);
            foreach (var change in visibilityChanges)
            {
                if (await Target.SetLayoutVisibility(change, processId, targetWit.WorkItemType.ReferenceName))
                {
                    Log.LogInformation("Set {LayoutTarget} [{Label}] on [{WorkItemType}] to {Visibility}.", change.Target, change.Label, targetWit.WorkItemType.Name, change.Visible ? "visible" : "hidden");
                }
            }
            if (visibilityChanges.Count > 0)
            {
                await LoadLayout(TargetModel, targetWit, Target, processId);
            }
            Log.LogInformation($"Completed sync of work item type [{Source.Options.Name}::{sourceWit.WorkItemType.Name}] in [{Target.Options.Name}::{targetWit.WorkItemType.Name}].");
        }



        /// <summary>
        /// The group sync above only walks custom groups, so a custom field placed on an inherited group never reached
        /// the target layout and its visibility could not be matched (#3242).
        /// </summary>
        private async Task AddControlsMissingFromInheritedGroups(WorkItemTypeModel sourceWit, WorkItemTypeModel targetWit, string processId)
        {
            var targetWitGroups = TargetModel.WorkItemGroups
                .Where(x => x.Key.StartsWith($"{WitKey(processId, targetWit.WorkItemType.Name)}::"))
                .Select(x => x.Value)
                .ToList();
            foreach (var sourcePage in sourceWit.Layout.Pages)
            {
                foreach (var sourceGroup in (sourcePage.Sections ?? Enumerable.Empty<WorkItemSection>()).SelectMany(s => s.Groups ?? Enumerable.Empty<WorkItemGroup>()).Where(g => g.Inherited))
                {
                    var targetGroup = ProcessDefinitionSync.FindTargetInheritedGroup(targetWit.Layout, sourcePage.Label, sourceGroup);
                    if (targetGroup == null)
                    {
                        Log.LogWarning("Inherited group [{Group}] on page [{Page}] of [{WorkItemType}] is missing from [{Target}]. Skipping its controls.", sourceGroup.Label, sourcePage.Label, targetWit.WorkItemType.Name, Target.Options.Name);
                        continue;
                    }
                    foreach (var sourceControl in (sourceGroup.Controls ?? Enumerable.Empty<WorkItemControl>()).Where(c => !c.Inherited && !WorkItemGroup.IsHtmlControl(c)))
                    {
                        if (targetGroup.Controls?.Any(c => string.Equals(c.Id, sourceControl.Id, StringComparison.OrdinalIgnoreCase)) == true)
                        {
                            continue;
                        }
                        var oldGroup = ProcessDefinitionSync.FindGroupContainingControl(targetWitGroups, sourceControl.Id, targetGroup);
                        if (oldGroup != null)
                        {
                            if (await Target.MoveWorkItemControlToOtherGroup(sourceControl.CloneAsNew(), processId, targetWit.WorkItemType.ReferenceName, targetGroup.Id, sourceControl.Id, oldGroup.Id))
                            {
                                Log.LogInformation("Moved control [{Control}] from [{OldGroup}] to inherited group [{Group}].", sourceControl.Label ?? sourceControl.Id, oldGroup.Label, targetGroup.Label);
                            }
                            continue;
                        }
                        if (await Target.AddWorkItemControlToGroup(sourceControl.CloneAsNew(), processId, targetWit.WorkItemType.ReferenceName, targetGroup.Id, sourceControl.Id))
                        {
                            Log.LogInformation("Attached control [{Control}] to inherited group [{Group}].", sourceControl.Label ?? sourceControl.Id,targetGroup.Label);
                        }
                    }
                }
            }
        }

        private async Task<DefinitionType> SyncDefinitionType<DefinitionType>(Dictionary<string, DefinitionType> DataDictionary, DefinitionType sourceDef, DefinitionType targetDef, params string[] routeParams)
            where DefinitionType : RestApiDefinition, ISynchronizeable<DefinitionType>, new()
        {
            targetDef = await Target.SyncDefinition(sourceDef, targetDef, routeParams);

            if (string.IsNullOrEmpty(targetDef?.Id))
            {
                // The endpoint has already logged why the create failed; carry on with the rest of the sync (#3224).
                return targetDef;
            }
            // The organisation-level field sync writes to TargetFields from parallel tasks.
            lock (DataDictionary)
            {
                DataDictionary[targetDef.Id] = targetDef;
            }
            return targetDef;
        }


        private List<SelectedProcess> _selectedProcesses = new List<SelectedProcess>();

        private async Task LoadOrganisationFields(AzureDevOpsEndpoint endpoint)
        {
            var rootFields = (await endpoint.GetApiDefinitionsAsync<WorkItemField>(queryForDetails: false))
                .ToDictionary(x => x.ReferenceName, x => x);
            if (endpoint.Options.Name == Source.Options.Name)
            {
                SourceFields = rootFields;
            }
            else
            {
                TargetFields = rootFields;
            }
        }

        private async Task BuildSourceModel()
        {
            Log.LogDebug("Loading model for [{Endpoint}].", Source.Options.Name);
            await LoadOrganisationFields(Source);
            var procs = await Source.GetApiDefinitionsAsync<ProcessDefinition>();
            _selectedProcesses = ProcessSelection.Select(Options.Processes, procs,
                missing => Log.LogWarning("Unable to locate {Process} process in {Organisation} organization.", missing, Source.Options.Name));
            foreach (var selected in _selectedProcesses)
            {
                await AddProcessToModel(SourceModel, Source, selected.Process, selected.Process.Name, selected.WorkItemTypes);
            }
        }

        private async Task BuildTargetModel()
        {
            Log.LogDebug("Loading model for [{Endpoint}].", Target.Options.Name);
            await LoadOrganisationFields(Target);
            var procs = (await Target.GetApiDefinitionsAsync<ProcessDefinition>()).ToList();
            foreach (var selected in _selectedProcesses)
            {
                var targetName = ProcessDefinitionSync.ResolveTargetProcessName(Options.ProcessMaps, selected.Process.Name);
                var proc = procs.FirstOrDefault(p => p.Name.Equals(targetName, StringComparison.OrdinalIgnoreCase));
                if (proc != null)
                {
                    await AddProcessToModel(TargetModel, Target, proc, selected.Process.Name, selected.WorkItemTypes);
                }
            }
        }

        private async Task AddProcessToModel(ProcessorModel model, AzureDevOpsEndpoint endpoint, ProcessDefinition proc, string sourceProcessName, List<string> workItemTypeFilter)
        {
            var procModel = new ProcessDefinitionModel()
            {
                Process = proc,
                MappedFrom = sourceProcessName,
                WorkItemTypes = new List<WorkItemTypeModel>()
            };
            model.ProcessDefinitions[sourceProcessName] = procModel;

            procModel.WorkItemBehaviors = (await endpoint.GetApiDefinitionsAsync<WorkItemBehavior>(new string[] { proc.Id })).ToList();
            procModel.WorkItemBehaviors.ForEach(b =>
            {
                if (!model.WorkItemBehaviors.ContainsKey(b.Id))
                {
                    model.WorkItemBehaviors.Add(b.Id, b);
                }
            });

            var procWits = (await endpoint.GetApiDefinitionsAsync<WorkItemType>(new string[] { proc.Id }, singleDefinitionQueryString: "$expand=All"))
                .Where(x => workItemTypeFilter.Any(a => a == ProcessSelection.All || x.Name.Equals(a, StringComparison.OrdinalIgnoreCase)));
            foreach (var wit in procWits)
            {
                var witModel = new WorkItemTypeModel() { WorkItemType = wit };
                model.WorkItemTypes[WitKey(proc.Id, wit.Name)] = witModel;
                procModel.WorkItemTypes.Add(witModel);

                // The layout of a locked system type cannot be read (VS403115), and there is nothing customised to sync from it (#3211).
                if (!wit.IsSystem)
                {
                    await LoadWorkItemTypeDetails(model, witModel, endpoint, proc.Id);
                }
            }
        }

        private static string WitKey(string processId, string workItemTypeName) => ProcessSelection.WorkItemTypeKey(processId, workItemTypeName);
        private async Task LoadWorkItemTypeDetails(ProcessorModel model, WorkItemTypeModel witModel, AzureDevOpsEndpoint endpoint, string processId)
        {
            var witId = witModel.WorkItemType.Id;
            await Task.WhenAll(
                Task.Run(async () => await LoadLayout(model, witModel, endpoint, processId)),
                Task.Run(async () => await LoadWorkItemFields(model, witModel, endpoint, processId)),
                Task.Run(async () =>
                {
                    witModel.States = (await endpoint.GetApiDefinitionsAsync<WorkItemState>(new string[] { processId, witId })).ToDictionary(x => x.Id, x => x);
                }),
                Task.Run(async () =>
                {
                    witModel.Rules = (await endpoint.GetApiDefinitionsAsync<WorkItemRule>(new string[] { processId, witId })).ToDictionary(x => x.Id, x => x);
                }),
                Task.Run(async () =>
                {
                    witModel.Behaviors = (await endpoint.GetApiDefinitionsAsync<WorkItemTypeBehavior>(new string[] { processId, witId })).ToDictionary(x => x.Id, x => x);
                })
            );
        }

        private async Task LoadWorkItemFields(ProcessorModel model, WorkItemTypeModel witModel, AzureDevOpsEndpoint endpoint, string processId)
        {
            witModel.Fields =
                (await endpoint.GetApiDefinitionsAsync<WorkItemTypeField>(new string[] { processId, witModel.WorkItemType.Id }, singleDefinitionQueryString: "$expand=All")).ToList();
            witModel.Fields.ForEach(field =>
            {
                if (!model.WorkItemFields.ContainsKey(field.Id))
                {
                    model.WorkItemFields.Add(field.Id, field);
                }
            });

        }
        private async Task LoadLayout(ProcessorModel model, WorkItemTypeModel wit, AzureDevOpsEndpoint endpoint, string processId)
        {
            wit.Layout = (await endpoint.GetApiDefinitionAsync<WorkItemLayout>(new string[] { processId, wit.WorkItemType.ReferenceName }));
            wit.Layout.Pages ??= new List<WorkItemPage>();
            foreach (var page in wit.Layout.Pages)
            {
                var pageKey = $"{WitKey(processId, wit.WorkItemType.Name)}::{page.Label}";
                if (model.WorkItemPages.ContainsKey(pageKey))
                {
                    model.WorkItemPages[pageKey] = page;
                }
                else
                {
                    model.WorkItemPages.Add(pageKey, page);
                }
                foreach (var section in page.Sections ?? Enumerable.Empty<WorkItemSection>())
                {
                    foreach (var group in section.Groups ?? Enumerable.Empty<WorkItemGroup>())
                    {
                        var groupKey = $"{WitKey(processId, wit.WorkItemType.Name)}::{page.Label}::{section.Id}::{group.Label}";
                        if (model.WorkItemGroups.ContainsKey(groupKey))
                        {
                            model.WorkItemGroups[groupKey] = group;
                        }
                        else
                        {
                            model.WorkItemGroups.Add(groupKey, group);
                        }
                        foreach (var control in group.Controls ?? Enumerable.Empty<WorkItemControl>())
                        {
                            var controlKey = $"{WitKey(processId, wit.WorkItemType.Name)}::{page.Label}::{section.Id}::{group.Label}::{control.Id}";
                            if (model.WorkItemControls.ContainsKey(controlKey))
                            {
                                model.WorkItemControls[controlKey] = control;
                            }
                            else
                            {
                                model.WorkItemControls.Add(controlKey, control);
                            }
                        }
                    }
                }
            }
        }
    }

    /// <summary>
    /// A source process chosen for migration, with the work item types to migrate from it.
    /// </summary>
    public sealed class SelectedProcess
    {
        public ProcessDefinition Process { get; set; }
        public List<string> WorkItemTypes { get; set; }
    }

    /// <summary>
    /// Turns the configured <see cref="ProcessDefinitionProcessorOptions.Processes"/> into the source processes to migrate.
    /// </summary>
    public static class ProcessSelection
    {
        public const string All = "*";

        /// <summary>
        /// No entries, or the key "*", select every custom (inherited) source process; system processes cannot be
        /// changed in the target, so "*" skips them. A process named explicitly is always selected and its work item
        /// type list wins over the one under "*".
        /// </summary>
        public static List<SelectedProcess> Select(IDictionary<string, List<string>> processes, IEnumerable<ProcessDefinition> sourceProcesses, Action<string> onMissing = null)
        {
            var available = sourceProcesses?.ToList() ?? new List<ProcessDefinition>();
            var filters = processes == null || processes.Count == 0
                ? new Dictionary<string, List<string>> { [All] = new List<string> { All } }
                : processes;
            var selected = new Dictionary<string, SelectedProcess>(StringComparer.OrdinalIgnoreCase);

            if (filters.TryGetValue(All, out var allTypes))
            {
                foreach (var proc in available.Where(p => !string.Equals(p.CustomizationType, "system", StringComparison.OrdinalIgnoreCase)))
                {
                    selected[proc.Name] = new SelectedProcess { Process = proc, WorkItemTypes = WorkItemTypesOrAll(allTypes) };
                }
            }
            foreach (var filter in filters.Where(f => f.Key != All))
            {
                var proc = available.FirstOrDefault(p => p.Name.Equals(filter.Key, StringComparison.OrdinalIgnoreCase));
                if (proc == null)
                {
                    onMissing?.Invoke(filter.Key);
                    continue;
                }
                selected[proc.Name] = new SelectedProcess { Process = proc, WorkItemTypes = WorkItemTypesOrAll(filter.Value) };
            }
            return selected.Values.ToList();
        }

        /// <summary>
        /// Work item types, pages, groups and controls are keyed per process, because two processes can each have a type of the same name.
        /// </summary>
        public static string WorkItemTypeKey(string processId, string workItemTypeName) => $"{processId}::{workItemTypeName}";

        /// <summary>
        /// Processes are selected by name ignoring case, so their maps are looked up the same way.
        /// </summary>
        public static Dictionary<string, string> CaseInsensitive(IDictionary<string, string> processMaps)
        {
            var maps = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            foreach (var map in processMaps ?? new Dictionary<string, string>())
            {
                maps[map.Key] = map.Value;
            }
            return maps;
        }

        private static List<string> WorkItemTypesOrAll(List<string> workItemTypes) =>
            workItemTypes ?? new List<string> { All };
    }

    public static class AsyncExt
    {
        public static Task ParallelForEachAsync<T>(this IEnumerable<T> source, int dop, Func<T, Task> body)
        {
            async Task AwaitPartition(IEnumerator<T> partition)
            {
                using (partition)
                {
                    while (partition.MoveNext())
                    { await body(partition.Current); }
                }
            }
            return Task.WhenAll(
                Partitioner
                    .Create(source)
                    .GetPartitions(dop)
                    .AsParallel()
                    .Select(p => AwaitPartition(p)));
        }
    }
}

