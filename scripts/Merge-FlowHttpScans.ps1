# ============================================================================
#  Combines the <org>_FlowHttpScan.csv files (one per environment, made by the
#  "Scan flows for HTTP" bookmark) into one report across all environments.
#  No sign-in, no Azure PowerShell. Windows PowerShell 5.1 or PowerShell 7.
#
#  .\Merge-FlowHttpScans.ps1 -Folder "$env:USERPROFILE\Downloads"
#  .\Merge-FlowHttpScans.ps1 -Folder C:\temp\scans -EnvironmentList C:\temp\environments.txt
#
#  -EnvironmentList (optional): the same list pasted into the launcher page, one per line,
#  either "Display name, https://org.crm.dynamics.com" or just the URL. Used to add
#  environment names and to show which environments have not been scanned yet.
# ============================================================================
param(
  [Parameter(Mandatory = $true)][string]$Folder,
  [string]$EnvironmentList,
  [string]$OutFolder
)
$ErrorActionPreference = 'Stop'
if (-not $OutFolder) { $OutFolder = Join-Path $Folder 'FlowHttpReport' }
if (-not (Test-Path $OutFolder)) { New-Item -ItemType Directory -Path $OutFolder | Out-Null }

function Get-OrgKey([string]$u) { $m = [regex]::Match($u, 'https?://([^./]+)\.'); if ($m.Success) { $m.Groups[1].Value.ToLower() } else { $u.Trim().ToLower() } }

# ---- optional environment list ----
$names = @{}; $listed = @()
if ($EnvironmentList) {
  foreach ($line in Get-Content $EnvironmentList) {
    if (-not $line.Trim()) { continue }
    $m = [regex]::Match($line, '(https?://[^\s,;]+)')
    if (-not $m.Success) { continue }
    $url = $m.Groups[1].Value.TrimEnd('/')
    $name = $line.Replace($m.Groups[1].Value, '').Trim(" `t,;|")
    $k = Get-OrgKey $url
    $names[$k] = $(if ($name) { $name } else { $k }); $listed += [pscustomobject]@{ Key = $k; Name = $names[$k]; Url = $url }
  }
}

# ---- read scan files (newest file wins if an environment was scanned twice) ----
$files = Get-ChildItem -Path $Folder -Filter '*_FlowHttpScan*.csv' | Sort-Object LastWriteTime -Descending
$seen = @{}; $rows = New-Object System.Collections.Generic.List[object]
foreach ($f in $files) {
  $data = @(Import-Csv $f.FullName -Encoding UTF8)
  if (-not $data.Count) { continue }
  $k = Get-OrgKey ([string]$data[0].EnvironmentUrl)
  if ($seen.ContainsKey($k)) { continue }
  $seen[$k] = $f.Name
  foreach ($r in $data) {
    $r | Add-Member -NotePropertyName Environment -NotePropertyValue $(if ($names.ContainsKey($k)) { $names[$k] } else { $k }) -Force
    $rows.Add($r)
  }
}
Write-Host "Scan files used: $($seen.Count)" -ForegroundColor Cyan

$lead = @('Environment', 'EnvironmentUrl', 'Flow', 'State', 'Owner')
$actions    = @($rows | Where-Object RecordType -eq 'HttpAction'    | Select-Object ($lead + 'ActionPath','ActionType','Method','Authentication','HeaderNames','ResolveStatus','ResolvedHost','ResolvedUri','OriginalUri','Sources','CallsAFlowTrigger','FlowId','Modified'))
$triggers   = @($rows | Where-Object RecordType -eq 'HttpTrigger'   | Select-Object ($lead + 'Trigger','Method','WhoCanTrigger','FlowId','Modified'))
$connectors = @($rows | Where-Object RecordType -eq 'ConnectorUsed' | Select-Object ($lead + 'ConnectorOrBuiltIn','FlowId'))

$byHost = @($actions | Group-Object ResolvedHost | Sort-Object Count -Descending | ForEach-Object {
  [pscustomobject]@{
    Host = $_.Name; Actions = $_.Count
    Flows = @($_.Group | Select-Object -ExpandProperty FlowId -Unique).Count
    LiveFlows = @($_.Group | Where-Object { $_.State -match '^(1|Activated|On)$' } | Select-Object -ExpandProperty FlowId -Unique).Count
    Environments = (@($_.Group | Select-Object -ExpandProperty Environment -Unique) -join '; ')
  } })
$byConnector = @($connectors | Group-Object ConnectorOrBuiltIn | Sort-Object Count -Descending | ForEach-Object {
  [pscustomobject]@{ ConnectorOrBuiltIn = $_.Name; Flows = $_.Count; Environments = (@($_.Group | Select-Object -ExpandProperty Environment -Unique) -join '; ') } })
$byEnv = @($rows | Group-Object Environment | Sort-Object Name | ForEach-Object {
  $g = $_.Group
  [pscustomobject]@{
    Environment = $_.Name
    HttpActions = @($g | Where-Object RecordType -eq 'HttpAction').Count
    HttpTriggers = @($g | Where-Object RecordType -eq 'HttpTrigger').Count
    FlowsWithHttp = @($g | Where-Object RecordType -eq 'HttpAction' | Select-Object -ExpandProperty FlowId -Unique).Count
    ScanFile = $seen[(Get-OrgKey ([string]$g[0].EnvironmentUrl))]
  } })
$missing = @($listed | Where-Object { -not $seen.ContainsKey($_.Key) } | Select-Object Name, Url)

$out = [ordered]@{ ByEnvironment = $byEnv; ByHost = $byHost; ByConnector = $byConnector; HttpActions = $actions; HttpTriggers = $triggers; ConnectorsUsed = $connectors; NotScannedYet = $missing }
foreach ($k in $out.Keys) { $out[$k] | Export-Csv (Join-Path $OutFolder "$k.csv") -NoTypeInformation -Encoding UTF8 }

if (Get-Module -ListAvailable -Name ImportExcel) {
  Import-Module ImportExcel
  $xl = Join-Path $OutFolder 'FlowHttpReport.xlsx'
  if (Test-Path $xl) { Remove-Item $xl -Force }
  foreach ($k in $out.Keys) {
    $d = @($out[$k]); if (-not $d.Count) { $d = @([pscustomobject]@{ Info = 'No rows' }) }
    $d | Export-Excel -Path $xl -WorksheetName $k -AutoSize -AutoFilter -FreezeTopRow -BoldTopRow
  }
  Write-Host "Excel workbook: $xl" -ForegroundColor Cyan
} else { Write-Host 'ImportExcel module not installed, so only CSV files were written (open them in Excel).' -ForegroundColor Yellow }

Write-Host ''
Write-Host "Environments scanned: $($seen.Count)$(if ($listed.Count) { " of $($listed.Count) listed  (not scanned yet: $($missing.Count))" })"
Write-Host "HTTP actions: $($actions.Count) | HTTP request triggers: $($triggers.Count) | Distinct hosts: $($byHost.Count)"
foreach ($h in ($byHost | Select-Object -First 15)) { Write-Host ('{0,5}  {1}' -f $h.Actions, $h.Host) }
Write-Host "Report folder: $OutFolder" -ForegroundColor Cyan