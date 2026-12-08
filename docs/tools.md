# DLP and HTTP connector scan

The admin center Inventory does not show built-in **HTTP** actions or **When a HTTP request is received** triggers.
Use these tools to find every flow that uses them and the addresses the HTTP actions call, before DLP endpoint rules.

| File | What it does | Sign-in |
|---|---|---|
| **Flow-HTTP-Scan-Launcher.html** | Browser scan. Open the page, drag **Scan flows for HTTP** to the bookmarks bar, paste the environment URLs, **Build list**, then on each environment's WhoAmI tab click the bookmark. Downloads `<org>_FlowHttpScan.csv` per environment. | Your browser session, no PowerShell |
| Scan-FlowHttp.bookmarklet.txt | The same bookmark as text: create a bookmark and paste this as its URL | – |
| Merge-FlowHttpScans.ps1 | Combines the per-environment CSVs into one report: `.\Merge-FlowHttpScans.ps1 -Folder "$env:USERPROFILE\Downloads" [-EnvironmentList C:\temp\environments.txt]` | None |
| Flow-HTTP-Analyzer.html | Offline page: open a scan CSV / flow definition and review HTTP calls and hosts | None |
| Get-FlowHttpUrls-CloudShell.ps1 | All environments at once from **Azure Cloud Shell (PowerShell)**; reads Dataverse and the Power Automate admin API, so it also finds flows not stored in Dataverse. Output `FlowHttpReport.xlsx` + CSVs. `./Get-FlowHttpUrls-CloudShell.ps1 [-OnlyEnvironments 'Apps Production'] [-EnvironmentUrls 'https://org.crm.dynamics.com'] [-SkipFlowApi]` | Cloud Shell account: Power Platform admin + a Dataverse role that can read flows |
| Get-ConnectorInventory.ps1 | Connectors used by every flow and canvas app, HTTP actions with resolved hosts, HTTP trigger URLs (masked), custom connectors. Fill the SETTINGS block (`$TenantId`, environments, output folder). Output `Inventory.xlsx` + CSVs | Browser or device code |
| DLP-Commands.ps1 | List policies, match connector IDs to names, export custom connectors, build an environment API endpoint rule | PowerApps admin module |

All scans are read-only. Secret-looking URL parameters (sig, code, key, token, secret...) are masked in the output.
Results contain flow names, owners and URLs: keep them in a restricted location.

The governance toolkit (folder 14) also has `03-Export-HttpEndpoints.ps1` and `04-Export-DlpImpact.ps1` for the impact check before a policy change.
