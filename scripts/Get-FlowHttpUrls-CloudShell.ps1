# ============================================================================
#  Flow HTTP URL inventory for ALL environments - run in Azure Cloud Shell (PowerShell).
#
#  HOW TO RUN
#   1. Sign in to https://portal.azure.com with the admin account, open Cloud Shell
#      (the >_ icon at the top), choose PowerShell. Cloud Shell is already signed in,
#      so there is no Connect-AzAccount and no local Azure PowerShell.
#   2. Upload this file (Manage files > Upload), then run:
#        ./Get-FlowHttpUrls-CloudShell.ps1
#      Options:
#        -OnlyEnvironments 'Apps Production','ResearchApps Testing'
#        -EnvironmentUrls  'https://org1.crm.dynamics.com','https://org2.crm.dynamics.com'
#   3. Download the results: Manage files > Download, path shown at the end
#      (FlowHttpReport/FlowHttpReport.xlsx, or the CSV files).
#
#  Needs: Power Platform admin (to list all environments) and a Dataverse role that can
#  read flows in each environment (System Administrator / System Customizer).
#  Flows are read from Dataverse AND from the Power Automate admin API, so flows that are not
#  stored in Dataverse (common in the Default environment, and in environments without a
#  Dataverse database) are still found. Use -SkipFlowApi to read Dataverse only.
#  Read-only: GET requests only. Secret-looking URL parameters are masked in the output.
# ============================================================================
param(
  [string[]]$OnlyEnvironments = @(),
  [string[]]$EnvironmentUrls = @(),
  [switch]$SkipFlowApi,
  [string]$OutDir = $(if (Test-Path "$HOME/clouddrive") { "$HOME/clouddrive/FlowHttpReport" } else { "$HOME/FlowHttpReport" })
)
$ErrorActionPreference = 'Stop'
if (-not (Test-Path $OutDir)) { New-Item -ItemType Directory -Path $OutDir | Out-Null }

function Get-Token([string]$resource) {
  $t = (Get-AzAccessToken -ResourceUrl $resource -ErrorAction Stop).Token
  if ($t -is [System.Security.SecureString]) { $t = [System.Net.NetworkCredential]::new('', $t).Password }
  [string]$t
}
function Invoke-Paged([string]$url, [hashtable]$headers) {
  while ($url) {
    $res = $null
    for ($try = 1; $try -le 6; $try++) {
      try { $res = Invoke-RestMethod -Method Get -Uri $url -Headers $headers; break }
      catch {
        $code = 0; try { $code = [int]$_.Exception.Response.StatusCode } catch { }
        if ($try -lt 6 -and $code -in @(0, 429, 500, 502, 503, 504)) { Start-Sleep -Seconds (5 * $try) } else { throw }
      }
    }
    foreach ($v in @($res.value)) { $v }
    $url = $null
    foreach ($k in @('@odata.nextLink', 'nextLink')) { if ($res.PSObject.Properties.Name -contains $k -and $res.$k) { $url = [string]$res.$k } }
  }
}
function Get-AllActions($actions, [string]$path) {
  if (-not $actions) { return }
  foreach ($p in $actions.PSObject.Properties) {
    $a = $p.Value
    $here = if ($path) { "$path > $($p.Name)" } else { [string]$p.Name }
    [pscustomobject]@{ Name = [string]$p.Name; Path = $here; Action = $a }
    if ($a.actions)         { Get-AllActions $a.actions $here }
    if ($a.else.actions)    { Get-AllActions $a.else.actions "$here (else)" }
    if ($a.default.actions) { Get-AllActions $a.default.actions "$here (default)" }
    if ($a.cases) { foreach ($c in $a.cases.PSObject.Properties) { Get-AllActions $c.Value.actions "$here (case $($c.Name))" } }
  }
}
function ConvertTo-Text($v) { if ($null -eq $v) { '' } elseif ($v -is [string]) { $v } else { $v | ConvertTo-Json -Depth 20 -Compress } }
function Hide-Secrets([string]$u) {
  if (-not $u) { return $u }
  [regex]::Replace($u, '(?i)([?&](?:sig|code|key|apikey|api_key|token|access_token|secret|client_secret|password|pwd)=)[^&''"\s]*', '$1***')
}
function Get-EnvName([string]$display) { $m = [regex]::Match($display, '\(([^)]+)\)\s*$'); if ($m.Success) { $m.Groups[1].Value } else { $display } }
function Expand-Env([string]$s, $env) {
  $w = [regex]::Match($s.Trim(), "^@parameters\('([^']*)'\)$")
  if ($w.Success -and $env.ContainsKey((Get-EnvName $w.Groups[1].Value))) { return [string]$env[(Get-EnvName $w.Groups[1].Value)] }
  foreach ($m in [regex]::Matches($s, "parameters\('([^']*)'\)")) {
    $d = $m.Groups[1].Value; $k = Get-EnvName $d
    if ($env.ContainsKey($k)) { $s = $s.Replace("@{parameters('$d')}", [string]$env[$k]).Replace("parameters('$d')", "'" + $env[$k] + "'") }
  }
  $s
}
function Resolve-Uri([string]$uri, $env, $vars, $composes) {
  $r = $uri; $src = @()
  foreach ($m in [regex]::Matches($uri, "parameters\('([^']*)'\)")) {
    $k = Get-EnvName $m.Groups[1].Value
    if ($env.ContainsKey($k)) { $src += "env var $k" } else { $src += "env var $k (no value found)" }
  }
  $r = Expand-Env $r $env
  foreach ($m in [regex]::Matches($r, "variables\('([^']*)'\)")) {
    $n = $m.Groups[1].Value
    if ($vars.ContainsKey($n)) {
      $v = [string]$vars[$n]; $src += "$n = " + (Expand-Env $v $env)
      if ($v -match '^initial: ([^@|]*)$') { $r = $r.Replace("@{variables('$n')}", $Matches[1]).Replace("variables('$n')", "'" + $Matches[1] + "'") }
    } else { $src += "$n = (not found in this flow)" }
  }
  foreach ($m in [regex]::Matches($r, "outputs\('([^']*)'\)")) {
    $n = $m.Groups[1].Value
    if ($composes.ContainsKey($n)) { $src += "outputs($n) = " + (Expand-Env ([string]$composes[$n]) $env) } else { $src += "outputs($n) = (value only known at run time)" }
  }
  $hostKnown = $r -match 'https?://[A-Za-z0-9\.\-]+'
  if (-not $uri) { $st = '(no URL)' }
  elseif (($r -match "triggerBody\(\)|triggerOutputs\(\)|body\('") -and -not $hostKnown) { $st = 'Run-time value from trigger/previous action (check run history)' }
  elseif ($r -match 'variables\(|outputs\(') { $st = if ($hostKnown) { 'Host known; parts come from variables/outputs' } else { 'From variable/output (see Sources)' } }
  elseif ($r -match '@\{|^@') { $st = if ($hostKnown) { 'Host known; other expressions remain' } else { 'Expression (partly resolved)' } }
  elseif ($src.Count -gt 0) { $st = 'Resolved from environment variable' }
  else { $st = 'Static URL in definition' }
  $h = [regex]::Match($r, 'https?://([A-Za-z0-9\.\-]+)')
  if (-not $h.Success) { $h = [regex]::Match(($src -join ' '), 'https?://([A-Za-z0-9\.\-]+)') }
  [pscustomobject]@{ Uri = $r; Status = $st; Host = $(if ($h.Success) { $h.Groups[1].Value } else { '(dynamic)' }); Sources = ($src -join '; ') }
}

function Add-FlowRows($w, $envVars, [string]$envName, [string]$envUrl) {
    if (-not $w.clientdata) { return }
    try { $def = ($w.clientdata | ConvertFrom-Json).properties.definition } catch { Write-Host "Could not parse: $($w.name)" -ForegroundColor Yellow; return }
    if (-not $def) { return }
    $sc = [string]$w.statecode; $state = if ($sc -match '^\d+$' -and $states.ContainsKey([int]$sc)) { $states[[int]$sc] } else { $sc }
    $base = [ordered]@{ Environment = $envName; EnvironmentUrl = $envUrl; Flow = $w.name; FlowId = $w.workflowid; State = $state; Owner = [string]$w.owninguser.fullname; Modified = $w.modifiedon }

    $all = @(Get-AllActions $def.actions '')
    $vars = @{}; $composes = @{}
    foreach ($i in $all) {
      $a = $i.Action
      if ($a.type -eq 'InitializeVariable') { foreach ($v in @($a.inputs.variables)) { $vars[[string]$v.name] = 'initial: ' + (ConvertTo-Text $v.value) } }
      elseif ($a.type -eq 'SetVariable') { $n = [string]$a.inputs.name; $add = 'set to: ' + (ConvertTo-Text $a.inputs.value); $vars[$n] = $(if ($vars.ContainsKey($n)) { $vars[$n] + ' | ' + $add } else { $add }) }
      elseif ($a.type -eq 'Compose') { $composes[$i.Name] = ConvertTo-Text $a.inputs }
    }

    $used = New-Object System.Collections.Generic.HashSet[string]
    foreach ($t in @($def.triggers.PSObject.Properties)) {
      $tv = $t.Value
      if ($tv.type -eq 'Request') {
        if ($tv.kind -eq 'Http') {
          [void]$used.Add('BUILT-IN: When a HTTP request is received')
          $row = [ordered]@{} + $base; $row.Trigger = $t.Name; $row.Method = $(if ($tv.inputs.method) { $tv.inputs.method } else { 'ANY' })
          $wct = [string]$tv.inputs.triggerAuthenticationType; if (-not $wct) { $wct = 'All' }
          $row.WhoCanTrigger = @{ All = 'Anyone (no sign-in, key in URL)'; Tenant = 'Any user in my tenant'; SpecificUsers = 'Specific users in my tenant' }[$wct]; if (-not $row.WhoCanTrigger) { $row.WhoCanTrigger = $wct }
          $triggers.Add([pscustomobject]$row)
        } else { [void]$used.Add("BUILT-IN: Request trigger, kind $($tv.kind) (not a DLP connector unless Teams webhook)") }
      }
      elseif ($tv.type -eq 'Http' -or $tv.type -eq 'HttpWebhook') {
        # HTTP / HTTP Webhook used as the TRIGGER: the URL is in the trigger's inputs
        $hook = $tv.type -eq 'HttpWebhook'
        $src = $(if ($hook) { $tv.inputs.subscribe } else { $tv.inputs })
        [void]$used.Add($(if ($hook) { 'BUILT-IN: HTTP Webhook (trigger)' } else { 'BUILT-IN: HTTP (trigger)' }))
        $turi = ConvertTo-Text $src.uri
        if ($hook -and $tv.inputs.unsubscribe.uri) { $turi += '   [unsubscribe: ' + (ConvertTo-Text $tv.inputs.unsubscribe.uri) + ']' }
        $tr = Resolve-Uri $turi $envVars $vars $composes
        $row = [ordered]@{} + $base
        $row.ActionPath = "(trigger) $($t.Name)"
        $row.ActionType = $(if ($hook) { 'HTTP Webhook trigger' } else { 'HTTP trigger' }) + $(if ($tv.recurrence) { " (polls every $($tv.recurrence.interval) $($tv.recurrence.frequency))" } else { '' })
        $row.Method = [string]$src.method
        $row.Authentication = $(if ($src.authentication.type) { [string]$src.authentication.type } else { 'None' })
        $row.HeaderNames = $(if ($src.headers) { (@($src.headers.PSObject.Properties.Name) -join ', ') } else { '' })
        $row.ResolveStatus = $tr.Status; $row.ResolvedHost = $tr.Host; $row.ResolvedUri = Hide-Secrets $tr.Uri; $row.OriginalUri = Hide-Secrets $turi
        $row.Sources = Hide-Secrets $tr.Sources
        $row.CallsAFlowTrigger = [bool]($tr.Uri -match 'logic\.azure\.com|api\.flow\.microsoft\.com|environment\.api\.powerplatform\.com')
        $actions.Add([pscustomobject]$row)
      }
      elseif ($tv.inputs.host.apiId) { [void]$used.Add(([string]$tv.inputs.host.apiId).Split('/')[-1]) }
    }

    foreach ($i in $all) {
      $a = $i.Action; $t = [string]$a.type; $apiId = [string]$a.inputs.host.apiId; $op = [string]$a.inputs.host.operationId
      if ($t -eq 'Workflow') { [void]$used.Add('BUILT-IN: Run a Child Flow (depends on HTTP)') }
      if ($apiId) { [void]$used.Add($apiId.Split('/')[-1]) }
      $kind = $null; $uri = ''; $method = ''; $auth = ''; $hdr = ''
      if ($t -eq 'Http') {
        $kind = 'HTTP'; $uri = ConvertTo-Text $a.inputs.uri; $method = [string]$a.inputs.method
        $auth = $(if ($a.inputs.authentication.type) { [string]$a.inputs.authentication.type } else { 'None' })
        if ($a.inputs.headers) { $hdr = (@($a.inputs.headers.PSObject.Properties.Name) -join ', ') }
        [void]$used.Add('BUILT-IN: HTTP')
      } elseif ($t -eq 'HttpWebhook') {
        $kind = 'HTTP Webhook'; $uri = ConvertTo-Text $a.inputs.subscribe.uri; $method = [string]$a.inputs.subscribe.method
        if ($a.inputs.unsubscribe.uri) { $uri += '   [unsubscribe: ' + (ConvertTo-Text $a.inputs.unsubscribe.uri) + ']' }
        [void]$used.Add('BUILT-IN: HTTP Webhook')
      } elseif ($t -eq 'OpenApiConnection' -and ($apiId -like '*shared_webcontents*' -or $op -match '^(HttpRequest|HttpRequestV2|SendHttpRequest|InvokeHttp)$')) {
        # HTTP with Entra ID, SharePoint "Send an HTTP request", Office 365 Groups/Outlook "Send an HTTP request"
        $kind = 'Connector HTTP: ' + $apiId.Split('/')[-1] + ' / ' + $op
        foreach ($p in @($a.inputs.parameters.PSObject.Properties)) {
          if ($p.Name -match 'url|uri|dataset|base') { $uri += $(if ($uri) { ' + ' } else { '' }) + (ConvertTo-Text $p.Value) }
          if ($p.Name -match 'method') { $method = ConvertTo-Text $p.Value }
        }
        $auth = 'Connection'
      }
      if (-not $kind) { continue }
      $r = Resolve-Uri $uri $envVars $vars $composes
      $row = [ordered]@{} + $base
      $row.ActionPath = $i.Path; $row.ActionType = $kind; $row.Method = $method; $row.Authentication = $auth; $row.HeaderNames = $hdr
      $row.ResolveStatus = $r.Status; $row.ResolvedHost = $r.Host; $row.ResolvedUri = Hide-Secrets $r.Uri; $row.OriginalUri = Hide-Secrets $uri
      $row.Sources = Hide-Secrets $r.Sources
      $row.CallsAFlowTrigger = [bool]($r.Uri -match 'logic\.azure\.com|api\.flow\.microsoft\.com|environment\.api\.powerplatform\.com')
      $actions.Add([pscustomobject]$row)
    }
    foreach ($c in $used) { $row = [ordered]@{} + $base; $row.ConnectorOrBuiltIn = $c; $connectors.Add([pscustomobject]$row) }
}

# ---------- 1. which environments ----------
$issues = New-Object System.Collections.Generic.List[object]
$targets = @()
if ($EnvironmentUrls.Count -gt 0) {
  $targets = @($EnvironmentUrls | ForEach-Object { $u = $_.TrimEnd('/'); [pscustomobject]@{ Name = ([regex]::Match($u, 'https?://([^./]+)').Groups[1].Value); Url = $u } })
} else {
  try {
    $bh = @{ Authorization = "Bearer $(Get-Token 'https://service.powerapps.com/')"; Accept = 'application/json' }
    $all = @(Invoke-Paged 'https://api.bap.microsoft.com/providers/Microsoft.BusinessAppPlatform/scopes/admin/environments?api-version=2020-10-01' $bh)
    foreach ($e in $all) {
      $u = [string]$e.properties.linkedEnvironmentMetadata.instanceUrl
      $targets += [pscustomobject]@{ Name = [string]$e.properties.displayName; Url = $u.TrimEnd('/'); EnvId = [string]$e.name }
    }
    Write-Host "Environments found (admin list): $($all.Count), with Dataverse: $(@($targets | Where-Object Url).Count)" -ForegroundColor Cyan
  } catch {
    Write-Host "Admin environment list failed ($($_.Exception.Message)). Falling back to the environments you are a member of." -ForegroundColor Yellow
    $gh = @{ Authorization = "Bearer $(Get-Token 'https://globaldisco.crm.dynamics.com/')"; Accept = 'application/json' }
    $targets = @(Invoke-Paged 'https://globaldisco.crm.dynamics.com/api/discovery/v2.0/Instances' $gh | ForEach-Object { [pscustomobject]@{ Name = [string]$_.FriendlyName; Url = ([string]$_.Url).TrimEnd('/') } })
    Write-Host "Environments found (discovery): $($targets.Count)" -ForegroundColor Cyan
  }
}
if ($OnlyEnvironments.Count -gt 0) { $targets = @($targets | Where-Object { $OnlyEnvironments -contains $_.Name }) }
$targets | Select-Object Name, Url, EnvId | Export-Csv (Join-Path $OutDir 'Environments.csv') -NoTypeInformation -Encoding UTF8

# ---------- 2. scan each environment ----------
$actions = New-Object System.Collections.Generic.List[object]
$triggers = New-Object System.Collections.Generic.List[object]
$connectors = New-Object System.Collections.Generic.List[object]
$states = @{ 0 = 'Draft (off)'; 1 = 'Activated'; 2 = 'Suspended' }
$byEnv = New-Object System.Collections.Generic.List[object]
$i = 0
foreach ($t in $targets) {
  $i++
  Write-Host ("[{0}/{1}] {2}  {3}" -f $i, $targets.Count, $t.Name, $t.Url)
  $before = $actions.Count; $trigBefore = $triggers.Count; $flowsRead = 0; $fromApi = 0; $apiTotal = ''; $dvIds = @{}; $envVars = @{}; $notes = @()
  try {
   if ($t.Url) { try {
    $h = @{ Authorization = "Bearer $(Get-Token $t.Url)"; Accept = 'application/json'; 'OData-Version' = '4.0'; Prefer = 'odata.maxpagesize=100' }
    try {
      foreach ($d in @(Invoke-Paged "$($t.Url)/api/data/v9.2/environmentvariabledefinitions?`$select=schemaname,defaultvalue,type&`$expand=environmentvariabledefinition_environmentvariablevalue(`$select=value)" $h)) {
        if ($d.type -eq 100000005) { $envVars[[string]$d.schemaname] = '(secret, not read)'; continue }
        $cur = @($d.environmentvariabledefinition_environmentvariablevalue)
        $envVars[[string]$d.schemaname] = if ($cur.Count -gt 0 -and $cur[0].value) { [string]$cur[0].value } else { [string]$d.defaultvalue }
      }
    } catch { $issues.Add([pscustomobject]@{ Environment = $t.Name; Step = 'Environment variables'; Issue = $_.Exception.Message }) }
    foreach ($w in @(Invoke-Paged "$($t.Url)/api/data/v9.2/workflows?`$select=name,workflowid,statecode,clientdata,modifiedon&`$expand=owninguser(`$select=fullname)&`$filter=category eq 5" $h)) {
      $flowsRead++
      if ($w.workflowid) { $dvIds[([string]$w.workflowid).ToLower()] = 1 }
      if ($w.name) { $dvIds['name:' + ([string]$w.name).ToLower()] = 1 }
      try { Add-FlowRows $w $envVars $t.Name $t.Url }
      catch { $issues.Add([pscustomobject]@{ Environment = $t.Name; Step = "Flow: $($w.name)"; Issue = $_.Exception.Message }) }
    }
   } catch {
      $m = $_.Exception.Message
      if ($m -match '401|403|Forbidden|Unauthorized') { $m = "No Dataverse access - add yourself as System Administrator in this environment. ($m)" }
      $notes += 'Dataverse read failed'; $issues.Add([pscustomobject]@{ Environment = $t.Name; Step = 'Dataverse'; Issue = $m })
      Write-Host "   Dataverse: $m" -ForegroundColor Yellow
   } } else { $notes += 'No Dataverse database' }

   # ---- Power Automate admin API: flows that are not in Dataverse ----
   if (-not $SkipFlowApi -and $t.EnvId) {
    try {
      $fh = @{ Authorization = "Bearer $(Get-Token 'https://service.flow.microsoft.com/')"; Accept = 'application/json' }
      $base = "https://api.flow.microsoft.com/providers/Microsoft.ProcessSimple/scopes/admin/environments/$($t.EnvId)"
      $list = @(Invoke-Paged "$base/v2/flows?api-version=2016-11-01" $fh)
      $apiTotal = $list.Count
      $missing = @($list | Where-Object { -not $dvIds.ContainsKey(([string]$_.name).ToLower()) -and -not $dvIds.ContainsKey('name:' + ([string]$_.properties.displayName).ToLower()) })
      if ($missing.Count) { Write-Host "   $($missing.Count) of $($list.Count) flows are not in Dataverse - reading them from the Power Automate API" }
      $n = 0
      foreach ($f in $missing) {
        $n++; if ($n % 50 -eq 0) { Write-Host "   ...$n / $($missing.Count)" }
        try {
          $full = Invoke-RestMethod -Method Get -Uri "$base/flows/$($f.name)?api-version=2016-11-01" -Headers $fh
          $def = $full.properties.definition
          if (-not $def) { $issues.Add([pscustomobject]@{ Environment = $t.Name; Step = "Flow API: $($f.properties.displayName)"; Issue = 'Definition not returned by the admin API (only a summary). Open the flow to check it.' }); continue }
          $st = @{ Started = 1; Stopped = 0; Suspended = 2 }[[string]$full.properties.state]
          $w = [pscustomobject]@{
            name = [string]$full.properties.displayName; workflowid = [string]$f.name; statecode = $(if ($null -ne $st) { $st } else { [string]$full.properties.state })
            modifiedon = [string]$full.properties.lastModifiedTime
            owninguser = [pscustomobject]@{ fullname = 'creator id: ' + [string]$full.properties.creator.userId }
            clientdata = (@{ properties = @{ definition = $def } } | ConvertTo-Json -Depth 100 -Compress)
          }
          $fromApi++
          Add-FlowRows $w $envVars $t.Name $(if ($t.Url) { $t.Url } else { "(no Dataverse) $($t.EnvId)" })
        } catch { $issues.Add([pscustomobject]@{ Environment = $t.Name; Step = "Flow API: $($f.properties.displayName)"; Issue = $_.Exception.Message }) }
      }
    } catch { $notes += 'Power Automate API failed: ' + $_.Exception.Message; $issues.Add([pscustomobject]@{ Environment = $t.Name; Step = 'Power Automate API'; Issue = $_.Exception.Message }) }
   }
   # ---- the URL of each "When a HTTP request is received" trigger (generated, never stored in the flow) ----
   if (-not $SkipFlowApi -and $t.EnvId -and $triggers.Count -gt $trigBefore) {
    try { $fh2 = @{ Authorization = "Bearer $(Get-Token 'https://service.flow.microsoft.com/')"; Accept = 'application/json' } } catch { $fh2 = $null }
    for ($k = $trigBefore; $k -lt $triggers.Count; $k++) {
      $tr = $triggers[$k]; $url = ''; $err = ''
      if ($fh2) {
        foreach ($scope in @('', 'scopes/admin/')) {
          try {
            $cb = Invoke-RestMethod -Method Post -Headers $fh2 -Uri "https://api.flow.microsoft.com/providers/Microsoft.ProcessSimple/$($scope)environments/$($t.EnvId)/flows/$($tr.FlowId)/triggers/$($tr.Trigger)/listCallbackUrl?api-version=2016-11-01"
            $url = [string]$cb.response.value; if (-not $url) { $url = [string]$cb.value }
            if ($url) { break }
          } catch { $err = $_.Exception.Message }
        }
      }
      $h = [regex]::Match($url, 'https?://([^/:]+)')
      $tr | Add-Member -NotePropertyName TriggerHost -NotePropertyValue $(if ($h.Success) { $h.Groups[1].Value } else { '' }) -Force
      $tr | Add-Member -NotePropertyName TriggerUrl -NotePropertyValue $(if ($url) { Hide-Secrets $url } else { "(not returned: $err)" }) -Force
      $tr | Add-Member -NotePropertyName UrlFormat -NotePropertyValue $(if ($url -match 'environment\.api\.powerplatform\.com') { 'New (environment.api.powerplatform.com)' } elseif ($url -match 'logic\.azure\.com') { 'Old (logic.azure.com)' } else { '' }) -Force
    }
   }
    $byEnv.Add([pscustomobject]@{ Environment = $t.Name; Url = $t.Url; FlowsInDataverse = $flowsRead; FlowsInFlowApi = $apiTotal; ReadFromFlowApi = $fromApi
      HttpActions = $actions.Count - $before; Status = $(if ($notes.Count) { 'OK (' + ($notes -join '; ') + ')' } else { 'OK' }) })
  } catch {
    $msg = $_.Exception.Message
    if ($msg -match '401|403|Forbidden|Unauthorized') { $msg = "No access - add yourself as System Administrator in this environment. ($msg)" }
    $issues.Add([pscustomobject]@{ Environment = $t.Name; Step = 'Read flows'; Issue = $msg })
    $byEnv.Add([pscustomobject]@{ Environment = $t.Name; Url = $t.Url; FlowsInDataverse = $flowsRead; FlowsInFlowApi = $apiTotal; ReadFromFlowApi = $fromApi
      HttpActions = $actions.Count - $before; Status = 'FAILED - see Issues' })
    Write-Host "   failed: $msg" -ForegroundColor Yellow
  }
}

# ---------- 3. output ----------
$byHost = @($actions | Group-Object ResolvedHost | Sort-Object Count -Descending | ForEach-Object {
  [pscustomobject]@{ Host = $_.Name; Actions = $_.Count
    Flows = @($_.Group | ForEach-Object { "$($_.EnvironmentUrl)|$($_.FlowId)" } | Select-Object -Unique).Count
    LiveFlows = @($_.Group | Where-Object State -eq 'Activated' | ForEach-Object { "$($_.EnvironmentUrl)|$($_.FlowId)" } | Select-Object -Unique).Count
    Environments = (@($_.Group | Select-Object -ExpandProperty Environment -Unique) -join '; ') } })
$byConnector = @($connectors | Group-Object ConnectorOrBuiltIn | Sort-Object Count -Descending | ForEach-Object {
  [pscustomobject]@{ ConnectorOrBuiltIn = $_.Name; Flows = $_.Count; Environments = (@($_.Group | Select-Object -ExpandProperty Environment -Unique) -join '; ') } })

$out = [ordered]@{ ByEnvironment = $byEnv.ToArray(); ByHost = $byHost; ByConnector = $byConnector; HttpActions = $actions.ToArray(); HttpTriggers = @($triggers.ToArray() | Select-Object Environment, EnvironmentUrl, Flow, State, Owner, Trigger, Method, WhoCanTrigger, TriggerHost, TriggerUrl, UrlFormat, FlowId, Modified); ConnectorsUsed = $connectors.ToArray(); Issues = $issues.ToArray() }
foreach ($k in $out.Keys) { @($out[$k]) | Export-Csv (Join-Path $OutDir "$k.csv") -NoTypeInformation -Encoding UTF8 }
try {
  if (-not (Get-Module -ListAvailable -Name ImportExcel)) { Install-Module ImportExcel -Scope CurrentUser -Force -AllowClobber -ErrorAction Stop }
  Import-Module ImportExcel
  $xl = Join-Path $OutDir 'FlowHttpReport.xlsx'
  if (Test-Path $xl) { Remove-Item $xl -Force }
  foreach ($k in $out.Keys) {
    $d = @($out[$k]); if (-not $d.Count) { $d = @([pscustomobject]@{ Info = 'No rows' }) }
    $d | Export-Excel -Path $xl -WorksheetName $k -AutoSize -AutoFilter -FreezeTopRow -BoldTopRow
  }
  Write-Host "Excel workbook: $xl" -ForegroundColor Cyan
} catch { Write-Host "Excel workbook not created ($($_.Exception.Message)); the CSV files are complete." -ForegroundColor Yellow }

Write-Host ''
Write-Host '=== SUMMARY ===' -ForegroundColor Yellow
Write-Host "Environments scanned: $(@($byEnv | Where-Object Status -like 'OK*').Count) of $($targets.Count)   (failed: $(@($byEnv | Where-Object Status -notlike 'OK*').Count))"
Write-Host "HTTP actions: $($actions.Count) | HTTP request triggers: $($triggers.Count) | Distinct hosts: $($byHost.Count)"
foreach ($h in ($byHost | Select-Object -First 15)) { Write-Host ('{0,5}  {1}' -f $h.Actions, $h.Host) }
Write-Host "Results: $OutDir  (Cloud Shell: Manage files > Download)" -ForegroundColor Cyan