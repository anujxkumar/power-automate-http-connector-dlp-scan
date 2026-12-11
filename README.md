# Find every Power Automate HTTP call before you tighten DLP

> **Use this when:** you are about to block or restrict the **HTTP / HTTP Webhook** connectors (or add DLP endpoint filtering), and you need to know which flows use built-in HTTP actions or *When a HTTP request is received* triggers, and which hosts they call.
> **Platforms:** Power Automate, Dataverse Web API, Power Automate admin API, Power Platform DLP, Azure Cloud Shell, any browser · **Effort:** 15–60 min depending on environments · **Risk:** Low (read-only)

> [!NOTE]
> **In plain words:** Before you block Power Automate flows from calling outside websites, you need to know which flows do it. Microsoft's built-in inventory misses these calls, so blocking them blindly can break things nobody knew about. These tools read every flow and list exactly which ones call out, and where to.
>
> **Who it helps:** Power Platform admins about to tighten data loss prevention (DLP) rules.  
> **What you end up with:** A clear list of affected flows and web addresses before you change any rules.  
> **Real-world size:** 15–60 minutes, read-only.

**At a glance**

```mermaid
flowchart LR
  A["All environments"] --> B["Scan flows for<br/>HTTP actions"]
  B --> C["List endpoints<br/>and owners"]
  C --> D["Impact report"]
  D --> E["Apply DLP policy<br/>block or allow-list"]
```

## Contents
- [Repository files](#repository-files)
- [1. Overview & scope](#1-overview--scope)
- [2. Review / discovery](#2-review--discovery)
- [3. Planning: choose the tool](#3-planning-choose-the-tool)
- [4. Method A: browser bookmarklet (no PowerShell)](#4-method-a-browser-bookmarklet-no-powershell)
- [5. Method B: Azure Cloud Shell](#5-method-b-azure-cloud-shell)
- [6. Method C: full connector inventory](#6-method-c-full-connector-inventory)
- [7. From scan to DLP policy](#7-from-scan-to-dlp-policy)
- [8. Validation & testing](#8-validation--testing)
- [9. Rollback](#9-rollback)
- [10. Findings & exceptions](#10-findings--exceptions)
- [11. Lessons learned](#11-lessons-learned)
- [References](#references)

## Repository files
| Path | What it does | Sign-in | Used in |
|---|---|---|---|
| [`browser/Flow-HTTP-Scan-Launcher.html`](browser/Flow-HTTP-Scan-Launcher.html) | Builds a list of environment links and gives you the **Scan flows for HTTP** bookmark | Your browser session | [Method A](#4-method-a-browser-bookmarklet-no-powershell) |
| [`browser/Scan-FlowHttp.bookmarklet.txt`](browser/Scan-FlowHttp.bookmarklet.txt) | The same bookmark as text (for browsers that block dragging) | – | [Method A](#4-method-a-browser-bookmarklet-no-powershell) |
| [`browser/Flow-HTTP-Analyzer.html`](browser/Flow-HTTP-Analyzer.html) | Offline page: open a scan CSV or a flow definition and review HTTP calls and hosts | None | [Section 7](#7-from-scan-to-dlp-policy) |
| [`scripts/Merge-FlowHttpScans.ps1`](scripts/Merge-FlowHttpScans.ps1) | Combines the per-environment CSVs into one report | None | [Method A](#4-method-a-browser-bookmarklet-no-powershell) |
| [`scripts/Get-FlowHttpUrls-CloudShell.ps1`](scripts/Get-FlowHttpUrls-CloudShell.ps1) | Scans all environments from Cloud Shell; reads Dataverse **and** the Power Automate admin API | Cloud Shell account | [Method B](#5-method-b-azure-cloud-shell) |
| [`scripts/Get-ConnectorInventory.ps1`](scripts/Get-ConnectorInventory.ps1) | Connectors used by every flow and canvas app, HTTP actions with resolved hosts, HTTP trigger URLs (masked), custom connectors | Browser or device code | [Method C](#6-method-c-full-connector-inventory) |
| [`scripts/DLP-Commands.ps1`](scripts/DLP-Commands.ps1) | List policies, match connector IDs to names, export custom connectors, build an environment API endpoint rule | PowerApps admin module | [Section 7](#7-from-scan-to-dlp-policy) |
| [`docs/tools.md`](docs/tools.md) | Original tool notes and parameters | – | – |

All scans are **read-only**. Secret-looking URL parameters (`sig`, `code`, `key`, `token`, `secret`…) are **masked** in the output. Results still contain flow names, owners and URLs, so store them somewhere restricted.

---

## 1. Overview & scope
The Power Platform admin center **inventory doesn't list built-in HTTP actions or HTTP request triggers**: they are built-in operations, not connectors. DLP can still block them. A DLP change based on inventory alone can switch off flows nobody knew were calling external endpoints. These tools read the **flow definitions** instead.

**In scope:** cloud flows (solution-aware and not), HTTP and HTTP Webhook actions, *When a HTTP request is received* triggers, custom connectors' backend URLs, canvas app connectors.
**Out of scope:** changing the DLP policy itself (that's a deliberate admin step in [section 7](#7-from-scan-to-dlp-policy)).

## 2. Review / discovery
| Check | How | Why it matters |
|---|---|---|
| Is Azure PowerShell sign-in allowed? | Try `Connect-AzAccount`; check sign-in logs for CA blocks | Decides between Method A and B/C |
| Is Cloud Shell allowed? | Open [shell.azure.com](https://shell.azure.com) | Method B needs it |
| Your role | Power Platform Administrator, plus read access to the *Process* (flow) table in each Dataverse environment | Otherwise flows are missed |
| Environment list | Admin center → Environments → export, or [`Get-AdminPowerAppEnvironment`](https://learn.microsoft.com/powershell/module/microsoft.powerapps.administration.powershell/get-adminpowerappenvironment) | Input for every method |
| Existing DLP policies | [`DLP-Commands.ps1`](scripts/DLP-Commands.ps1) section 1 | Shows which environments a change would hit |

## 3. Planning: choose the tool
| Situation | Use |
|---|---|
| Azure PowerShell sign-in blocked by Conditional Access, no Cloud Shell | **Method A** (browser launcher + bookmarklet, uses your existing browser session) |
| Cloud Shell allowed, many environments | **Method B** ([`Get-FlowHttpUrls-CloudShell.ps1`](scripts/Get-FlowHttpUrls-CloudShell.ps1)) |
| You also want connectors for apps and flows | **Method C** ([`Get-ConnectorInventory.ps1`](scripts/Get-ConnectorInventory.ps1)) |
| You already have CSVs or exported flow definitions | [`Flow-HTTP-Analyzer.html`](browser/Flow-HTTP-Analyzer.html) only |

---

## 4. Method A: browser bookmarklet (no PowerShell)
1. Download and open [`browser/Flow-HTTP-Scan-Launcher.html`](browser/Flow-HTTP-Scan-Launcher.html) locally (double-click).
2. Drag the **Scan flows for HTTP** button to the bookmarks bar. If dragging is blocked, create a bookmark by hand and paste the text from [`Scan-FlowHttp.bookmarklet.txt`](browser/Scan-FlowHttp.bookmarklet.txt) as its URL.
3. Paste the environment URLs, one per line (`https://<org>.crm.dynamics.com` or `Display name, https://<org>.crm.dynamics.com`), and select **Build list**.
4. For each environment: open its link (it opens the Dataverse *WhoAmI* page, which signs you in), then click the bookmark. A file `<org>_FlowHttpScan.csv` downloads.
5. Combine the files with [`Merge-FlowHttpScans.ps1`](scripts/Merge-FlowHttpScans.ps1). With `-EnvironmentList` (the same list you pasted in step 3) it adds names and shows environments not scanned yet:
   ```powershell
   .\scripts\Merge-FlowHttpScans.ps1 -Folder "$env:USERPROFILE\Downloads"
   .\scripts\Merge-FlowHttpScans.ps1 -Folder C:\temp\scans -EnvironmentList C:\temp\environments.txt
   ```
   Output goes to `<Folder>\FlowHttpReport\` (or `-OutFolder`).

## 5. Method B: Azure Cloud Shell
1. Open [Cloud Shell](https://shell.azure.com) in **PowerShell** mode, signed in as a Power Platform admin.
2. Upload [`Get-FlowHttpUrls-CloudShell.ps1`](scripts/Get-FlowHttpUrls-CloudShell.ps1) (Manage files → Upload).
3. Run it:
   ```powershell
   ./Get-FlowHttpUrls-CloudShell.ps1                                                 # all environments
   ./Get-FlowHttpUrls-CloudShell.ps1 -EnvironmentUrls 'https://contoso.crm.dynamics.com'
   ./Get-FlowHttpUrls-CloudShell.ps1 -OnlyEnvironments 'Prod','UAT'
   ./Get-FlowHttpUrls-CloudShell.ps1 -SkipFlowApi                                     # Dataverse only
   ```
4. Download the results from `~/clouddrive/FlowHttpReport/` (`FlowHttpReport.xlsx` + CSVs), or `-OutDir` if you set one.

It reads both Dataverse and the Power Automate admin API, so it also finds flows that aren't stored in Dataverse.

## 6. Method C: full connector inventory
1. Open [`Get-ConnectorInventory.ps1`](scripts/Get-ConnectorInventory.ps1) and fill in the **SETTINGS** block at the top:
   ```powershell
   $TenantId             = '<tenant ID>'
   $OnlyEnvironmentNames = @()          # empty = all, or @('Apps Production')
   $OutDir               = 'C:\temp\Connector'
   $LoginMethod          = 'Browser'    # or 'DeviceCode'
   $IncludeApps          = $true        # canvas apps' connectors
   $IncludeTriggerUrls   = $true        # "When a HTTP request is received" URLs (masked)
   $ResolveCreatorNames  = $true        # look up creators in Microsoft Graph
   ```
2. Run it in Windows PowerShell 5.1 or PowerShell 7. It installs `Az.Accounts` for the current user if missing and opens a browser sign-in (use the **admin** account).
3. Open `C:\temp\Connector\Inventory.xlsx` (plus CSVs).

---

## 7. From scan to DLP policy
1. Open the merged report (or a single CSV) in [`Flow-HTTP-Analyzer.html`](browser/Flow-HTTP-Analyzer.html) and group by **host**: internal APIs, SaaS vendors, Microsoft endpoints, unknown.
2. For each host decide: **allow** (endpoint filtering), **move** to a custom connector, or **retire** the flow.
3. Draft the HTTP **endpoint filtering** allow-list from the approved hosts. For calls to the environment's own Power Platform API, build the rule with `Get-EnvironmentApiRule` from [`DLP-Commands.ps1`](scripts/DLP-Commands.ps1):
   ```powershell
   Get-EnvironmentApiRule '00000000-0000-0000-0000-000000000000'
   # https://000000000000000000000000000000.00.environment.api.powerplatform.com:443/*
   ```
4. Match connector IDs from the inventory to the names in the policy, and export custom connectors with their backend URLs (sections 2 and 3 of [`DLP-Commands.ps1`](scripts/DLP-Commands.ps1)):
   ```powershell
   Add-PowerAppsAccount
   Get-DlpPolicy | Select-Object displayName, name, environmentType, lastModifiedTime
   ```
5. Run a DLP impact preview: script `04` of the [governance toolkit](https://github.com/anujxkumar/power-platform-governance-toolkit/tree/main/script-pack) with `-SimulateBlock 'HTTP','HTTP Webhook'`, or the DLP view of the [management app](https://github.com/anujxkumar/power-platform-management-app).
6. Tell owners of BLOCKED / MIXED flows before saving the policy.
7. Apply the policy to **non-production first** and watch flow failures for a week, then production.

## 8. Validation & testing
| # | Test | Expected |
|---|---|---|
| 1 | Create a test flow with one HTTP action to `https://example.com/api` | It appears in the scan with host `example.com` |
| 2 | A flow with *When a HTTP request is received* | Listed with its trigger URL, `sig` value masked |
| 3 | Compare flow counts per environment with Power Automate admin | Same, or explained (flows outside Dataverse appear only in Method B) |
| 4 | After the DLP change in non-prod | Only flows on the BLOCKED list are suspended |

## 9. Rollback
The scans change nothing. If a DLP change goes wrong: edit the policy, move the connector back to its previous group (or remove the endpoint rule), save, then turn the suspended flows back on (they don't restart by themselves).

## 10. Findings & exceptions
| # | Finding | Handling |
|---|---|---|
| F1 | HTTP connector showed in DLP but **not in inventory**, which caused confusion about whether it was used | Scan definitions; never decide on inventory alone |
| F2 | Some flows exist only in the Power Automate service, not in Dataverse | Method B reads both sources |
| F3 | Trigger URLs contain SAS signatures | Masked in all outputs |
| F4 | Locked-down tenant blocked the usual PowerShell sign-in | Method A needs no PowerShell sign-in |

## 11. Lessons learned
1. Inventory tells you which **connectors** are used, not which **built-in actions**. Read the definitions.
2. Group by host, not by flow: the decisions are per endpoint.
3. Non-prod first, and give owners the BLOCKED list before you save.

---

## Symptoms and error messages this guide helps with

If you searched for one of these, you're in the right place:

- **Find all Power Automate flows that use the HTTP action or HTTP trigger**: Inventory scripts.
- **Flows suspended after a DLP policy blocks the HTTP connector**: Impact check before tightening DLP.
- **Power Platform DLP policy for HTTP connectors**: Rollout approach.

## References
- [Data policies (DLP) overview](https://learn.microsoft.com/power-platform/admin/wp-data-loss-prevention)
- [Connector endpoint filtering](https://learn.microsoft.com/power-platform/admin/connector-endpoint-filtering)
- [Connector classification](https://learn.microsoft.com/power-platform/admin/dlp-connector-classification)
- [Combined effect of multiple data policies](https://learn.microsoft.com/power-platform/admin/dlp-combined-effect-multiple-policies)
- [Manage data policies (create, edit)](https://learn.microsoft.com/power-platform/admin/prevent-data-loss)
- [Power Platform inventory](https://learn.microsoft.com/power-platform/admin/power-platform-inventory)
- [HTTP connector in Azure Logic Apps / Power Automate](https://learn.microsoft.com/azure/connectors/connectors-native-http)
- [Work with cloud flows using code (Dataverse workflow table)](https://learn.microsoft.com/power-automate/manage-flows-with-code)
- [PowerShell support for Power Apps (admin module)](https://learn.microsoft.com/power-platform/admin/powerapps-powershell)
- [Azure Cloud Shell overview](https://learn.microsoft.com/azure/cloud-shell/overview)
- [Microsoft.PowerApps.Administration.PowerShell reference](https://learn.microsoft.com/powershell/module/microsoft.powerapps.administration.powershell/)
