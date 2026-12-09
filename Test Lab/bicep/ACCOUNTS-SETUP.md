# Setting up Test Lab (sign-in, Key Vault, GitHub)

Same approach as Tango (`komorebidev/tango`, `bicep/ACCOUNTS-SETUP.md`), with two differences:

- **Invite only, always.** Only the emails in `-AllowedEmails` can open the page. There is no open sign-up mode. Everyone else sees *Not invited*.
- **It reuses Tango's External ID tenant** (`tangousers`), so there is no new tenant to create. Test Lab gets its own app registration in it.

> [!WARNING]
> **FUTURE WORK (same as Tango): sign-in has no client secret.** It uses the ID-token flow, so nothing expires. The recommended setup is the code flow with a client secret: create one on the `Test Lab` app registration and run `./setup-testlab.ps1 -UseClientSecret`. See Tango's guide, *Future work: client secret*.

You need: about 30 minutes, the Entra admin center, and PowerShell (Azure Cloud Shell or a Codespace with `pwsh`).

## Quick reference (after the first setup)

Run from `Test Lab/bicep`, signed in to your **normal** Azure account. The script remembers everything from the last run, so pass only what changes. It is always safe to re-run.

| I want to… | Do |
|---|---|
| Build the lab | Open the page → **Build lab** (5–10 minutes) |
| My IP changed | Open the page from the new place → **Allow my IP** |
| Add or remove someone | `./setup-testlab.ps1 -AllowedEmails "me@…,colleague@…"` (the full list: it replaces the old one) |
| Make a new VM password | `./setup-testlab.ps1 -NewVmPassword` (applies to the next lab you build) |
| Replace the GitHub token (it expired) | `./setup-testlab.ps1 -GitHubToken "github_pat_…"` |
| Build the lab every weekday morning | Set the repo variable `TESTLAB_CLIENT_IP`, then uncomment `schedule` in `.github/workflows/testlab-build.yml` |
| Check the setup | `https://labapp-<suffix>.azurewebsites.net/api/health` |
| See what sign-in sends | `https://labapp-<suffix>.azurewebsites.net/api/health/whoami` while signed in |
| Redeploy the Azure setup without changes | `./setup-testlab.ps1` |

## 1. App registration in Tango's External ID tenant

At <https://entra.microsoft.com>, switch to the **Tango Users** tenant (gear icon → **Directories + subscriptions** → **Switch**).

1. **Entra ID** → **App registrations** → **+ New registration**
   - Name: `Test Lab`
   - Supported account types: **Accounts in this organizational directory only** (single tenant)
   - Redirect URI: platform **Web**, `https://labapp-<suffix>.azurewebsites.net/.auth/login/aad/callback`
   - **Register**, then copy the **Application (client) ID**.
2. **Authentication** → *Implicit grant and hybrid flows* → tick **ID tokens** → **Save**.
3. **Token configuration** → **+ Add optional claim** → **ID** → tick **email** → **Add**. Tick *Turn on the Microsoft Graph email, profile permission* → **Add**. In **API permissions**, click **Grant admin consent** if the button is there.
4. **Issuer URL:** the same as Tango's: `https://tangousers.ciamlogin.com/<tenant ID>/v2.0`. (Tango's is saved in its Key Vault: `az keyvault secret show --vault-name tangokv-<suffix> --name auth-issuer --query value -o tsv`.)
5. **External Identities** → **User flows** → `signin-email` → **Applications** → **+ Add application** → **Test Lab** → **Select**. (Email codes, same as Tango.)

Anyone could still create a sign-in in the tenant through that flow (as with Tango), but Test Lab only lets in the emails on its list.

## 2. Run the setup script

Switch back to your **normal** directory. In Cloud Shell (PowerShell):

```powershell
gh repo clone komorebidev/ideas   # or: cd ideas; git pull
cd "ideas/Test Lab/bicep"
az account show --output table     # the subscription ID must end in your <suffix>
./setup-testlab.ps1 `
    -AllowedEmails "you@example.com" `
    -ClientId "<Application (client) ID>" `
    -Issuer "https://tangousers.ciamlogin.com/<tenant ID>/v2.0"
```

If the old `testlabapp-<suffix>` resource group still exists, delete it first (`az group delete --name testlabapp-<suffix>`): the web app keeps its name `labapp-<suffix>`, which can only exist once. The new home is `vmpanel-<suffix>`, which the nightly cleanup doesn't touch.

It asks for the GitHub token from step 3. Press **Enter** to skip it for now and add it later with `-GitHubToken`.

It, in order:

1. Reads what is there now (app settings, Key Vault, sign-in settings).
2. Deploys `main.bicep`: web app, Key Vault, sign-in settings, and the role that lets the page start and stop the VM.
3. Saves the secrets to Key Vault: the VM username (`auser` unless you pass `-VmUsername`), **a newly made VM password** (or the old one from the app settings, so today's VM still matches), the GitHub token, and the sign-in client ID and issuer.
4. Restarts the app.

It never prints a secret. If the deployment fails it says so in red and stops; fix it and run it again.

## 3. GitHub token for the Build lab button

The page runs the build workflow through GitHub's API, so it needs a token that can do only that:

1. GitHub → **Settings** → **Developer settings** → **Personal access tokens** → **Fine-grained tokens** → **Generate new token**.
2. Name `testlab-build`. Expiration: the longest offered (put the date in your calendar).
3. **Repository access** → **Only select repositories** → `komorebidev/ideas`.
4. **Repository permissions** → **Actions**: **Read and write**. Nothing else.
5. **Generate**, copy it, and paste it when `setup-testlab.ps1` asks (or `./setup-testlab.ps1 -GitHubToken "github_pat_…"`). It goes straight into Key Vault.

## 4. Let GitHub deploy and build (once)

From `Test Lab`, signed in with `az login` and `gh auth login`:

```powershell
cd ..
./setup-github.ps1
```

It creates two sign-ins with no passwords (GitHub uses short-lived tokens):

| Sign-in | Allowed to | Trusted for |
|---|---|---|
| `github-deploy` (shared with Tango) | Deploy web apps | This repo's `main` branch |
| `github-testlab-builder` | Contributor on the subscription (it creates `testlab-<suffix>`) | Only jobs using the GitHub environment `testlab`, which only runs from `main` |

It also creates the `testlab` environment and saves the secrets `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID` and `TESTLAB_BUILDER_CLIENT_ID`.

Then push anything to `Test Lab/app` (or **Actions** → **Test Lab · deploy app** → **Run workflow**) to deploy the new code.

## 5. Check it

1. `https://labapp-<suffix>.azurewebsites.net/api/health`: you want `sign_in`, `vm_password_from_key_vault` and `build_button` to be `true`, and `allowed_emails` above 0. Key Vault values can take a few minutes after the first run; restart the app if they stay `false`.
2. Open the page → **Sign in with email** → the code from your mail.
3. **Build lab**. The page shows the build and refreshes itself. When it's done, copy the IP and password into Remote Desktop.
4. *Not invited*? Open `/api/health/whoami`. If `email` is empty, check step 1.3.

## Problems we hit and how they were fixed

| What happened | Why | Fix |
|---|---|---|
| VM password typed by hand on every deploy (`${today}Pass!`) | `main.bicep` built the lab and the app together, with the password as a parameter | The password lives in Key Vault; `lab.bicep` reads it itself |
| The web page and its settings disappeared every night | Lab Cleanup deletes every resource group with `lab` in its name (`*lab*`), and the app was in `testlabapp-<suffix>` | The app moved to `vmpanel-<suffix>` (no `lab`, no `test`). Delete the old group before the first run |
| The web page lost its permission every night | The role was given on `testlab-<suffix>`, which the cleanup deletes | The role is given on the subscription; it only allows reading VMs and starting/stopping them |
| Remote Desktop blocked after deploying from a Codespace | The IP lookup returned the Codespace's IP, not the PC's | The page uses the IP your browser connects from (**Build lab** / **Allow my IP**) |
| Worried the build logs show IP addresses | The repo is public, so Actions logs are public | The workflow masks the IP and prints no outputs |
