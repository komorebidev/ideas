<#
.SYNOPSIS
  Sets up (or updates) the permanent half of Test Lab: the web app, its Key Vault,
  sign-in and the invite list. Same idea as Tango's setup-accounts.ps1.

.DESCRIPTION
  Run in Azure Cloud Shell (PowerShell) or a Codespace (pwsh), from this bicep folder:

    First time:
    ./setup-testlab.ps1 -AllowedEmails "you@example.com" -ClientId <client ID> -Issuer <issuer URL>

    Later runs remember everything, so pass only what changes, e.g.:
    ./setup-testlab.ps1 -AllowedEmails "you@example.com,colleague@example.com"

  Nothing to type for the VM: the first run makes a strong VM password and keeps it in
  Key Vault (vm-admin-password) with the username (vm-admin-username). Every lab VM is
  built with those (lab.bicep reads them from Key Vault) and the web page shows them.

  It asks once for a GitHub token so the page's "Build lab" button can run the
  build workflow (see ACCOUNTS-SETUP.md, step 3). Press Enter to skip; the button then
  says it isn't set up.

  In this order:
    1. Reads what is there now: app settings, Key Vault, sign-in settings.
    2. Deploys main.bicep (resource group testlabapp-<suffix>: web app, Key Vault, role).
    3. Saves the secrets to Key Vault (only ones that are new or changed).
    4. Restarts the app.
  Values are only held in memory while it runs; nothing is written to a file or printed.

  It never touches the lab itself (testlab-<suffix>). Build that from the web page,
  the GitHub workflow, or lab.bicep.

  Safe to run again.
#>
param(
    [string]$AllowedEmails = "",
    [string]$ClientId = "",
    [string]$Issuer = "",
    [string]$VmUsername = "",
    # Make a new VM password. The lab VM that exists now keeps the old one until it is rebuilt.
    [switch]$NewVmPassword,
    # Replace the GitHub token (e.g. when it expires). Leave out to keep the saved one.
    [string]$GitHubToken = "",
    [string]$Location = "japaneast",
    [string]$NewClientSecret = "",
    # FUTURE WORK (as in Tango): sign-in runs without a client secret for now.
    [switch]$UseClientSecret
)
$ErrorActionPreference = "Stop"

$subId = az account show --query id -o tsv
if (-not $subId) { throw "Not signed in to Azure: run az login first." }
$suffix = $subId.Substring($subId.Length - 4)
$rg = "testlabapp-$suffix"
$app = "labapp-$suffix"
$vault = "testlabkv-$suffix"
Write-Host "Subscription suffix $suffix · web app $app · resource group $rg · vault $vault"

# --- 1. What is there now -------------------------------------------------------------

# App settings (the app may not exist yet on a first run).
$settings = @()
$json = az webapp config appsettings list -g $rg -n $app -o json 2>$null
if ($LASTEXITCODE -eq 0 -and $json) { $settings = $json | ConvertFrom-Json }
function Get-Setting($name) {
    $item = $settings | Where-Object { $_.name -eq $name }
    if (-not $item) { return "" }
    return [string]$item.value
}
function Get-PlainSecretSetting($name) {
    # An old plain value (before Key Vault), not a Key Vault reference.
    $value = Get-Setting $name
    if ($value.StartsWith("@Microsoft.KeyVault")) { return "" }
    return $value
}
function Get-VaultValue($name) {
    try {
        $value = az keyvault secret show --vault-name $vault --name $name --query value -o tsv 2>$null
        if ($LASTEXITCODE -eq 0 -and $value) { return ([string]$value).Trim() }
    } catch {}
    return ""
}
function New-VmPassword {
    # 24 characters with upper, lower, digit and symbol (Windows needs 3 of the 4).
    $sets = @("ABCDEFGHJKLMNPQRSTUVWXYZ", "abcdefghijkmnopqrstuvwxyz", "23456789", "!@#%*-_=+?")
    $all = -join $sets
    $chars = @()
    foreach ($set in $sets) { $chars += $set[[System.Security.Cryptography.RandomNumberGenerator]::GetInt32($set.Length)] }
    while ($chars.Count -lt 24) { $chars += $all[[System.Security.Cryptography.RandomNumberGenerator]::GetInt32($all.Length)] }
    return -join ($chars | Sort-Object { [System.Security.Cryptography.RandomNumberGenerator]::GetInt32(1000000) })
}

# Who may use the page: keep the current list unless given.
if (-not $PSBoundParameters.ContainsKey("AllowedEmails")) { $AllowedEmails = Get-Setting "ALLOWED_EMAILS" }
$AllowedEmails = (($AllowedEmails -split "[,;\s]+") | Where-Object { $_ } | ForEach-Object { $_.Trim().ToLower() }) -join ","
if ($AllowedEmails) {
    Write-Host "Allowed emails: $AllowedEmails"
} else {
    Write-Host "No allowed emails yet: nobody can open the page. Add -AllowedEmails `"you@example.com`"." -ForegroundColor Yellow
}

# Secrets: wanted value per Key Vault name (empty = leave Key Vault as it is).
$wanted = [ordered]@{}
$current = @{}
foreach ($name in "vm-admin-username", "vm-admin-password", "github-token", "auth-client-id", "auth-issuer") {
    $current[$name] = Get-VaultValue $name
}

# VM username: -VmUsername > Key Vault > old app setting > "auser".
$user = $VmUsername
if (-not $user) { $user = $current["vm-admin-username"] }
if (-not $user) { $user = Get-PlainSecretSetting "VM_ADMIN_USERNAME" }
if (-not $user -or $user -eq "Not configured") { $user = "auser" }
$wanted["vm-admin-username"] = $user

# VM password: new if asked; else Key Vault > old app setting (so today's VM still matches) > new.
if ($NewVmPassword) {
    $wanted["vm-admin-password"] = New-VmPassword
    Write-Host "VM password: NEW (the current lab VM keeps its old password until it is rebuilt)" -ForegroundColor Yellow
} elseif ($current["vm-admin-password"]) {
    Write-Host "VM password: kept as is in Key Vault"
} else {
    $old = Get-PlainSecretSetting "VM_ADMIN_PASSWORD"
    if ($old -and $old -ne "Not configured") {
        $wanted["vm-admin-password"] = $old
        Write-Host "VM password: moved from the app settings into Key Vault"
    } else {
        $wanted["vm-admin-password"] = New-VmPassword
        Write-Host "VM password: made a new one"
    }
}

# GitHub token for the "Build lab" button.
if ($GitHubToken) {
    $wanted["github-token"] = $GitHubToken
} elseif (-not $current["github-token"]) {
    Write-Host ""
    Write-Host "GitHub token for the Build lab button (fine-grained, repo komorebidev/ideas, Actions: Read and write)."
    Write-Host "See ACCOUNTS-SETUP.md step 3. Press Enter to skip for now."
    $secure = Read-Host "Paste the token" -AsSecureString
    $plain = [System.Net.NetworkCredential]::new("", $secure).Password
    if ($plain) { $wanted["github-token"] = $plain.Trim() }
    else { Write-Host "Skipped: the page's Build lab button stays off until you run this again with -GitHubToken." -ForegroundColor Yellow }
} else {
    Write-Host "GitHub token: kept as is in Key Vault"
}

# Sign-in: -ClientId/-Issuer > Key Vault > what is on the app now.
$signinClientId = $ClientId
$signinIssuer = $Issuer.TrimEnd("/")
if (-not $signinClientId) { $signinClientId = $current["auth-client-id"] }
if (-not $signinIssuer) { $signinIssuer = $current["auth-issuer"].TrimEnd("/") }
if (-not ($signinClientId -and $signinIssuer)) {
    $auth = az rest --method get --uri "/subscriptions/$subId/resourceGroups/$rg/providers/Microsoft.Web/sites/$app/config/authsettingsV2/list?api-version=2024-04-01" -o json 2>$null
    if ($LASTEXITCODE -eq 0 -and $auth) {
        $aad = ($auth | ConvertFrom-Json).properties.identityProviders.azureActiveDirectory
        if ($aad -and $aad.registration) {
            if (-not $signinClientId) { $signinClientId = [string]$aad.registration.clientId }
            if (-not $signinIssuer) { $signinIssuer = [string]$aad.registration.openIdIssuer }
        }
    }
}
if ($signinClientId) { $wanted["auth-client-id"] = $signinClientId }
if ($signinIssuer) { $wanted["auth-issuer"] = $signinIssuer }
if ($signinClientId -and $signinIssuer) {
    Write-Host "Sign-in: client $signinClientId"
    Write-Host "  issuer $signinIssuer"
} else {
    Write-Host "Sign-in is not set up yet: the page stays locked (see ACCOUNTS-SETUP.md step 1)." -ForegroundColor Yellow
}
$useSecret = if ($UseClientSecret -or $NewClientSecret) { "true" } else { "false" }
if ($NewClientSecret) { $wanted["auth-client-secret"] = $NewClientSecret }
elseif ($UseClientSecret -and -not (Get-VaultValue "auth-client-secret")) {
    $secure = Read-Host "Paste the client secret VALUE of the Test Lab app registration" -AsSecureString
    $wanted["auth-client-secret"] = [System.Net.NetworkCredential]::new("", $secure).Password
}

# --- 2. Deploy --------------------------------------------------------------------------
$me = az ad signed-in-user show --query id -o tsv
Write-Host "Deploying main.bicep (takes a few minutes)..."
az deployment sub create `
    --name testlab-app `
    --location $Location `
    --template-file main.bicep `
    --parameters location=$Location `
        allowedEmails=$AllowedEmails `
        authClientId=$signinClientId `
        authIssuer=$signinIssuer `
        authUseClientSecret=$useSecret `
        adminPrincipalId=$me `
    --output none
$deployOk = ($LASTEXITCODE -eq 0)
if ($deployOk) { Write-Host "Deployed." }
else { Write-Host "Deployment FAILED (see the error above). Saving secrets to Key Vault anyway if the vault exists..." -ForegroundColor Red }

# --- 3. Secrets into Key Vault (new permissions can take a minute or two: retry) ---------
$failed = $false
foreach ($key in $wanted.Keys) {
    $value = $wanted[$key]
    if (-not $value) { continue }
    if ($current.ContainsKey($key) -and $current[$key] -eq $value) { continue }  # unchanged
    $saved = $false
    for ($try = 1; $try -le 12 -and -not $saved; $try++) {
        $tmp = New-TemporaryFile
        try {
            Set-Content -Path $tmp -Value $value -NoNewline
            az keyvault secret set --vault-name $vault --name $key --file $tmp --output none 2>$null
            if ($LASTEXITCODE -eq 0) { $saved = $true }
        } finally {
            Remove-Item $tmp -Force
        }
        if (-not $saved) { Start-Sleep -Seconds 15 }
    }
    if ($saved) { Write-Host "  saved $key in Key Vault" }
    else { $failed = $true; Write-Host "  could not save $key yet: run this script again in a few minutes" -ForegroundColor Yellow }
}

if (-not $deployOk) {
    Write-Host "Stopped before restarting the app. Fix the error above, then run this script again (it is safe to re-run)." -ForegroundColor Red
    exit 1
}

# --- 4. Restart so the app reads the secrets from Key Vault ------------------------------
az webapp restart -g $rg -n $app --output none
if ($LASTEXITCODE -ne 0) { Write-Host "Restart failed: restart $app in the portal." -ForegroundColor Red; exit 1 }
$hostName = az webapp show -g $rg -n $app --query defaultHostName -o tsv
Write-Host ""
if ($failed) { Write-Host "Done, but some secrets were not saved (see above): run again in a few minutes." -ForegroundColor Yellow }
else { Write-Host "Done." -ForegroundColor Green }
Write-Host "Check:   https://$hostName/api/health"
Write-Host "Open:    https://$hostName/"
Write-Host "Code:    if the page shows Azure's default page, run the 'Test Lab · deploy app' workflow on GitHub."
