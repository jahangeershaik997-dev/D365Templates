# Lead Qualification Solution

**File:** `LeadQualificationSolution_1.0.0.0.zip`  
**Version:** 1.0.0.0  
**Type:** Unmanaged  
**Publisher:** NewPublisher (prefix: `new`)  
**Language:** English (1033)

---

## What This Solution Contains

A Dynamics 365 / Dataverse model-driven solution that adds AI-assisted lead scoring and validation tracking on top of the standard **Lead** entity. It ships as a self-contained unmanaged package ready to import into any Dataverse environment.

| Component | Count | Detail |
|---|---|---|
| Entities | 2 | `lead` (extended), `new_leadvalidation` (custom) |
| Custom fields | 13 | 5 on Lead, 8 on Lead Validation |
| Forms | 2 | One per entity |
| Views | 3 | AI Qualified Leads, Pending Validation, All Lead Validations |
| Business Rules | 3 | On the Lead entity |
| Security Role | 1 | Sales Lead Manager |
| Environment Variables | 3 | Azure Function URL, AI toggle, confidence threshold |
| Model-Driven App | 1 | Lead Qualification App (`new_leadqualificationapp`) |
| Sitemap | 1 | Two groups: Lead Management, Dashboards |

---

## Tables and Columns

### Table 1 — Lead (`lead`)

Extends the standard Lead entity. No structural changes; only adds 5 custom fields and a custom form.

| Column (logical name) | Display name | Type | Notes |
|---|---|---|---|
| `new_aiqualificationscore` | AI Qualification Score | Whole Number | 0–100; read-only on form |
| `new_aileadtemperature` | AI Lead Temperature | Choice | Hot / Warm / Cold; read-only on form |
| `new_aiscoredon` | AI Scored On | Date & Time | UserLocal; read-only on form |
| `new_aiscorereason` | AI Score Reason | Multiline Text | Max 2000 chars; hidden until score > 0 |
| `new_suggestedaction` | Suggested Action | Multiline Text | Max 1000 chars; hidden until score > 0 |

**Form — "Lead AI Qualification"**

| Tab | Section | Fields shown |
|---|---|---|
| Summary | Contact Information | Topic, Full Name, Email, Mobile Phone, Company Name |
| AI Qualification | AI Score Details | AI Qualification Score, AI Lead Temperature, AI Scored On |
| AI Qualification | AI Analysis | AI Score Reason (3 rows), Suggested Action (2 rows) |
| Header | — | Status Reason |
| Footer | — | Created On |

**View — "AI Qualified Leads"**  
Shows only active leads where temperature is Hot or Warm, sorted by AI score descending. Columns: Full Name, Email, AI Score, Temperature, Scored On.

---

### Table 2 — Lead Validation (`new_leadvalidation`)

A custom child entity. Each Lead can have many Lead Validation records (cascade delete: deleting the Lead deletes all its validations).

| Column (logical name) | Display name | Type | Notes |
|---|---|---|---|
| `new_leadvalidationid` | Lead Validation | Primary Key | System-required |
| `new_name` | Name | Text | Max 100 chars |
| `new_leadid` | Lead | Lookup → `lead` | Required; links to parent Lead |
| `new_validationstatus` | Validation Status | Choice | Pending / Valid / Invalid |
| `new_validationmessage` | Validation Message | Multiline Text | Max 2000 chars |
| `new_validatedon` | Validated On | Date & Time | UserLocal |
| `new_validatedby` | Validated By | Text | Max 200 chars; user or service name |
| `new_correlationid` | Correlation ID | Text | Max 100 chars; for request tracing |

**Relationship:** `new_lead_leadvalidation` — Many-to-One from `new_leadvalidation` to `lead`.  
Cascade delete is on; reparent and share do not cascade.

**Form — "Lead Validation"**

| Tab | Section | Fields shown |
|---|---|---|
| General | Validation Information | Status, Lead, Validated On, Validated By, Correlation ID |
| General | Validation Details | Validation Message (4 rows) |
| Header | — | Status (Active / Inactive) |
| Footer | — | Created On |

**Views**

| View | Default | Filter | Sort |
|---|---|---|---|
| Pending Validation | Yes | Status = Pending | Created On ASC |
| All Lead Validations | No | None | Created On DESC |

---

## Business Rules

All three rules fire on the **Lead** entity form (client-side, scope: Entity).

### Rule 1 — Require Phone if Email Empty

| | |
|---|---|
| Condition | `emailaddress1` is null |
| Action | Set `mobilephone` as **Required**; show error message: *"Phone required when email is empty"* |
| Else | (no else) |

### Rule 2 — Show AI Fields when Score Exists

| | |
|---|---|
| Condition | `new_aiqualificationscore` > 0 |
| Action (if true) | Make `new_aiscorereason` and `new_suggestedaction` **visible** |
| Action (if false) | Hide `new_aiscorereason` and `new_suggestedaction` |

This keeps the AI Analysis section clean until the AI has actually returned a result.

### Rule 3 — Lock AI Fields Always

| | |
|---|---|
| Condition | Always (no condition) |
| Action | Lock `new_aiqualificationscore`, `new_aileadtemperature`, `new_aiscorereason`, `new_aiscoredon`, `new_suggestedaction` to **read-only** |

AI fields are written only by the Azure Function integration; users cannot edit them manually.

---

## Environment Variables

Must be set after import before AI scoring can run.

| Schema name | Display name | Type | Default | Description |
|---|---|---|---|---|
| `new_AzureFunctionUrl` | Azure Function URL | Text | `https://placeholder.azurewebsites.net` | Endpoint for the AI scoring Azure Function |
| `new_EnableAIScoring` | Enable AI Scoring | Boolean | `true` | Master toggle to enable/disable AI scoring |
| `new_AIScoreConfidenceThreshold` | AI Score Confidence Threshold | Decimal | `0.6` | Minimum confidence (0.0–1.0) for a score to be accepted |

---

## Security Role — Sales Lead Manager

Grants organization-level access to the following:

| Table | Privileges |
|---|---|
| Lead | Create, Read, Write |
| Lead Validation (`new_leadvalidation`) | Read |
| Contact | Create, Read |
| Metadata (forms, views, attributes, option sets) | Read |

Assign this role to any user who needs to work with leads and see validation records but should not create or delete validations directly.

---

## Model-Driven App

**Name:** Lead Qualification App  
**Unique name:** `new_leadqualificationapp`

Sitemap has two navigation groups:

| Group | Sub-areas |
|---|---|
| Lead Management | Leads (default view), Lead Validations (Pending Validation view) |
| Dashboards | My Active Leads |

---

## How to Import

### Option A — Power Apps Maker Portal

1. Go to [make.powerapps.com](https://make.powerapps.com) and select your target environment.
2. Click **Solutions** in the left nav.
3. Click **Import solution** → **Browse** → select `LeadQualificationSolution_1.0.0.0.zip`.
4. Click **Next**, then **Import**. Wait for the progress dialog to complete.
5. After import, go to **Solutions** → **Lead Qualification Solution** → **Environment Variables**.
6. Set the value for `new_AzureFunctionUrl` to your Azure Function endpoint.
7. Optionally set `new_EnableAIScoring` and `new_AIScoreConfidenceThreshold`.

### Option B — PAC CLI

```bash
pac solution import --path "LeadQualificationSolution_1.0.0.0.zip" --environment <env-url>
```

Or, using the Dataverse connection:

```bash
pac auth create --url https://yourorg.crm.dynamics.com
pac solution import --path "LeadQualificationSolution_1.0.0.0.zip"
```

### Option C — PowerShell (Dataverse SDK)

```powershell
$conn = Get-CrmConnection -InteractiveMode
Import-CrmSolution -conn $conn -SolutionFilePath "LeadQualificationSolution_1.0.0.0.zip" -ActivatePlugIns $true
```

### Post-import checklist

- [ ] Environment variables configured (`new_AzureFunctionUrl` is required)
- [ ] **Sales Lead Manager** security role assigned to relevant users
- [ ] **Lead Qualification App** is visible in the app list and accessible
- [ ] Open a Lead record and confirm the **AI Qualification** tab appears
- [ ] Business rules active: navigate to Lead form, clear the Email field — Mobile Phone should become required

---

## How to Modify

This is an **unmanaged** solution. All components can be edited directly in the target environment.

### Add a new custom field to Lead

1. **Maker Portal:** Solutions → Lead Qualification Solution → Tables → Lead → Columns → New column.
2. Name it with the `new_` prefix (e.g., `new_industrysegment`).
3. Add it to the **Lead AI Qualification** form on the appropriate tab.
4. Publish all customizations.

### Change business rule logic

1. Solutions → Lead Qualification Solution → Tables → Lead → Business rules.
2. Open the rule, click **Edit**, modify conditions/actions, click **Save**, then **Activate**.
3. Rules are client-side; no server-side code is involved.

### Add a new view for Lead Validation

1. Solutions → Lead Qualification Solution → Tables → Lead Validation → Views → New view.
2. Select columns, add filter conditions, set a sort order.
3. Save and publish. Add the view to the **Lead Qualification App** sitemap if needed.

### Update the Azure Function endpoint

1. Solutions → Lead Qualification Solution → Environment Variables → `new_AzureFunctionUrl`.
2. Edit the current value (not the default value). Only the current value is used at runtime.

### Extend the AI score range or Temperature options

- The `new_aiqualificationscore` min/max (0–100) is set on the column definition. Change via Table → Lead → Columns → AI Qualification Score → edit min/max.
- The Temperature choice options (Hot/Warm/Cold) are in the `new_aileadtemperature` option set. Add options via Table → Lead → Columns → AI Lead Temperature → edit choices. Update business rules and Azure Function logic to handle new values.

### Regenerate a new version of this ZIP from source

Use the generator script to produce a fresh ZIP from the BaseSolution template:

```powershell
# From C:\Users\jhang\D365Templates\Scripts\
.\New-D365Solution.ps1 `
    -SolutionName "LeadQualificationSolution" `
    -PublisherName "NewPublisher" `
    -PublisherPrefix "new" `
    -Version "1.0.0.0" `
    -Tables "lead,new_leadvalidation" `
    -AppName "Lead Qualification App"
```

Then validate the output before importing:

```powershell
.\Validate-Solution.ps1 -ZipPath "C:\Users\jhang\D365Templates\Output\LeadQualificationSolution_1.0.0.0.zip"
```

---

## File Structure Inside the ZIP

```
LeadQualificationSolution_1.0.0.0.zip
├── solution.xml            # Manifest: UniqueName, Version, Publisher, RootComponents
├── customizations.xml      # All entity definitions, forms, views, business rules,
│                           # security role, environment variables, app module, sitemap
└── [Content_Types].xml     # OOXML package content-type registry
```

There are no WebResource files in this solution (no JavaScript or HTML assets). All AI integration is assumed to be handled server-side by the Azure Function referenced in the environment variable.
