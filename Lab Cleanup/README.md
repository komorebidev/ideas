# Nightly Azure Resource Group Cleanup

Every night at 19:00 Japan time, resource groups whose names match a wildcard pattern are deleted.

## What gets deleted (check this before naming anything)

> [!WARNING]
> **Any resource group with `lab` anywhere in its name is deleted every night** (local version, used on student accounts). Matching ignores upper/lower case.

There are two versions, with different patterns:

| | **Local workaround** (student accounts) | **Azure Automation** |
|---|---|---|
| Where it runs | Windows Task Scheduler on your PC, 19:00 local time | Automation Account `aa-nightly-rg-cleanup`, 19:00 JST |
| Why | Azure student accounts can't deploy to the region Automation needs | |
| Pattern | `*lab*` (in `Local workaround/cleanup.ps1`) | `lab*` (default `resourceGroupNamePatterns` in `bicep/main.bicep`) |
| Kept even if it matches | Nothing | Its own resource group (`rg-nightly-cleanup`) |
| Dry run | `$dryRun = $false` in `cleanup.ps1` | `dryRun = false` by default |

Examples with `*lab*`:

| Resource group | Deleted? |
|---|---|
| `testlab-d3c0` (Test Lab VM) | Yes |
| `natgw-lab-d3c0` | Yes |
| `testlabapp-d3c0` (old Test Lab web app) | **Yes** (that's why it moved) |
| `vmpanel-d3c0` (Test Lab web app now) | No |
| `tango-d3c0` | No |

**Anything meant to stay up must not have `lab` in its resource group name.** Test Lab's web page and Key Vault ([komorebidev/test-lab](https://github.com/komorebidev/test-lab)) live in `vmpanel-<suffix>` for this reason. Only resource group names count: resources inside a kept group (e.g. a web app called `labapp-d3c0`) are safe.

To change what is deleted, edit `$resourceGroupNamePatterns` in `Local workaround/cleanup.ps1` (or redeploy `bicep/main.bicep` with `resourceGroupNamePatterns`), then update this table.

## Azure Automation version

- The Automation Account's managed identity gets subscription-level `Contributor`. This is broad; use a custom role if you want narrower permissions.
- Keep the Automation Account's own resource group excluded (it is, by name, via `ExcludedResourceGroupName`).
- `automation.bicep` imports and publishes `runbook.ps1`, creates the 19:00 JST schedule and links them, all through a deployment script. No manual import is needed.
- The schedule's parameters are set only the first time. To change the patterns later, edit the schedule link in the portal (Automation Account → Runbooks → `NightlyResourceGroupCleanup` → Schedules → Parameters), or delete the link and redeploy.

### Deploy

```bash
az deployment sub create \
  --location japanwest \
  --template-file main.bicep \
  --parameters resourceGroupNamePatterns='["lab*"]' dryRun=true
```

### Validate

Run the runbook manually with dry run on and check the list it prints. When the matches are right, redeploy with `dryRun=false`.

## Local workaround

See [Local workaround/README.md](Local%20workaround/README.md): certificate sign-in, `set_task.ps1` to register the 19:00 task, and how to run it by hand.

## Files

- `bicep/main.bicep`: subscription-scope entry point, cleanup resource group, subscription RBAC, default patterns
- `bicep/automation.bicep`: Automation Account, runbook import and publish, schedule, job link
- `bicep/runbook.ps1`: wildcard matching and cleanup (Automation version)
- `Local workaround/cleanup.ps1`: wildcard matching and cleanup (local version, patterns at the top)
