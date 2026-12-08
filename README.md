# Find every Power Automate HTTP call before you tighten DLP

> **Use this when:** you are about to block or restrict the **HTTP / HTTP Webhook** connectors (or add DLP endpoint filtering), and you need to know which flows use built-in HTTP actions or *When a HTTP request is received* triggers, and which hosts they call.
> **Platforms:** Power Automate, Dataverse Web API, Power Automate admin API, Power Platform DLP, Azure Cloud Shell, any browser · **Effort:** 15–60 min depending on environments · **Risk:** Low (read-only)

## Why this exists
The Power Platform admin center **Inventory does not list built-in HTTP actions or HTTP request triggers** (they are built-in operations, not connectors). DLP can still block them. A DLP change based on inventory alone can switch off flows nobody knew were calling external endpoints. These tools read the **flow definitions** instead.

## Repository contents
| Path | What it does | Sign-in |
|---|---|---|
| [`browser/Flow-HTTP-Scan-Launcher.html`](browser/Flow-HTTP-Scan-Launcher.html) | Browser scan, no PowerShell. Drag **Scan flows for HTTP** to the bookmarks bar, paste environment URLs, **Build list**, then click the bookmark on each environment's WhoAmI tab. Downloads `<org>_FlowHttpScan.csv` per environment | Your browser session |
| [`browser/Scan-FlowHttp.bookmarklet.txt`](browser/Scan-FlowHttp.bookmarklet.txt) | The same bookmark as text | – |
| [`browser/Flow-HTTP-Analyzer.html`](browser/Flow-HTTP-Analyzer.html) | Offline page: open a scan CSV or a flow definition and review HTTP calls and hosts | None |
| [`scripts/Merge-FlowHttpScans.ps1`](scripts/Merge-FlowHttpScans.ps1) | Combine per-environment CSVs into one report | None |
| [`scripts/Get-FlowHttpUrls-CloudShell.ps1`](scripts/Get-FlowHttpUrls-CloudShell.ps1) | All environments from **Azure Cloud Shell (PowerShell)**; reads Dataverse **and** the Power Automate admin API, so it also finds flows not stored in Dataverse. `FlowHttpReport.xlsx` + CSVs | Cloud Shell account: Power Platform admin + Dataverse read on flows |
| [`scripts/Get-ConnectorInventory.ps1`](scripts/Get-ConnectorInventory.ps1) | Connectors used by every flow and canvas app, HTTP actions with resolved hosts, HTTP trigger URLs (masked), custom connectors. `Inventory.xlsx` + CSVs | Browser or device code |
| [`scripts/DLP-Commands.ps1`](scripts/DLP-Commands.ps1) | List policies, match connector IDs to names, export custom connectors, build an environment API endpoint rule | PowerApps admin module |
| [`docs/tools.md`](docs/tools.md) | Original tool notes and parameters |

All scans are **read-only**. Secret-looking URL parameters (`sig`, `code`, `key`, `token`, `secret`…) are **masked** in the output. Results still contain flow names, owners and URLs: store them in a restricted location.

---

## 1. Choose the tool
| Situation | Use |
|---|---|
| Azure PowerShell sign-in blocked by Conditional Access, no Cloud Shell | **Browser launcher + bookmarklet** (uses your existing browser session) |
| Cloud Shell allowed, many environments | **Get-FlowHttpUrls-CloudShell.ps1** |
| Want connectors for apps and flows too | **Get-ConnectorInventory.ps1** |
| Already have CSVs / exported definitions | **Flow-HTTP-Analyzer.html** |

## 2. Step by step (browser method)
1. Open `browser/Flow-HTTP-Scan-Launcher.html` locally.
2. Drag the **Scan flows for HTTP** button to the bookmarks bar.
3. Paste environment URLs (`https://<org>.crm.dynamics.com`, one per line) → **Build list**.
4. For each environment, open its link (WhoAmI page), click the bookmark → CSV downloads.
5. `.\scripts\Merge-FlowHttpScans.ps1 -Folder "$env:USERPROFILE\Downloads"` → one combined report.

## 3. Step by step (Cloud Shell)
```powershell
# Cloud Shell (PowerShell); upload the script first
./Get-FlowHttpUrls-CloudShell.ps1                                   # all environments
./Get-FlowHttpUrls-CloudShell.ps1 -EnvironmentUrls 'https://org.crm.dynamics.com'
./Get-FlowHttpUrls-CloudShell.ps1 -SkipFlowApi                       # Dataverse only
```

## 4. From scan to DLP policy
1. Group by **host**: internal APIs, SaaS vendors, Microsoft endpoints, unknown.
2. For each host decide: allow (endpoint filtering), move to a custom connector, or retire the flow.
3. Draft the **endpoint filtering allow-list** for HTTP from the approved hosts.
4. Run a DLP impact preview (see the [governance toolkit](https://github.com/kumarxanuj/power-platform-governance-toolkit) script 04 with `-SimulateBlock 'HTTP','HTTP Webhook'`).
5. Tell owners of BLOCKED / MIXED flows before saving the policy.
6. Apply the policy to non-prod first; watch flow failures for a week.

## 5. Findings & lessons
| # | Finding | Handling |
|---|---|---|
| F1 | HTTP connector showed in DLP but **not in Inventory**, which caused confusion about whether it was used | Scan definitions; never decide on inventory alone |
| F2 | Some flows exist only in the Power Automate service, not in Dataverse | Cloud Shell script reads both sources |
| F3 | Trigger URLs contain SAS signatures | Masked in all outputs |
| F4 | Locked-down tenant blocked the usual PowerShell sign-in | Browser bookmarklet path needs no PowerShell sign-in |
