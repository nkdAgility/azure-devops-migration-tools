/**
 * Azure DevOps Migration Tools Configuration Wizard
 *
 * Builds itself only from the configuration schema (configuration.schema.json): every type name,
 * property name, description, default and allowed value it shows or writes is the schema's own.
 * If the schema cannot be loaded, it says so rather than showing other data.
 */

const escapeHtml = (value) =>
  String(value ?? "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;");

const typesOf = (node) => (Array.isArray(node?.type) ? node.type : node?.type ? [node.type] : []);
const mainType = (node) => typesOf(node).find((t) => t !== "null") || (node?.properties ? "object" : "string");
const isNullable = (node) => typesOf(node).includes("null");

// The schema-driven presets. Each names a schema endpoint type and processor type; a preset whose
// types are not in the schema is not offered.
const PRESETS = [
  {
    key: "workitems",
    name: "Work Items",
    icon: "fas fa-tasks",
    description: "Migrate work items, with their history, attachments and links, from one project to another.",
    endpointType: "TfsTeamProjectEndpoint",
    processorType: "TfsWorkItemMigrationProcessor",
  },
  {
    key: "pipelines",
    name: "Pipelines",
    icon: "fas fa-code-branch",
    description: "Migrate build and release pipelines, task groups, variable groups and service connections.",
    endpointType: "AzureDevOpsEndpoint",
    processorType: "AzureDevOpsPipelineProcessor",
  },
];

class ConfigurationWizard {
  constructor(schemaURL) {
    this.schemaURL = schemaURL;
    this.steps = ["Migration Type", "Endpoints", "Processors", "Field Mapping", "Advanced", "Review"];
    this.currentStep = 1;
    this.schema = null;
    this.schemaText = "";
    this.endpointTypes = [];
    this.processorTypes = [];
    this.state = {
      migrationType: null,
      endpoints: [], // { name, type, values }
      processors: [], // { type, values }
      settings: {}, // values for Serilog.MinimumLevel, MigrationTools.Version, MigrationTools.UserAgentLabel
    };
    this.errors = [];
    window.wizard = this;
    this.init();
  }

  get app() {
    return document.getElementById("config-wizard-app");
  }

  async init() {
    try {
      const response = await fetch(this.schemaURL);
      if (!response.ok) throw new Error(`${response.status} ${response.statusText}`);
      this.schemaText = await response.text();
      this.schema = JSON.parse(this.schemaText);
      this.readSchema();
    } catch (error) {
      console.error("Configuration wizard: the schema could not be loaded", error);
      this.app.innerHTML = `
        <div class="alert alert-danger">
          <i class="fas fa-exclamation-triangle me-2"></i>
          <strong>The configuration wizard could not load the configuration schema</strong>
          (<code>${escapeHtml(this.schemaURL)}</code>: ${escapeHtml(error.message)}).
          The wizard builds itself from the schema, so it cannot run without it. Reload the page to try again.
        </div>`;
      return;
    }
    this.app.addEventListener("input", (e) => this.onFieldChange(e));
    this.app.addEventListener("change", (e) => this.onFieldChange(e));
    this.app.addEventListener("click", (e) => this.onClick(e));
    this.render();
  }

  // ---------------------------------------------------------------- schema

  readSchema() {
    const migrationTools = this.schema?.properties?.MigrationTools?.properties;
    if (!migrationTools) throw new Error("the schema has no MigrationTools section");
    this.migrationToolsSchema = migrationTools;
    this.endpointTypes = migrationTools.Endpoints?.additionalProperties?.anyOf || [];
    this.processorTypes = migrationTools.Processors?.items?.anyOf || [];
    if (this.endpointTypes.length === 0 || this.processorTypes.length === 0) {
      throw new Error("the schema lists no endpoint or processor types");
    }
  }

  endpointSchema(type) {
    return this.endpointTypes.find((e) => e.title === type);
  }

  processorSchema(type) {
    return this.processorTypes.find((p) => p.title === type);
  }

  // The property that names the type (EndpointType, ProcessorType): a single-value enum equal to the title.
  discriminator(typeSchema) {
    return Object.entries(typeSchema?.properties || {}).find(([, p]) => Array.isArray(p.enum) && p.enum.length === 1 && p.enum[0] === typeSchema.title)?.[0];
  }

  // A property that names an endpoint (SourceName, TargetName): the schema describes it as an `IEndpoint`.
  isEndpointReference(propSchema) {
    return /IEndpoint/.test(propSchema?.description || "") && mainType(propSchema) === "string";
  }

  // The allowed values of a property: its enum, or the names in a case-insensitive enum pattern,
  // written with the casing the schema itself uses for them.
  allowedValues(propSchema) {
    if (Array.isArray(propSchema?.enum)) return propSchema.enum;
    const match = /\(\?:(.*)\)/.exec(propSchema?.pattern || "");
    if (!match) return null;
    const names = match[1]
      .split("|")
      .filter((alt) => alt.startsWith("["))
      .map((alt) => alt.replace(/\[(.)(.)\]/g, "$2"));
    if (names.length === 0) return null;
    return names.map((lower) => {
      const found = this.schemaText.match(new RegExp(`\\b${lower}\\b`, "gi")) || [];
      return found.find((w) => w !== w.toLowerCase() && w !== w.toUpperCase()) || found.find((w) => w !== w.toLowerCase()) || lower;
    });
  }

  // ---------------------------------------------------------------- forms

  // Renders the fields of an object schema. `path` is where the values live in this.state, as a dotted path.
  renderFields(objectSchema, values, path, { skip = [], endpointNames = null } = {}) {
    const props = Object.entries(objectSchema?.properties || {}).filter(([name]) => !skip.includes(name));
    const required = objectSchema?.required || [];
    const main = props.filter(([name]) => required.includes(name));
    const more = props.filter(([name]) => !required.includes(name));
    const render = ([name, prop]) => this.renderField(name, prop, values?.[name], `${path}.${name}`, required.includes(name), endpointNames);
    return `
      ${main.map(render).join("")}
      ${
        more.length
          ? `<details class="wizard-more-options mt-2">
               <summary>More options (${more.length})</summary>
               ${more.map(render).join("")}
             </details>`
          : ""
      }`;
  }

  renderField(name, prop, value, path, required, endpointNames) {
    const type = mainType(prop);
    const id = `f-${path.replace(/[^A-Za-z0-9]/g, "-")}`;
    const label = `<label class="wizard-form-label" for="${id}">${escapeHtml(name)}${required ? ' <span class="text-danger">*</span>' : ""}</label>`;
    const help = prop.description ? `<div class="wizard-form-help">${escapeHtml(prop.description)}</div>` : "";
    const current = value !== undefined ? value : prop.default;
    const allowed = this.allowedValues(prop);

    if (type === "object" && prop.properties) {
      return `
        <fieldset class="config-subsection wizard-form-group">
          <legend class="wizard-form-label">${escapeHtml(name)}${required ? ' <span class="text-danger">*</span>' : ""}</legend>
          ${help}
          ${this.renderFields({ properties: prop.properties, required: prop.required }, value || {}, path)}
        </fieldset>`;
    }
    if (type === "boolean") {
      return `
        <div class="form-check wizard-form-group">
          <input class="form-check-input" type="checkbox" id="${id}" data-path="${path}" data-kind="boolean" ${current ? "checked" : ""}>
          <label class="form-check-label" for="${id}">${escapeHtml(name)}</label>
          ${help}
        </div>`;
    }
    if (endpointNames && this.isEndpointReference(prop)) {
      return `
        <div class="wizard-form-group">
          ${label}
          <select class="form-select" id="${id}" data-path="${path}" data-kind="string">
            <option value="">(none)</option>
            ${endpointNames.map((n) => `<option value="${escapeHtml(n)}" ${n === current ? "selected" : ""}>${escapeHtml(n)}</option>`).join("")}
          </select>
          ${help}
        </div>`;
    }
    if (allowed) {
      return `
        <div class="wizard-form-group">
          ${label}
          <select class="form-select" id="${id}" data-path="${path}" data-kind="string">
            <option value="">${required ? "(choose)" : "(not set)"}</option>
            ${allowed.map((v) => `<option value="${escapeHtml(v)}" ${String(current ?? "").toLowerCase() === String(v).toLowerCase() ? "selected" : ""}>${escapeHtml(v)}</option>`).join("")}
          </select>
          ${help}
        </div>`;
    }
    if (type === "integer" || type === "number") {
      return `
        <div class="wizard-form-group">
          ${label}
          <input type="number" class="form-control" id="${id}" data-path="${path}" data-kind="${type}" value="${escapeHtml(current ?? "")}">
          ${help}
        </div>`;
    }
    if (type === "array" || type === "object") {
      const text = value !== undefined ? (typeof value === "string" ? value : JSON.stringify(value, null, 2)) : "";
      const example = prop.default !== undefined ? JSON.stringify(prop.default) : type === "array" ? "[]" : "{}";
      return `
        <div class="wizard-form-group">
          ${label}
          <textarea class="form-control font-monospace" rows="3" id="${id}" data-path="${path}" data-kind="json" placeholder="${escapeHtml(example)}">${escapeHtml(text)}</textarea>
          <div class="wizard-form-help">JSON ${type}. ${escapeHtml(prop.description || "")}</div>
        </div>`;
    }
    const multiline = /query|wiql/i.test(name);
    const secret = /token|password|secret/i.test(name);
    return `
      <div class="wizard-form-group">
        ${label}
        ${
          multiline
            ? `<textarea class="form-control" rows="3" id="${id}" data-path="${path}" data-kind="string">${escapeHtml(current ?? "")}</textarea>`
            : `<input type="${secret ? "password" : "text"}" class="form-control" id="${id}" data-path="${path}" data-kind="string" value="${escapeHtml(current ?? "")}" autocomplete="off">`
        }
        ${help}
      </div>`;
  }

  onFieldChange(e) {
    const el = e.target;
    const path = el.dataset?.path;
    if (!path) return;
    let value;
    switch (el.dataset.kind) {
      case "boolean":
        value = el.checked;
        break;
      case "integer":
      case "number":
        value = el.value === "" ? undefined : Number(el.value);
        break;
      case "json":
        value = el.value.trim() === "" ? undefined : el.value; // parsed when the configuration is built
        break;
      default:
        value = el.value === "" ? undefined : el.value;
    }
    this.setPath(path, value);
    if (el.dataset.rerender) this.renderStep();
  }

  setPath(path, value) {
    const parts = path.split(".");
    let target = this.state;
    for (let i = 0; i < parts.length - 1; i++) {
      const key = parts[i];
      if (target[key] === undefined || target[key] === null) target[key] = {};
      target = target[key];
    }
    target[parts[parts.length - 1]] = value;
  }

  // ---------------------------------------------------------------- layout

  render() {
    const percent = Math.round((this.currentStep / this.steps.length) * 100);
    this.app.innerHTML = `
      <div class="config-wizard">
        <div class="wizard-progress">
          <div class="progress"><div class="progress-bar bg-primary" role="progressbar" style="width: ${percent}%"></div></div>
          <div class="d-flex justify-content-between mt-2">
            <small class="text-muted">Step ${this.currentStep} of ${this.steps.length}</small>
            <small class="text-muted">${percent}% Complete</small>
          </div>
        </div>
        <ol class="wizard-steps">
          ${this.steps
            .map((title, i) => {
              const n = i + 1;
              const cls = n < this.currentStep ? "completed" : n === this.currentStep ? "active" : "";
              return `<li class="wizard-step ${cls}"><span class="wizard-step-circle">${n < this.currentStep ? '<i class="fas fa-check"></i>' : n}</span><span class="wizard-step-label">${title}</span></li>`;
            })
            .join("")}
        </ol>
        <div class="wizard-content">
          <div id="wizard-errors"></div>
          <div id="wizard-step-content"></div>
          <div class="wizard-navigation">
            <button type="button" class="btn btn-outline-secondary wizard-nav-button" data-action="prev" ${this.currentStep === 1 ? "disabled" : ""}>
              <i class="fas fa-arrow-left me-2"></i>Previous
            </button>
            <div class="text-center"><small class="text-muted">Step ${this.currentStep} of ${this.steps.length}</small></div>
            ${
              this.currentStep < this.steps.length
                ? `<button type="button" class="btn btn-primary wizard-nav-button" data-action="next">Next <i class="fas fa-arrow-right ms-2"></i></button>`
                : `<button type="button" class="btn btn-primary wizard-nav-button" data-action="download"><i class="fas fa-download me-2"></i>Download</button>`
            }
          </div>
        </div>
      </div>`;
    this.renderStep();
  }

  renderStep() {
    const content = document.getElementById("wizard-step-content");
    const loaders = [null, this.step1, this.step2, this.step3, this.step4, this.step5, this.step6];
    content.innerHTML = loaders[this.currentStep].call(this);
    this.showErrors();
  }

  showErrors() {
    const box = document.getElementById("wizard-errors");
    if (!box) return;
    box.innerHTML = this.errors.length
      ? `<div class="alert alert-danger"><i class="fas fa-exclamation-triangle me-2"></i><strong>Fix these to continue:</strong><ul class="mb-0">${this.errors.map((e) => `<li>${escapeHtml(e)}</li>`).join("")}</ul></div>`
      : "";
  }

  onClick(e) {
    const el = e.target.closest("[data-action]");
    if (!el) return;
    const { action, index, value } = el.dataset;
    switch (action) {
      case "next":
        this.errors = this.validateStep(this.currentStep);
        if (this.errors.length) return this.showErrors();
        this.currentStep++;
        return this.render();
      case "prev":
        this.errors = [];
        this.currentStep--;
        return this.render();
      case "choose-type":
        return this.chooseMigrationType(value);
      case "add-endpoint":
        return this.addNamedEndpoint();
      case "remove-endpoint":
        this.state.endpoints.splice(Number(index), 1);
        return this.renderStep();
      case "add-processor":
        return this.addProcessor();
      case "remove-processor":
        this.state.processors.splice(Number(index), 1);
        return this.renderStep();
      case "copy":
        return navigator.clipboard.writeText(document.getElementById("configPreview").textContent).then(() => (el.textContent = "Copied"));
      case "download":
        return this.download();
    }
  }

  // ---------------------------------------------------------------- step 1: migration type

  availablePresets() {
    return PRESETS.filter((p) => this.endpointSchema(p.endpointType) && this.processorSchema(p.processorType));
  }

  preset() {
    return this.availablePresets().find((p) => p.key === this.state.migrationType) || null;
  }

  step1() {
    const options = [
      ...this.availablePresets().map((p) => ({
        ...p,
        badge: '<span class="badge bg-info ms-2">Pre-configured</span>',
        detail: `<strong>Endpoints:</strong> ${p.endpointType} &nbsp;|&nbsp; <strong>Processor:</strong> ${p.processorType}`,
      })),
      {
        key: "custom",
        name: "Custom",
        icon: "fas fa-cogs",
        description: "Name your own endpoints and add any processors, for migrations that need more than one processor or endpoint.",
        badge: '<span class="badge bg-success ms-2">Flexible</span>',
        detail: `Choose from ${this.endpointTypes.length} endpoint types and ${this.processorTypes.length} processors.`,
      },
    ];
    return `
      <h2 class="text-primary mb-4">Choose Your Migration Type</h2>
      <p class="lead mb-4">This decides which endpoints and processors the wizard sets up.</p>
      <div class="config-section">
        ${options
          .map(
            (o) => `
          <div class="config-option mb-3 ${this.state.migrationType === o.key ? "selected" : ""}" data-action="choose-type" data-value="${o.key}" role="button" tabindex="0">
            <div class="d-flex align-items-start">
              <div class="me-3"><i class="${o.icon} text-primary" style="font-size: 2rem;"></i></div>
              <div class="flex-grow-1">
                <div class="config-option-title mb-2">${o.name}${o.badge}</div>
                <div class="config-option-description mb-2">${o.description}</div>
                <small class="text-muted">${o.detail}</small>
              </div>
            </div>
          </div>`,
          )
          .join("")}
      </div>`;
  }

  chooseMigrationType(key) {
    if (this.state.migrationType !== key) {
      this.state.migrationType = key;
      this.state.endpoints = [];
      this.state.processors = [];
      const preset = this.preset();
      if (preset) {
        const processor = this.processorSchema(preset.processorType);
        const sourceName = processor.properties?.SourceName?.default || "Source";
        const targetName = processor.properties?.TargetName?.default || "Target";
        this.state.endpoints = [
          { name: sourceName, type: preset.endpointType, values: {} },
          { name: targetName, type: preset.endpointType, values: {} },
        ];
        this.state.processors = [{ type: preset.processorType, values: { Enabled: true } }];
      }
    }
    this.errors = [];
    this.renderStep();
  }

  // ---------------------------------------------------------------- step 2: endpoints

  step2() {
    const preset = this.preset();
    if (preset) {
      return `
        <h2 class="text-primary mb-4">Configure ${preset.endpointType}</h2>
        <p class="lead mb-4">Set up the connections to your source and target projects.</p>
        <div class="alert alert-info mb-4"><i class="fas fa-lock me-2"></i>${escapeHtml(this.endpointSchema(preset.endpointType).description || "")}</div>
        <div class="row">
          ${this.state.endpoints
            .map(
              (ep, i) => `
            <div class="col-lg-6">
              <div class="config-section">
                <h3><i class="fas ${i === 0 ? "fa-upload text-success" : "fa-download text-info"} me-2"></i>${escapeHtml(ep.name)}</h3>
                ${this.renderConstrainedEndpointForm(i)}
              </div>
            </div>`,
            )
            .join("")}
        </div>
        ${this.securityNote()}`;
    }
    return `
      <h2 class="text-primary mb-4">Configure Named Endpoints</h2>
      <p class="lead mb-4">Add the endpoints your processors read from and write to. Processors refer to them by name.</p>
      <div class="config-section">
        <div class="row g-2 align-items-end mb-3">
          <div class="col-md-4">
            <label class="wizard-form-label" for="newEndpointName">Name</label>
            <input type="text" class="form-control" id="newEndpointName" placeholder="${this.state.endpoints.length === 0 ? "Source" : this.state.endpoints.length === 1 ? "Target" : "Name"}">
          </div>
          <div class="col-md-5">
            <label class="wizard-form-label" for="newEndpointType">Endpoint type</label>
            <select class="form-select" id="newEndpointType">
              ${this.endpointTypes.map((e) => `<option value="${escapeHtml(e.title)}">${escapeHtml(e.title)}</option>`).join("")}
            </select>
          </div>
          <div class="col-md-3">
            <button type="button" class="btn btn-primary w-100" data-action="add-endpoint"><i class="fas fa-plus me-2"></i>Add Endpoint</button>
          </div>
        </div>
        <div id="namedEndpointsContainer">${this.renderExistingNamedEndpoints()}</div>
      </div>
      ${this.securityNote()}`;
  }

  securityNote() {
    return `
      <div class="alert alert-warning mt-4">
        <i class="fas fa-shield-alt me-2"></i>
        <strong>Security note:</strong> everything you type stays in your browser and goes only into the file you download.
        Prefer <code>EntraId</code> authentication, which keeps no secret in the file.
      </div>`;
  }

  // The form for one endpoint of a pre-configured type: the type is fixed, its fields come from the schema.
  renderConstrainedEndpointForm(index) {
    const ep = this.state.endpoints[index];
    const schema = this.endpointSchema(ep.type);
    return `
      <div class="alert alert-secondary"><strong>EndpointType:</strong> ${escapeHtml(ep.type)} (locked)</div>
      ${this.renderFields(schema, ep.values, `endpoints.${index}.values`, { skip: [this.discriminator(schema), "Name"] })}`;
  }

  addNamedEndpoint() {
    const nameInput = document.getElementById("newEndpointName");
    const name = (nameInput.value || nameInput.placeholder).trim();
    const type = document.getElementById("newEndpointType").value;
    this.errors = [];
    if (!name || name === "Name") this.errors.push("Give the endpoint a name.");
    else if (this.state.endpoints.some((e) => e.name.toLowerCase() === name.toLowerCase())) this.errors.push(`There is already an endpoint named ${name}.`);
    if (!this.endpointSchema(type)) this.errors.push(`${type} is not an endpoint type in the schema.`);
    if (!this.errors.length) this.state.endpoints.push({ name, type, values: {} });
    this.renderStep();
  }

  renderExistingNamedEndpoints() {
    if (this.state.endpoints.length === 0) {
      return '<div class="alert alert-info">No endpoints yet. Name one, choose its type and click "Add Endpoint".</div>';
    }
    return this.state.endpoints
      .map((ep, i) => {
        const schema = this.endpointSchema(ep.type);
        return `
        <div class="config-subsection mb-3">
          <div class="d-flex justify-content-between align-items-center mb-2">
            <h4 class="mb-0">${escapeHtml(ep.name)} <small class="text-muted">${escapeHtml(ep.type)}</small></h4>
            <button type="button" class="btn btn-sm btn-outline-danger" data-action="remove-endpoint" data-index="${i}"><i class="fas fa-trash me-1"></i>Remove</button>
          </div>
          <div class="wizard-form-help mb-2">${escapeHtml(schema?.description || "")}</div>
          ${this.renderFields(schema, ep.values, `endpoints.${i}.values`, { skip: [this.discriminator(schema), "Name"] })}
        </div>`;
      })
      .join("");
  }

  // ---------------------------------------------------------------- step 3: processors

  step3() {
    const preset = this.preset();
    if (preset) {
      return `
        <h2 class="text-primary mb-4">Configure ${preset.processorType}</h2>
        <p class="lead mb-4">The processor is set by the migration type; set its options below.</p>
        <div class="config-section processor-config-form">${this.renderProcessorConfigForm(0)}</div>`;
    }
    return `
      <h2 class="text-primary mb-4">Select and Configure Processors</h2>
      <p class="lead mb-4">Add processors in the order they should run. Each reads from and writes to the endpoints you named.</p>
      <div class="config-section">
        <div class="row g-2 align-items-end mb-3">
          <div class="col-md-9">
            <label class="wizard-form-label" for="newProcessorType">Processor</label>
            <select class="form-select" id="newProcessorType">
              ${this.processorTypes.map((p) => `<option value="${escapeHtml(p.title)}">${escapeHtml(p.title)}</option>`).join("")}
            </select>
          </div>
          <div class="col-md-3">
            <button type="button" class="btn btn-primary w-100" data-action="add-processor"><i class="fas fa-plus me-2"></i>Add Processor</button>
          </div>
        </div>
        <div id="selectedProcessorsList">${this.renderSelectedProcessorsConfig()}</div>
      </div>`;
  }

  renderProcessorConfigForm(index) {
    const proc = this.state.processors[index];
    const schema = this.processorSchema(proc.type);
    return `
      <div class="wizard-form-help mb-3">${escapeHtml(schema?.description || "")}</div>
      ${this.renderFields(schema, proc.values, `processors.${index}.values`, {
        skip: [this.discriminator(schema)],
        endpointNames: this.state.endpoints.map((e) => e.name),
      })}`;
  }

  addProcessor() {
    const type = document.getElementById("newProcessorType").value;
    const schema = this.processorSchema(type);
    if (!schema) return;
    const values = { Enabled: true };
    // Point the processor at the first two named endpoints, where the schema says it reads and writes endpoints.
    const names = this.state.endpoints.map((e) => e.name);
    Object.entries(schema.properties || {}).forEach(([prop, p]) => {
      if (!this.isEndpointReference(p)) return;
      const wanted = names.find((n) => n === p.default) ?? (/^Source/i.test(prop) ? names[0] : names[1] ?? names[0]);
      if (wanted) values[prop] = wanted;
    });
    this.state.processors.push({ type, values });
    this.errors = [];
    this.renderStep();
  }

  renderSelectedProcessorsConfig() {
    if (this.state.processors.length === 0) {
      return '<div class="alert alert-info"><i class="fas fa-info-circle me-2"></i>No processors yet. Choose one and click "Add Processor".</div>';
    }
    return this.state.processors
      .map(
        (proc, i) => `
        <div class="config-subsection mb-3">
          <div class="d-flex justify-content-between align-items-center mb-2">
            <h4 class="mb-0">${i + 1}. ${escapeHtml(proc.type)}</h4>
            <button type="button" class="btn btn-sm btn-outline-danger" data-action="remove-processor" data-index="${i}"><i class="fas fa-trash me-1"></i>Remove</button>
          </div>
          ${this.renderProcessorConfigForm(i)}
        </div>`,
      )
      .join("");
  }

  // ---------------------------------------------------------------- step 4: field maps

  step4() {
    return `
      <h2 class="text-primary mb-4">Field Mapping</h2>
      <div class="alert alert-info">
        The wizard does not add field maps yet: the configuration schema does not describe them fully enough to write one the tool can run.
        Fields are migrated as they are. To change field values during the migration, add field maps to <code>CommonTools.FieldMappingTool</code>
        in the downloaded file, as described in the <a href="../../reference/tools/fieldmappingtool/">Field Mapping Tool</a> reference.
      </div>`;
  }

  // ---------------------------------------------------------------- step 5: advanced

  advancedSchema() {
    const serilog = this.schema.properties.Serilog?.properties || {};
    const mt = this.migrationToolsSchema;
    return {
      properties: {
        ...(serilog.MinimumLevel ? { MinimumLevel: serilog.MinimumLevel } : {}),
        ...(mt.Version ? { Version: mt.Version } : {}),
        ...(mt.UserAgentLabel ? { UserAgentLabel: mt.UserAgentLabel } : {}),
      },
      required: ["MinimumLevel", "Version"].filter((n) => n === "MinimumLevel" ? serilog.MinimumLevel : mt.Version),
    };
  }

  step5() {
    if (this.state.settings.MinimumLevel === undefined) this.state.settings.MinimumLevel = "Information";
    if (this.state.settings.Version === undefined) this.state.settings.Version = "16.0";
    return `
      <h2 class="text-primary mb-4">Advanced Configuration</h2>
      <p class="lead mb-4">Logging and run settings for the whole configuration.</p>
      <div class="config-section">${this.renderFields(this.advancedSchema(), this.state.settings, "settings")}</div>`;
  }

  // ---------------------------------------------------------------- step 6: review

  step6() {
    let json;
    try {
      json = JSON.stringify(this.buildConfiguration(), null, 2);
    } catch (error) {
      return `<div class="alert alert-danger">${escapeHtml(error.message)}</div>`;
    }
    return `
      <h2 class="text-primary mb-4">Review and Download Configuration</h2>
      <div class="config-section">
        <div class="d-flex justify-content-between align-items-center mb-3">
          <h3>configuration.json</h3>
          <div>
            <button type="button" class="btn btn-outline-primary btn-sm me-2" data-action="copy"><i class="fas fa-copy me-1"></i>Copy</button>
            <button type="button" class="btn btn-primary btn-sm" data-action="download"><i class="fas fa-download me-1"></i>Download</button>
          </div>
        </div>
        <pre class="config-preview" id="configPreview">${escapeHtml(json)}</pre>
      </div>
      <div class="alert alert-success">
        <i class="fas fa-check-circle me-2"></i><strong>Next steps:</strong>
        <ol class="mb-0 mt-2">
          <li>Save the file as <code>configuration.json</code>.</li>
          <li>Run <code>devopsmigration execute --config configuration.json</code>.</li>
        </ol>
      </div>`;
  }

  // ---------------------------------------------------------------- validation and output

  // Values the user set, cleaned: empty values dropped, JSON fields parsed, nested objects kept only when they hold something.
  cleanValues(objectSchema, values, label, problems) {
    const out = {};
    const required = objectSchema?.required || [];
    Object.entries(objectSchema?.properties || {}).forEach(([name, prop]) => {
      let value = values?.[name];
      // A required value the user left as shown is written as the schema's default.
      if (value === undefined && required.includes(name) && prop.default !== undefined) value = prop.default;
      const type = mainType(prop);
      if (type === "object" && prop.properties) {
        const nested = this.cleanValues({ properties: prop.properties }, value || {}, `${label} ${name}`, problems);
        if (Object.keys(nested).length) out[name] = nested;
        return;
      }
      if (value === undefined || value === "") return;
      if ((type === "array" || type === "object") && typeof value === "string") {
        try {
          value = JSON.parse(value);
        } catch {
          problems.push(`${label}: ${name} is not valid JSON.`);
          return;
        }
      }
      out[name] = value;
    });
    return out;
  }

  // Missing required values, by the schema's `required` lists (nested objects included).
  missingRequired(objectSchema, values, skip, label) {
    const problems = [];
    (objectSchema?.required || []).forEach((name) => {
      if (skip.includes(name)) return;
      const prop = objectSchema.properties?.[name] || {};
      const value = values?.[name] ?? prop.default;
      const empty = value === undefined || value === null || value === "" || (typeof value === "object" && Object.keys(value).length === 0 && mainType(prop) === "object");
      if (empty) problems.push(`${label}: ${name} is required.`);
    });
    return problems;
  }

  validateStep(step) {
    const problems = [];
    if (step === 1 && !this.state.migrationType) problems.push("Choose a migration type.");
    if (step === 2) {
      if (this.state.endpoints.length === 0) problems.push("Add at least one endpoint.");
      this.state.endpoints.forEach((ep) => {
        const schema = this.endpointSchema(ep.type);
        const cleaned = this.cleanValues(schema, ep.values, ep.name, problems);
        problems.push(...this.missingRequired(schema, cleaned, [this.discriminator(schema)], `${ep.name} (${ep.type})`));
      });
    }
    if (step === 3) {
      if (this.state.processors.length === 0) problems.push("Add at least one processor.");
      const names = this.state.endpoints.map((e) => e.name);
      this.state.processors.forEach((proc, i) => {
        const schema = this.processorSchema(proc.type);
        const label = `${i + 1}. ${proc.type}`;
        const cleaned = this.cleanValues(schema, proc.values, label, problems);
        problems.push(...this.missingRequired(schema, cleaned, [this.discriminator(schema)], label));
        Object.entries(schema.properties || {}).forEach(([prop, p]) => {
          if (this.isEndpointReference(p) && cleaned[prop] && !names.includes(cleaned[prop])) problems.push(`${label}: ${prop} names ${cleaned[prop]}, which is not one of your endpoints.`);
        });
      });
    }
    if (step === 5) {
      problems.push(...this.missingRequired(this.advancedSchema(), this.state.settings, [], "Advanced"));
    }
    return problems;
  }

  buildConfiguration() {
    const problems = [];
    const typed = (schema, type, values, label) => {
      const key = this.discriminator(schema);
      return { ...(key ? { [key]: type } : {}), ...this.cleanValues(schema, values, label, problems) };
    };
    const endpoints = {};
    this.state.endpoints.forEach((ep) => {
      const schema = this.endpointSchema(ep.type);
      const { Name, ...rest } = typed(schema, ep.type, ep.values, ep.name);
      endpoints[ep.name] = rest;
    });
    const processors = this.state.processors.map((proc, i) => typed(this.processorSchema(proc.type), proc.type, proc.values, `${i + 1}. ${proc.type}`));
    if (problems.length) throw new Error(problems.join(" "));
    const s = this.state.settings;
    return {
      $schema: "https://devopsmigration.io/schema/configuration.schema.json",
      Serilog: { MinimumLevel: s.MinimumLevel || "Information" },
      MigrationTools: {
        Version: s.Version || "16.0",
        ...(s.UserAgentLabel ? { UserAgentLabel: s.UserAgentLabel } : {}),
        Endpoints: endpoints,
        Processors: processors,
        CommonTools: {},
      },
    };
  }

  download() {
    const text = JSON.stringify(this.buildConfiguration(), null, 2);
    const url = URL.createObjectURL(new Blob([text], { type: "application/json" }));
    const a = document.createElement("a");
    a.href = url;
    a.download = "configuration.json";
    document.body.appendChild(a);
    a.click();
    a.remove();
    URL.revokeObjectURL(url);
  }
}

const startWizard = () => new ConfigurationWizard(window.migrationToolsData?.schemaURL || "/schema/configuration.schema.json");
if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", startWizard);
else startWizard();
