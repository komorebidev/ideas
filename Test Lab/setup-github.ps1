<#
  One-time setup so GitHub can (1) deploy the Test Lab web app and (2) build the lab.
  Run once, in PowerShell, signed in with `az login` (and `gh auth login` to save the
  secrets for you), after bicep/setup-testlab.ps1 has created the web app.

    ./setup-github.ps1

  What it does:
   1. Deploy sign-in "github-deploy" (shared with Tango: may only deploy web apps).
      Trusts this repo's main branch.
   2. Build sign-in "github-testlab-builder" (Contributor on the subscription: it creates
      the testlab-<suffix> resource group). Trusted ONLY for jobs that use the GitHub
      environment "testlab", and that environment only runs from main.
   3. Creates the "testlab" environment in the repo.
   4. Saves the secrets AZURE_CLIENT_ID, AZURE_TENANT_ID, AZURE_SUBSCRIPTION_ID and
      TESTLAB_BUILDER_CLIENT_ID in the repo (or prints them to add by hand).

  No passwords are created: GitHub signs in with short-lived tokens (federated identity).
  Safe to run again.
#>
param(
  [string] $Repo = "komorebidev/ideas"
)
$ErrorActionPreference = "Stop"

$subId  = az account show --query id --output tsv
$tenant = az account show --query tenantId --output tsv
$scope  = "/subscriptions/$subId"
$hasGh  = [bool](Get-Command gh -ErrorAction SilentlyContinue)

if ($hasGh) { $info = gh api "repos/$Repo" | ConvertFrom-Json }
else { $info = Invoke-RestMethod "https://api.github.com/repos/$Repo" }
$owner, $name = $Repo.Split("/")

function Get-OrCreateApp($displayName) {
  $id = az ad app list --display-name $displayName --query "[0].appId" --output tsv
  if (-not $id) {
    $id = az ad app create --display-name $displayName --query appId --output tsv
    az ad sp create --id $id | Out-Null
    Write-Host "Created the $displayName sign-in."
  }
  return $id
}
function Set-Role($appId, $role) {
  $has = az role assignment list --assignee $appId --role $role --scope $scope --query "length(@)" --output tsv
  if ($has -eq "0") {
    # A brand-new sign-in can take a moment to appear: retry.
    for ($i = 1; $i -le 6; $i++) {
      az role assignment create --assignee $appId --role $role --scope $scope --output none 2>$null
      if ($LASTEXITCODE -eq 0) { Write-Host "Gave $role to $appId."; return }
      Start-Sleep -Seconds 10
    }
    throw "Could not give $role to $appId."
  }
}
# GitHub names a workflow either by name (repo:owner/repo:...) or, for repos created after
# July 15 2026 or that opted in, with permanent IDs (repo:owner@123/repo@456:...). Trust both.
function Set-Trust($appId, $credPrefix, $what) {
  $subjects = @{
    "$credPrefix"           = "repo:${Repo}:$what"
    "$credPrefix-immutable" = "repo:${owner}@$($info.owner.id)/${name}@$($info.id):$what"
  }
  foreach ($credName in $subjects.Keys) {
    $existing = az ad app federated-credential list --id $appId --query "[?name=='$credName'] | length(@)" --output tsv
    if ($existing -eq "0") {
      $credFile = New-TemporaryFile
      @{
        name      = $credName
        issuer    = "https://token.actions.githubusercontent.com"
        subject   = $subjects[$credName]
        audiences = @("api://AzureADTokenExchange")
      } | ConvertTo-Json | Set-Content -Path $credFile
      az ad app federated-credential create --id $appId --parameters "@$credFile" | Out-Null
      Remove-Item $credFile
      Write-Host "Trusted $($subjects[$credName])"
    }
  }
}

# 1. Deploy the app code (shared deploy sign-in, main branch).
$deployId = Get-OrCreateApp "github-deploy"
Set-Role $deployId "Website Contributor"
Set-Trust $deployId ("gh-" + $Repo.Replace("/", "-")).ToLower() "ref:refs/heads/main"

# 2. Build the lab (environment "testlab" only).
$builderId = Get-OrCreateApp "github-testlab-builder"
Set-Role $builderId "Contributor"
Set-Trust $builderId ("gh-" + $Repo.Replace("/", "-") + "-testlab").ToLower() "environment:testlab"

# 3 + 4. Environment and secrets.
$saved = $false
if ($hasGh) {
  # Environment "testlab", which only main may use.
  $envBody = New-TemporaryFile
  '{"deployment_branch_policy":{"protected_branches":false,"custom_branch_policies":true}}' | Set-Content -Path $envBody
  gh api -X PUT "repos/$Repo/environments/testlab" --input $envBody | Out-Null
  Remove-Item $envBody
  $policies = @(gh api "repos/$Repo/environments/testlab/deployment-branch-policies" --jq '.branch_policies[].name')
  if (-not ($policies -contains "main")) {
    gh api -X POST "repos/$Repo/environments/testlab/deployment-branch-policies" -f name=main -f type=branch | Out-Null
  }
  Write-Host "Environment 'testlab' is ready (main branch only)."

  $saved = $true
  gh secret set AZURE_CLIENT_ID           --repo $Repo --body $deployId;  if ($LASTEXITCODE -ne 0) { $saved = $false }
  gh secret set AZURE_TENANT_ID           --repo $Repo --body $tenant;    if ($LASTEXITCODE -ne 0) { $saved = $false }
  gh secret set AZURE_SUBSCRIPTION_ID     --repo $Repo --body $subId;     if ($LASTEXITCODE -ne 0) { $saved = $false }
  gh secret set TESTLAB_BUILDER_CLIENT_ID --repo $Repo --body $builderId; if ($LASTEXITCODE -ne 0) { $saved = $false }
}
if ($saved) {
  Write-Host "Saved the secrets in $Repo." -ForegroundColor Green
} else {
  Write-Host ""
  Write-Host "1. GitHub: $Repo > Settings > Environments > New environment > testlab"
  Write-Host "   (Deployment branches: Selected branches > main)"
  Write-Host "2. $Repo > Settings > Secrets and variables > Actions > New repository secret:"
  Write-Host "   AZURE_CLIENT_ID           = $deployId"
  Write-Host "   AZURE_TENANT_ID           = $tenant"
  Write-Host "   AZURE_SUBSCRIPTION_ID     = $subId"
  Write-Host "   TESTLAB_BUILDER_CLIENT_ID = $builderId"
}
Write-Host ""
Write-Host "Done. GitHub > Actions: 'Test Lab · deploy app' deploys the code; 'Test Lab · build lab' builds the lab."
