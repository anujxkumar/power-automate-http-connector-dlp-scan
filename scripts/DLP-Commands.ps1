# DLP helper commands. Windows PowerShell 5.1 with Microsoft.PowerApps.Administration.PowerShell.
Add-PowerAppsAccount

# --- 1. List the data policies ------------------------------------------------------------
Get-DlpPolicy | Select-Object displayName, name, environmentType, lastModifiedTime

# --- 2. Match connector IDs from the Inventory to their names in a policy (section 2.2) -----
$policy = Get-AdminDlpPolicy -PolicyName '<policy ID>'
$fullCatalog = @()
$fullCatalog += $policy.BusinessDataGroup
$fullCatalog += $policy.NonBusinessDataGroup
$fullCatalog += $policy.BlockedGroup
$searchList = @('shared_approvals', 'shared_box', 'shared_commondataserviceforapps')   # add the IDs from the Inventory
foreach ($search in $searchList) {
    $match = $fullCatalog | Where-Object { $_.id -like "*$search" }
    if ($match) { Write-Host "FOUND: $search -> $($match.name)" -ForegroundColor Green }
    else        { Write-Host "NOT FOUND: $search" -ForegroundColor Red }   # custom connectors are not in the catalogue
}

# --- 3. All custom connectors with their backend URL (for custom connector patterns) --------
$connectors = Get-AdminPowerAppConnector
$results = foreach ($c in $connectors) {
    [PSCustomObject]@{
        DisplayName   = $c.DisplayName
        ConnectorName = $c.ConnectorName
        Environment   = $c.EnvironmentName
        BackendUrl    = $c.Internal.backendService.serviceUrl
        CreatedBy     = $c.CreatedBy.userPrincipalName
    }
}
$results | Export-Csv -Path 'C:\Temp\All-CustomConnectors-BackendUrls.csv' -NoTypeInformation

# --- 4. HTTP endpoint rule for an environment's own API address (section 3.3) ---------------
# Environment ID  00000000-0000-0000-0000-000000000000
# Rule            https://000000000000000000000000000000.00.environment.api.powerplatform.com:443/*
# (remove the dashes; the last two characters of the ID go after a dot)
function Get-EnvironmentApiRule([string]$EnvironmentId) {
    $id = $EnvironmentId -replace '-', ''
    "https://$($id.Substring(0, $id.Length - 2)).$($id.Substring($id.Length - 2)).environment.api.powerplatform.com:443/*"
}
# Get-EnvironmentApiRule '00000000-0000-0000-0000-000000000000'
