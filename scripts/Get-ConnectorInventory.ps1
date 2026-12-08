
$TenantId = '<tenant ID>'
$OnlyEnvironmentNames = @()   # empty = all environments, or e.g. @('Apps Production')        
$OutDir = 'C:\temp\Connector'
$LoginMethod = 'Browser'             # 'Browser' (sign-in page in your web browser) or 'DeviceCode'
$IncludeApps = $true                 # canvas apps' connectors
$IncludeTriggerUrls = $true          # generated URL of "When a HTTP request is received" triggers
$ResolveCreatorNames = $true         # look up flow creators' names (Microsoft Graph)
# ====================================================

$ErrorActionPreference = 'Stop'
if ($TenantId -like '<*') { throw 'Fill in $TenantId in the SETTINGS block first.' }
try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
Write-Host "Output folder: $OutDir" -ForegroundColor Cyan

# ---------------------------------------------------------------- sign-in
if (-not (Get-Module -ListAvailable -Name Az.Accounts)) {
  Write-Host 'Installing the Az.Accounts module for the current user...' -ForegroundColor Yellow
  try { Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Scope CurrentUser -Force | Out-Null } catch { }
  Install-Module Az.Accounts -Scope CurrentUser -Force -AllowClobber -Repository PSGallery
}
Import-Module Az.Accounts
try { Disconnect-AzAccount -ErrorAction SilentlyContinue | Out-Null } catch { }
try { Clear-AzContext -Scope CurrentUser -Force -ErrorAction SilentlyContinue | Out-Null } catch { }
try { Clear-AzContext -Scope Process -Force -ErrorAction SilentlyContinue | Out-Null } catch { }
try { Update-AzConfig -EnableLoginByWam $false -Scope Process -ErrorAction SilentlyContinue | Out-Null } catch { }
Write-Host ''
if ($LoginMethod -eq 'DeviceCode') {
  Write-Host 'SIGN IN: open https://microsoft.com/devicelogin and enter the code shown below.' -ForegroundColor Yellow
  Connect-AzAccount -Tenant $TenantId -UseDeviceAuthentication -ErrorAction Stop | Out-Null
} else {
  Write-Host 'SIGN IN: a sign-in page opens in your web browser (check the taskbar). Use the ADMIN account.' -ForegroundColor Yellow
  Connect-AzAccount -Tenant $TenantId -ErrorAction Stop | Out-Null
}
$ctx = Get-AzContext
if (-not $ctx -or -not $ctx.Account) { throw 'Sign-in did not complete. Run again, or set $LoginMethod = ''DeviceCode''.' }
if ([string]$ctx.Account.Type -ne 'User') { throw "Signed in as $($ctx.Account.Id) ($($ctx.Account.Type)), not a user. Close ISE, reopen it and run again." }
Write-Host "Signed in as $($ctx.Account.Id)" -ForegroundColor Cyan

# ---------------------------------------------------------------- helpers
$script:Tokens = @{}
function Get-Token([string]$resource) {
  $c = $script:Tokens[$resource]
  if ($c -and $c.Expires -gt (Get-Date).AddMinutes(5)) { return $c.Token }
  $r = Get-AzAccessToken -ResourceUrl $resource -ErrorAction Stop
  $t = $r.Token
  if ($t -is [System.Security.SecureString]) { $t = [System.Net.NetworkCredential]::new('', $t).Password }
  $exp = (Get-Date).AddMinutes(50); try { if ($r.ExpiresOn) { $exp = ([DateTimeOffset]$r.ExpiresOn).LocalDateTime } } catch { }
  $script:Tokens[$resource] = @{ Token = [string]$t; Expires = $exp }
  [string]$t
}
function Invoke-Api([string]$method, [string]$url, [string]$resource) {
  for ($try = 1; $try -le 6; $try++) {
    try {
      $h = @{ Authorization = "Bearer $(Get-Token $resource)"; Accept = 'application/json' }
      if ($resource -like '*.dynamics.com*') { $h['OData-Version'] = '4.0'; $h['Prefer'] = 'odata.maxpagesize=100' }
      return Invoke-RestMethod -Method $method -Uri $url -Headers $h
    } catch {
      $code = 0; try { $code = [int]$_.Exception.Response.StatusCode } catch { }
      if ($try -lt 6 -and $code -in @(0, 429, 500, 502, 503, 504)) { Start-Sleep -Seconds (5 * $try) } else { throw }
    }
  }
}
function Get-Paged([string]$url, [string]$resource) {
  while ($url) {
    $res = Invoke-Api 'Get' $url $resource
    foreach ($v in @($res.value)) { $v }
    $url = $null
    foreach ($k in @('@odata.nextLink', 'nextLink')) { if ($res.PSObject.Properties.Name -contains $k -and $res.$k) { $url = [string]$res.$k } }
  }
}
function ConvertTo-Text($v) { if ($null -eq $v) { '' } elseif ($v -is [string]) { $v } else { $v | ConvertTo-Json -Depth 20 -Compress } }
function Hide-Secrets([string]$u) {
  if (-not $u) { return $u }
  [regex]::Replace($u, '(?i)([?&](?:sig|code|key|apikey|api_key|token|access_token|secret|client_secret|password|pwd)=)[^&''"\s]*', '$1***')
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
function Get-EnvVarName([string]$display) { $m = [regex]::Match($display, '\(([^)]+)\)\s*$'); if ($m.Success) { $m.Groups[1].Value } else { $display } }
function Expand-EnvVars([string]$s, $ev) {
  $w = [regex]::Match($s.Trim(), "^@parameters\('([^']*)'\)$")
  if ($w.Success -and $ev.ContainsKey((Get-EnvVarName $w.Groups[1].Value))) { return [string]$ev[(Get-EnvVarName $w.Groups[1].Value)] }
  foreach ($m in [regex]::Matches($s, "parameters\('([^']*)'\)")) {
    $d = $m.Groups[1].Value; $k = Get-EnvVarName $d
    if ($ev.ContainsKey($k)) { $s = $s.Replace("@{parameters('$d')}", [string]$ev[$k]).Replace("parameters('$d')", "'" + $ev[$k] + "'") }
  }
  $s
}
function Resolve-Url([string]$uri, $ev, $vars, $composes) {
  $r = $uri; $src = @()
  foreach ($m in [regex]::Matches($uri, "parameters\('([^']*)'\)")) {
    $k = Get-EnvVarName $m.Groups[1].Value
    if ($ev.ContainsKey($k)) { $src += "env var $k" } else { $src += "env var $k (value not read)" }
  }
  $r = Expand-EnvVars $r $ev
  foreach ($m in [regex]::Matches($r, "variables\('([^']*)'\)")) {
    $n = $m.Groups[1].Value
    if ($vars.ContainsKey($n)) {
      $v = [string]$vars[$n]; $src += "$n = " + (Expand-EnvVars $v $ev)
      if ($v -match '^initial: ([^@|]*)$') { $r = $r.Replace("@{variables('$n')}", $Matches[1]).Replace("variables('$n')", "'" + $Matches[1] + "'") }
    } else { $src += "$n = (not found in this flow)" }
  }
  foreach ($m in [regex]::Matches($r, "outputs\('([^']*)'\)")) {
    $n = $m.Groups[1].Value
    if ($composes.ContainsKey($n)) { $src += "outputs($n) = " + (Expand-EnvVars ([string]$composes[$n]) $ev) } else { $src += "outputs($n) = (run-time value)" }
  }
  $hostKnown = $r -match 'https?://[A-Za-z0-9\.\-]+'
  if (-not $uri) { $st = '(no URL)' }
  elseif (($r -match "triggerBody\(\)|triggerOutputs\(\)|body\('") -and -not $hostKnown) { $st = 'Run-time value (check run history)' }
  elseif ($r -match 'variables\(|outputs\(') { $st = $(if ($hostKnown) { 'Host known; parts from variables/outputs' } else { 'From variable/output (see Sources)' }) }
  elseif ($r -match '@\{|^@') { $st = $(if ($hostKnown) { 'Host known; other expressions remain' } else { 'Expression (partly resolved)' }) }
  elseif ($src.Count -gt 0) { $st = 'Resolved from environment variable' }
  else { $st = 'Static URL' }
  $h = [regex]::Match($r, 'https?://([A-Za-z0-9\.\-]+)')
  if (-not $h.Success) { $h = [regex]::Match(($src -join ' '), 'https?://([A-Za-z0-9\.\-]+)') }
  [pscustomobject]@{ Uri = $r; Status = $st; Host = $(if ($h.Success) { $h.Groups[1].Value } else { '(dynamic)' }); Sources = ($src -join '; ') }
}
$script:Names = @{}
function Get-UserName([string]$id) {
  if (-not $id) { return '' }
  if (-not $ResolveCreatorNames) { return $id }
  if ($script:Names.ContainsKey($id)) { return $script:Names[$id] }
  $n = $id
  try { $u = Invoke-Api 'Get' "https://graph.microsoft.com/v1.0/users/$($id)?`$select=displayName,userPrincipalName" 'https://graph.microsoft.com'; $n = "$($u.displayName) <$($u.userPrincipalName)>" } catch { }
  $script:Names[$id] = $n; $n
}
$builtIn = @{
  'Http' = 'BUILT-IN: HTTP'; 'HttpWebhook' = 'BUILT-IN: HTTP Webhook'; 'Workflow' = 'BUILT-IN: Run a Child Flow'
  'Response' = 'BUILT-IN: Response'
}

# ---------------------------------------------------------------- results
$envRows = New-Object System.Collections.Generic.List[object]
$flowConn = New-Object System.Collections.Generic.List[object]
$appConn = New-Object System.Collections.Generic.List[object]
$customConn = New-Object System.Collections.Generic.List[object]
$httpRows = New-Object System.Collections.Generic.List[object]
$trigRows = New-Object System.Collections.Generic.List[object]
$issues = New-Object System.Collections.Generic.List[object]
function Add-Issue($envName, $what, $msg) { $issues.Add([pscustomobject]@{ Environment = $envName; Item = $what; Issue = $msg }) }

# ---------------------------------------------------------------- environments
$bap = 'https://service.powerapps.com/'
$envs = @(Get-Paged 'https://api.bap.microsoft.com/providers/Microsoft.BusinessAppPlatform/scopes/admin/environments?api-version=2020-10-01' $bap)
if ($OnlyEnvironmentNames.Count) { $envs = @($envs | Where-Object { $OnlyEnvironmentNames -contains [string]$_.properties.displayName }) }
Write-Host "Environments to scan: $($envs.Count)" -ForegroundColor Cyan
if (-not $envs.Count) { throw 'No environments found (check the names in $OnlyEnvironmentNames, and that the account is a Power Platform Administrator).' }

$flowRes = 'https://service.flow.microsoft.com/'
$i = 0
foreach ($e in $envs) {
  $i++
  $envId = [string]$e.name; $envName = [string]$e.properties.displayName
  $dv = ([string]$e.properties.linkedEnvironmentMetadata.instanceUrl).TrimEnd('/')
  Write-Host ("[{0}/{1}] {2}" -f $i, $envs.Count, $envName)
  $nFlows = 0; $nDef = 0; $nApps = 0; $httpBefore = $httpRows.Count; $status = 'OK'

  # connector catalogue for display names / tier / custom
  $cat = @{}
  try {
    foreach ($c in @(Get-Paged "https://api.powerapps.com/providers/Microsoft.PowerApps/apis?api-version=2016-11-01&`$filter=environment%20eq%20'$envId'" $bap)) {
      $cat[([string]$c.name).ToLower()] = $c
      if ($c.properties.isCustomApi) {
        $customConn.Add([pscustomobject]@{ Environment = $envName; Connector = [string]$c.properties.displayName; ConnectorId = [string]$c.name
          Host = [string]$c.properties.primaryRuntimeUrl; CreatedBy = [string]$c.properties.createdBy.displayName; Created = [string]$c.properties.createdTime })
      }
    }
  } catch { Add-Issue $envName 'Connector list' $_.Exception.Message }
  function Get-ConnName([string]$apiName) {
    $k = $apiName.ToLower(); $c = $cat[$k]
    if ($c) { return @{ Name = [string]$c.properties.displayName; Tier = [string]$c.properties.tier; Custom = [bool]$c.properties.isCustomApi } }
    @{ Name = $apiName; Tier = ''; Custom = $false }
  }

  # environment variable values (needs Dataverse access; optional)
  $ev = @{}
  if ($dv) {
    try {
      foreach ($d in @(Get-Paged "$dv/api/data/v9.2/environmentvariabledefinitions?`$select=schemaname,defaultvalue,type&`$expand=environmentvariabledefinition_environmentvariablevalue(`$select=value)" $dv)) {
        if ($d.type -eq 100000005) { $ev[[string]$d.schemaname] = '(secret, not read)'; continue }
        $cur = @($d.environmentvariabledefinition_environmentvariablevalue)
        $ev[[string]$d.schemaname] = $(if ($cur.Count -gt 0 -and $cur[0].value) { [string]$cur[0].value } else { [string]$d.defaultvalue })
      }
    } catch { Add-Issue $envName 'Environment variables' ("Not read - URLs that use environment variables stay unresolved. Add yourself as System Administrator here to resolve them. ($($_.Exception.Message))") }
  }

  # ---------------- cloud flows
  $fbase = "https://api.flow.microsoft.com/providers/Microsoft.ProcessSimple/scopes/admin/environments/$envId"
  $flows = @()
  try { $flows = @(Get-Paged "$fbase/v2/flows?api-version=2016-11-01" $flowRes) }
  catch { Add-Issue $envName 'Flow list' $_.Exception.Message; $status = 'FAILED (flow list)' }
  $k = 0
  foreach ($f in $flows) {
    $k++; if ($k % 50 -eq 0) { Write-Host "   flows: $k / $($flows.Count)" }
    $nFlows++
    $fName = [string]$f.properties.displayName; $fId = [string]$f.name
    $full = $null
    try { $full = Invoke-Api 'Get' "$fbase/flows/$($fId)?api-version=2016-11-01" $flowRes } catch { Add-Issue $envName "Flow: $fName" $_.Exception.Message }
    $p = $(if ($full) { $full.properties } else { $f.properties })
    $def = $p.definition
    $summary = $(if ($p.definitionSummary) { $p.definitionSummary } else { $f.properties.definitionSummary })
    $base = [ordered]@{
      Environment = $envName; Flow = $fName; FlowId = $fId; State = [string]$p.state
      Creator = Get-UserName ([string]$p.creator.userId); Modified = [string]$p.lastModifiedTime
    }
    function New-Row($extra) { $o = [ordered]@{}; foreach ($kk in $base.Keys) { $o[$kk] = $base[$kk] }; foreach ($kk in $extra.Keys) { $o[$kk] = $extra[$kk] }; [pscustomobject]$o }

    # connectors used: count per connector / built-in
    $use = @{}
    function Add-Use([string]$key) { if (-not $key) { return }; if ($use.ContainsKey($key)) { $use[$key]++ } else { $use[$key] = 1 } }
    if ($def) {
      $nDef++
      foreach ($t in @($def.triggers.PSObject.Properties)) {
        $tv = $t.Value
        if ($tv.type -eq 'Request') { Add-Use $(if ($tv.kind -eq 'Http') { 'BUILT-IN: When a HTTP request is received' } elseif ($tv.kind -eq 'Button') { 'BUILT-IN: Manually trigger a flow' } else { "BUILT-IN: Request trigger ($($tv.kind))" }) }
        elseif ($builtIn.ContainsKey([string]$tv.type)) { Add-Use ($builtIn[[string]$tv.type] + ' (trigger)') }
        elseif ($tv.inputs.host.apiId) { Add-Use $(([string]$tv.inputs.host.apiId).Split('/')[-1]) }
        elseif ($tv.type -eq 'Recurrence') { Add-Use 'BUILT-IN: Recurrence' }
      }
      $all = @(Get-AllActions $def.actions '')
      $vars = @{}; $composes = @{}
      foreach ($it in $all) {
        $a = $it.Action
        if ($a.type -eq 'InitializeVariable') { foreach ($v in @($a.inputs.variables)) { $vars[[string]$v.name] = 'initial: ' + (ConvertTo-Text $v.value) } }
        elseif ($a.type -eq 'SetVariable') { $n = [string]$a.inputs.name; $add = 'set to: ' + (ConvertTo-Text $a.inputs.value); $vars[$n] = $(if ($vars.ContainsKey($n)) { $vars[$n] + ' | ' + $add } else { $add }) }
        elseif ($a.type -eq 'Compose') { $composes[$it.Name] = ConvertTo-Text $a.inputs }
      }
      foreach ($it in $all) {
        $a = $it.Action; $t = [string]$a.type
        $apiId = [string]$a.inputs.host.apiId; $op = [string]$a.inputs.host.operationId
        if ($builtIn.ContainsKey($t)) { Add-Use $builtIn[$t] } elseif ($apiId) { Add-Use $($apiId.Split('/')[-1]) }
        $kind = $null; $uri = ''; $method = ''; $auth = ''
        if ($t -eq 'Http') { $kind = 'HTTP'; $uri = ConvertTo-Text $a.inputs.uri; $method = [string]$a.inputs.method; $auth = $(if ($a.inputs.authentication.type) { [string]$a.inputs.authentication.type } else { 'None' }) }
        elseif ($t -eq 'HttpWebhook') { $kind = 'HTTP Webhook'; $uri = ConvertTo-Text $a.inputs.subscribe.uri; $method = [string]$a.inputs.subscribe.method }
        elseif ($t -eq 'OpenApiConnection' -and ($apiId -like '*shared_webcontents*' -or $op -match '^(HttpRequest|HttpRequestV2|SendHttpRequest|InvokeHttp)$')) {
          $kind = 'Connector HTTP: ' + $apiId.Split('/')[-1] + ' / ' + $op; $auth = 'Connection'
          foreach ($pp in @($a.inputs.parameters.PSObject.Properties)) {
            if ($pp.Name -match 'url|uri|dataset|base') { $uri += $(if ($uri) { ' + ' } else { '' }) + (ConvertTo-Text $pp.Value) }
            if ($pp.Name -match 'method') { $method = ConvertTo-Text $pp.Value }
          }
        }
        if ($kind) {
          $r = Resolve-Url $uri $ev $vars $composes
          $httpRows.Add((New-Row ([ordered]@{ ActionPath = $it.Path; ActionType = $kind; Method = $method; Authentication = $auth
            ResolveStatus = $r.Status; Host = $r.Host; ResolvedUrl = Hide-Secrets $r.Uri; OriginalUrl = Hide-Secrets $uri; Sources = Hide-Secrets $r.Sources
            CallsAFlowTrigger = [bool]($r.Uri -match 'logic\.azure\.com|api\.flow\.microsoft\.com|environment\.api\.powerplatform\.com') })))
        }
      }
      # HTTP / HTTP Webhook used as TRIGGER, and HTTP request triggers
      foreach ($t in @($def.triggers.PSObject.Properties)) {
        $tv = $t.Value
        if ($tv.type -eq 'Http' -or $tv.type -eq 'HttpWebhook') {
          $src = $(if ($tv.type -eq 'HttpWebhook') { $tv.inputs.subscribe } else { $tv.inputs })
          $uri = ConvertTo-Text $src.uri; $r = Resolve-Url $uri $ev $vars $composes
          $httpRows.Add((New-Row ([ordered]@{ ActionPath = "(trigger) $($t.Name)"; ActionType = "$($tv.type) trigger"; Method = [string]$src.method
            Authentication = $(if ($src.authentication.type) { [string]$src.authentication.type } else { 'None' })
            ResolveStatus = $r.Status; Host = $r.Host; ResolvedUrl = Hide-Secrets $r.Uri; OriginalUrl = Hide-Secrets $uri; Sources = Hide-Secrets $r.Sources
            CallsAFlowTrigger = [bool]($r.Uri -match 'logic\.azure\.com|api\.flow\.microsoft\.com|environment\.api\.powerplatform\.com') })))
        }
        if ($tv.type -eq 'Request' -and $tv.kind -eq 'Http') {
          $who = [string]$tv.inputs.triggerAuthenticationType; if (-not $who) { $who = 'All' }
          $who = $(switch ($who) { 'All' { 'Anyone (no sign-in, key in URL)' } 'Tenant' { 'Any user in my tenant' } 'SpecificUsers' { 'Specific users in my tenant' } default { $who } })
          $url = ''; $err = ''
          if ($IncludeTriggerUrls) {
            foreach ($scope in @('scopes/admin/', '')) {
              try {
                $cb = Invoke-Api 'Post' "https://api.flow.microsoft.com/providers/Microsoft.ProcessSimple/$($scope)environments/$envId/flows/$fId/triggers/$($t.Name)/listCallbackUrl?api-version=2016-11-01" $flowRes
                $url = [string]$cb.response.value; if (-not $url) { $url = [string]$cb.value }
                if ($url) { break }
              } catch { $err = $_.Exception.Message }
            }
          }
          $th = [regex]::Match($url, 'https?://([^/:]+)')
          $trigRows.Add((New-Row ([ordered]@{ Trigger = $t.Name; Method = $(if ($tv.inputs.method) { [string]$tv.inputs.method } else { 'ANY' }); WhoCanTrigger = $who
            TriggerHost = $(if ($th.Success) { $th.Groups[1].Value } else { '' })
            UrlFormat = $(if ($url -match 'environment\.api\.powerplatform\.com') { 'New (environment.api.powerplatform.com)' } elseif ($url -match 'logic\.azure\.com') { 'Old (logic.azure.com)' } else { '' })
            TriggerUrl = $(if ($url) { Hide-Secrets $url } elseif ($IncludeTriggerUrls) { "(not returned: $err)" } else { '(not requested)' }) })))
        }
      }
    } elseif ($summary) {
      # no full definition: connectors from the summary only (no URLs)
      foreach ($x in @($summary.triggers) + @($summary.actions)) {
        if ($x.api.name) { Add-Use ([string]$x.api.name) }
        elseif ($builtIn.ContainsKey([string]$x.type)) { Add-Use $builtIn[[string]$x.type] }
        elseif ($x.type -eq 'Request') { Add-Use $(if ($x.kind -eq 'Http') { 'BUILT-IN: When a HTTP request is received' } else { "BUILT-IN: Request trigger ($($x.kind))" }) }
      }
      Add-Issue $envName "Flow: $fName" 'Full definition not returned - connectors taken from the summary, URLs not available.'
    }
    foreach ($key in $use.Keys) {
      $info = $(if ($key -like 'BUILT-IN:*') { @{ Name = $key; Tier = 'Built-in'; Custom = $false } } else { Get-ConnName $key })
      $flowConn.Add((New-Row ([ordered]@{ Connector = $info.Name; ConnectorId = $key; Tier = $info.Tier; IsCustom = $info.Custom; ActionsUsingIt = $use[$key] })))
    }
  }

  # ---------------- canvas apps
  if ($IncludeApps) {
    try {
      foreach ($app in @(Get-Paged "https://api.powerapps.com/providers/Microsoft.PowerApps/scopes/admin/environments/$envId/apps?api-version=2016-11-01" $bap)) {
        $nApps++
        foreach ($cr in @($app.properties.connectionReferences.PSObject.Properties)) {
          $v = $cr.Value; $id = ([string]$v.id).Split('/')[-1]
          $appConn.Add([pscustomobject]@{ Environment = $envName; App = [string]$app.properties.displayName; AppId = [string]$app.name
            Owner = [string]$app.properties.owner.displayName; Connector = $(if ($v.displayName) { [string]$v.displayName } else { $id }); ConnectorId = $id
            Tier = [string]$v.apiTier; IsCustom = [bool]$v.isCustomApiConnection; Modified = [string]$app.properties.lastModifiedTime })
        }
      }
    } catch { Add-Issue $envName 'App list' $_.Exception.Message }
  }

  $envRows.Add([pscustomobject]@{ Environment = $envName; EnvironmentId = $envId; Type = [string]$e.properties.environmentSku; DataverseUrl = $dv
    Flows = $nFlows; FlowsWithFullDefinition = $nDef; Apps = $nApps; HttpActions = $httpRows.Count - $httpBefore; Status = $status })
}

# ---------------------------------------------------------------- summaries + output
$allUse = @($flowConn | Select-Object Environment, Connector, ConnectorId, Tier, IsCustom, @{n = 'Kind'; e = { 'Flow' } }, @{n = 'Item'; e = { $_.FlowId } }) +
          @($appConn  | Select-Object Environment, Connector, ConnectorId, Tier, IsCustom, @{n = 'Kind'; e = { 'App' } },  @{n = 'Item'; e = { $_.AppId } })
$summaryRows = @(
  foreach ($grp in ($allUse | Group-Object ConnectorId | Sort-Object Count -Descending)) {
    $g = @($grp.Group)
    [pscustomobject]@{ Connector = [string]$g[0].Connector; ConnectorId = $grp.Name; Tier = [string]$g[0].Tier; IsCustom = [bool]$g[0].IsCustom
      Flows = @($g | Where-Object Kind -eq 'Flow' | Select-Object -ExpandProperty Item -Unique).Count
      Apps = @($g | Where-Object Kind -eq 'App' | Select-Object -ExpandProperty Item -Unique).Count
      Environments = (@($g | Select-Object -ExpandProperty Environment -Unique) -join '; ') }
  }
)

$out = [ordered]@{
  Environments = $envRows.ToArray(); ConnectorSummary = $summaryRows; FlowConnectors = $flowConn.ToArray(); AppConnectors = $appConn.ToArray()
  CustomConnectors = $customConn.ToArray(); HttpActions = $httpRows.ToArray(); HttpTriggers = $trigRows.ToArray(); Issues = $issues.ToArray()
}
foreach ($name in $out.Keys) { @($out[$name]) | Export-Csv (Join-Path $OutDir "$name.csv") -NoTypeInformation -Encoding UTF8 }
try {
  if (-not (Get-Module -ListAvailable -Name ImportExcel)) { Install-Module ImportExcel -Scope CurrentUser -Force -AllowClobber -Repository PSGallery -ErrorAction Stop }
  Import-Module ImportExcel
  $xl = Join-Path $OutDir 'Inventory.xlsx'
  if (Test-Path $xl) { Remove-Item $xl -Force }
  foreach ($name in $out.Keys) {
    $d = @($out[$name]); if (-not $d.Count) { $d = @([pscustomobject]@{ Info = 'No rows' }) }
    $d | Export-Excel -Path $xl -WorksheetName $name -AutoSize -AutoFilter -FreezeTopRow -BoldTopRow -WarningAction SilentlyContinue
  }
  Write-Host "Excel workbook: $xl" -ForegroundColor Cyan
} catch { Write-Host "Excel workbook not created ($($_.Exception.Message)); the CSV files are complete." -ForegroundColor Yellow }

Write-Host ''
Write-Host '=== SUMMARY ===' -ForegroundColor Yellow
Write-Host "Environments: $($envRows.Count) | Flows: $(($envRows | Measure-Object Flows -Sum).Sum) | Apps: $(($envRows | Measure-Object Apps -Sum).Sum)"
Write-Host "Distinct connectors/built-ins in use: $($summaryRows.Count) | HTTP actions: $($httpRows.Count) | HTTP request triggers: $($trigRows.Count) | Issues: $($issues.Count)"
foreach ($s in ($summaryRows | Select-Object -First 15)) { Write-Host ('{0,5} flows {1,5} apps  {2}' -f $s.Flows, $s.Apps, $s.Connector) }
Write-Host "Results: $OutDir" -ForegroundColor Cyan
try { Disconnect-AzAccount -ErrorAction SilentlyContinue | Out-Null } catch { }