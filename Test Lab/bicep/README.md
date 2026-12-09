# Test Lab on Azure

A Flask web page (`labapp-<suffix>`) to build, start, stop and connect to a Windows test VM. `<suffix>` = the last 4 characters of the subscription ID (e.g. `d3c0`).

Sign-in setup, first-time steps and the quick reference are in [ACCOUNTS-SETUP.md](ACCOUNTS-SETUP.md).

## Two halves

| | **Permanent** | **Lab (disposable)** |
|---|---|---|
| Resource group | `vmpanel-<suffix>` | `testlab-<suffix>` |
| What's in it | Web app + plan, Key Vault `testlabkv-<suffix>` (plus a custom role on the subscription) | Network, Remote Desktop rule (NSG), public IP, VM `labvm-<suffix>`, auto-shutdown |
| Bicep | `main.bicep` | `lab.bicep` |
| Deployed by | `setup-testlab.ps1` (you, by hand, rarely) | The web page's **Build lab** button, or the **Test Lab · build lab** workflow |
| Deleted at 19:00 JST? | No | Yes (Lab Cleanup deletes every group matching `*lab*`) |

Lab Cleanup deletes **every resource group with "lab" anywhere in its name** (`*lab*` in its local `cleanup.ps1`; `lab*` in its Automation version). That's why the permanent half lives in `vmpanel-<suffix>`, with neither "lab" nor "test" in the name: it stays up overnight and can rebuild the lab. The old `testlabapp-<suffix>` was being deleted every night too. Never give the permanent group a name containing "lab".

## Three separate deploys

| | How | When |
|---|---|---|
| **App code** (`Test Lab/app`) | GitHub Actions `testlab-app.yml` | Every push to `main` that changes `Test Lab/app` |
| **Lab** (`lab.bicep`) | GitHub Actions `testlab-build.yml` | **Build lab** / **Allow my IP** on the page, **Run workflow** on GitHub, or a schedule |
| **Azure setup** (`main.bicep`) | `./setup-testlab.ps1` | Only when sign-in, the invite list, secrets or Azure resources change |

A `main.bicep` redeploy never touches the app code, and never touches the lab.

**Moving from `testlabapp-<suffix>`:** the web app and plan names (`labapp-<suffix>`, `testlab-plan-<suffix>`) stay the same and must be unique, so if `testlabapp-<suffix>` still exists (it's deleted at 19:00 anyway), delete it before the first `setup-testlab.ps1` run: `az group delete --name testlabapp-<suffix>`. If the web app itself is ever re-created, it starts empty: run **Test Lab · deploy app** on GitHub (**Actions** → **Run workflow**).

## Secrets: all in Key Vault

Nothing is typed in by hand. App settings point at Key Vault (`@Microsoft.KeyVault(...)`), so a redeploy can't blank them.

| Key Vault secret | Made by | Used by |
|---|---|---|
| `vm-admin-username` | `setup-testlab.ps1` (default `auser`, or `-VmUsername`) | `lab.bicep` (new VMs) and the page |
| `vm-admin-password` | `setup-testlab.ps1` makes a strong one (`-NewVmPassword` for a new one) | `lab.bicep` (new VMs) and the page |
| `github-token` | You paste it once (`setup-testlab.ps1` asks) | The page's **Build lab** button |
| `auth-client-id`, `auth-issuer` | `setup-testlab.ps1` saves them so later runs remember | Sign-in |

`lab.bicep` reads the username and password with `getSecret()` while it deploys, so they never pass through GitHub. A new password only applies to VMs built after it was made.

## Build the lab by hand (if GitHub isn't available)

From this folder, signed in to your normal Azure account, on the PC you'll use for Remote Desktop:

```powershell
$clientIp = (Invoke-RestMethod -Uri "https://ipinfo.io/ip").Trim()
az deployment sub create --name testlab-lab --location japaneast --template-file lab.bicep --parameters clientIp=$clientIp
```

Run it again when your IP changes: on a lab that exists it only updates the Remote Desktop rule.

## Deploy the app code by hand (if GitHub isn't available)

From `Test Lab/app`: `python zip.py`, then from `Test Lab`: `./deploy.ps1`.

## Marketplace image

- **Publisher:** `microsoftwindowsdesktop`
- **Offer:** `windows11preview-arm64`
- **Plan / SKU:** `win11-22h2-ent` (in `testlab.bicep`)
- **VM size:** `Standard_B2ps_v2`

Notes:

- Verify image and VM size availability in the target region.
- Windows ARM64 Preview may have compatibility limitations.
- Check Marketplace licensing requirements.
- The VM shuts itself down at 18:30 JST (`testlab.bicep`), half an hour before the 19:00 cleanup deletes the lab, so the two don't clash.

## Check service plan tier

* Make sure it is free tier

```powershell
az appservice plan list --query "[].{Name:name, ResourceGroup:resourceGroup, Location:location, Tier:sku.tier, SKU:sku.name, Capacity:sku.capacity}" -o table
```

## Scaling up and down service plans

### B1 tier paid

```powershell
az appservice plan update --name testlab-plan-d3c0 --resource-group vmpanel-d3c0 --sku B1
```

### F1 Tier free

```powershell
az appservice plan update --name testlab-plan-d3c0 --resource-group vmpanel-d3c0 --sku F1
```

## Get Public IP

```powershell
$subscriptionId = az account show --query id -o tsv
$subscriptionSuffix = $subscriptionId.Substring($subscriptionId.Length - 4)

$resourceGroupName = "testlab-$subscriptionSuffix"
$vmName = "labvm-$subscriptionSuffix"
$publicIpName = "$vmName-pip"

$publicIp = az network public-ip show `
    --resource-group $resourceGroupName `
    --name $publicIpName `
    --query ipAddress `
    --output tsv

Write-Host "VM Public IP: $publicIp"
```

## Remove test VM from Entra records

### Connect to Microsoft Graph

```powershell
Connect-MgGraph -Scopes "Device.ReadWrite.All"
```

### Find the device

```powershell
Get-MgDevice -Filter "displayName eq 'xxx'" |
    Select-Object DisplayName, Id
```

### Remove the device

```powershell
Remove-MgDevice -DeviceId "Id"
```

## List resource groups

```powershell
az group list --output table
```

## Cleanup:

```powershell
az group delete --name ***
```

# Troubleshooting Log

## 🚀 Overview of Issues Encountered & Fixes

During the deployment and configuration of this lab application, several key issues were resolved to ensure stable execution on Linux App Service.

### 1. Malformed Subscription ID
* **Problem:** The `AZURE_SUBSCRIPTION_ID` configuration was incorrectly stored with a `/subscriptions/` prefix, causing malformed ARM API requests.
* **Fix:** Cleaned the setting to contain **only the raw GUID**:
  ```powershell
  az webapp config appsettings set --name labapp-d3c0 --resource-group vmpanel-d3c0 --settings AZURE_SUBSCRIPTION_ID="<your-guid>"
  ```
### 2. Free Tier CPU Quota Exhaustion
* **Problem:** Frequent crash-loops on startup exhausted the Free (`F1`) tier's daily 60-minute CPU execution limit.
* **Fix:** Upgraded the App Service plan temporarily to Basic (`B1`) to remove limits and provide stable build performance:
  ```powershell
  az appservice plan update --name testlab-plan-d3c0 --resource-group vmpanel-d3c0 --sku B1
  ```
### 3. Missing Runtime Dependencies (`ModuleNotFoundError`)
* **Problem:** Azure's Oryx build engine did not automatically compile the virtual environment (`antenv`) or install `requirements.txt` packages from raw zip uploads.
* **Fix:** Enabled remote build automation via app settings and deployed using the standard zip deployment tool:
  ```powershell
  az webapp config appsettings set --name labapp-d3c0 --resource-group vmpanel-d3c0 --settings SCM_DO_BUILD_DURING_DEPLOYMENT=true
  az webapp deploy --name labapp-d3c0 --resource-group vmpanel-d3c0 --src-path ../app.zip --type zip
  ```
### 4. Managed Identity & Azure Permissions
* **Problem:** The app utilizes `DefaultAzureCredential()` to perform actions on Azure VMs, but lacked identity assignment.
* **Fix:** Enabled system-assigned managed identity on the Web App:
  ```powershell
  az webapp identity assign --name labapp-d3c0 --resource-group vmpanel-d3c0
  ```
### 5. Entra ID Authentication (`401 Unauthorized`)
* **Problem:** Code-level security checks look for Easy Auth headers (`X-MS-CLIENT-PRINCIPAL`). Without Microsoft Entra ID configured, the app returns a `401 Authentication Required` message.
* **Fix (old):** Configure Microsoft Entra ID (Easy Auth) under the **Authentication** blade in the Azure Portal.
* **Now:** Sign-in is email codes through Entra External ID, set up by `setup-testlab.ps1` (see ACCOUNTS-SETUP.md). The page sends you to `/login` instead of answering 401, and only emails on the invite list get in.

---

## 🛠️ Quick Deployment Commands

1. **Set Build Flag:**
   ```powershell
   az webapp config appsettings set --name labapp-d3c0 --resource-group vmpanel-d3c0 --settings SCM_DO_BUILD_DURING_DEPLOYMENT=true
   ```
2. **Deploy Zip Package:**
   ```powershell
   az webapp deploy --name labapp-d3c0 --resource-group vmpanel-d3c0 --src-path ../app.zip --type zip
   ```
3. **Tail Live Logs:**
   ```powershell
   az webapp log tail --name labapp-d3c0 --resource-group vmpanel-d3c0
   ```

# Azure Test Lab — RDP Client IP

## Client IP Problem

RDP connections to the Windows VM failed because the subnet's Network Security Group (NSG) allowed an outdated client IP address.

## Root Cause

The Bicep template creates an inbound rule allowing TCP port `3389` from the `clientIp` parameter:

- NSG: `vnet-testlab-d3c0-nsg`
- Rule: `allow-rdp-client-ip`
- Priority: `100`
- Destination port: `3389/TCP`
- Access: `Allow`
- Previously allowed IP: `23.97.62.121/32`
- Actual PC public IP: `20.210.133.210`

The deployment was run from GitHub Codespaces, so the IP lookup returned the Codespace's public IP instead of the PC's public IP.

**Important:** An IP lookup command returns the public IP of the environment running it. Codespaces and a local Windows PC can have different public IPs.

## Get the Correct Client IP

Run this command in PowerShell on the Windows PC used for RDP, **outside GitHub Codespaces**:

```powershell
$clientIp = (Invoke-RestMethod -Uri "https://ipinfo.io/ip").Trim()
$clientIp
```

## Deploy with the Correct IP

Easiest: open the web page from the PC you'll use for Remote Desktop and press **Allow my IP** (or **Build lab**). The page uses the IP your browser connects from, which avoids the Codespaces problem above.

By hand, pass the PC's public IP to `lab.bicep`:

```powershell
az deployment sub create --name testlab-lab --location japaneast --template-file lab.bicep --parameters clientIp=20.210.133.210
```

Replace the IP with the current value returned by the lookup command. Ensure the template path and other parameters match your deployment.

## Verify the NSG Rule

```powershell
az network nsg rule show --resource-group testlab-d3c0 --nsg-name vnet-testlab-d3c0-nsg --name allow-rdp-client-ip --query "{Source:sourceAddressPrefix,Port:destinationPortRange,Access:access}" -o table
```

The source should match the PC's current public IP, followed by `/32`.

## Security Notes

- Restrict RDP access to your own public IP using `/32`.
- Do not use `Any IP` for permanent RDP access.
- If your public IP changes, press **Allow my IP** on the web page (or run the build workflow / `lab.bicep` again with the new IP).
- If RDP still fails with the correct IP, check the VM's NIC-level NSG, effective security rules, public IP assignment, and Windows RDP configuration.
