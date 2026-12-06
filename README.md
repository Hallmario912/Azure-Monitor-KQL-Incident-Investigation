# Project 16 | Investigating an Azure web outage with KQL

**December 6, 2026 · Recovery verified in Azure Monitor**

The lab ticket asks which website route failed after a change, when the failures started, and whether the route recovered. Before I could generate traffic, I hit a separate infrastructure issue. Azure created my Log Analytics workspace but rejected the B1 App Service plan. I resolved the deployment blocker by using West US 2, reproduced a route-specific HTTP 404 incident, investigated the logs with KQL, rolled back the release, verified recovery, and deleted the lab resource group.

## 1. Set up the project

I used Azure CLI from local PowerShell 7.7.1. The subscription check returned `Enabled`.

```powershell
az account show --query "{Subscription:name, State:state}" --output table
$project = Join-Path $HOME 'Documents\Azure-Labs\Project-16-KQL'
New-Item -ItemType Directory -Path $project -Force | Out-Null
Set-Location $project
code main.bicep
```

## 2. Define the infrastructure in Bicep

| Resource | Configuration | Purpose |
|---|---|---|
| Log Analytics workspace | `PerGB2018`, 30-day retention | Store HTTP request records for the investigation |
| Windows App Service plan | Basic `B1`, one instance | Provide compute for the web app |
| Web app | `serverFarmId: appPlan.id`, `httpsOnly: true` | Serve requests over HTTPS |
| Diagnostic setting | `scope: webApp`, `workspaceId: workspace.id`, `AppServiceHTTPLogs`, `Dedicated` | Route web server request records to the workspace |

The original template used the resource group's region for the workspace, plan and app. I compiled the template locally, created the East US resource group, then previewed the deployment.

```powershell
az bicep build --file .\main.bicep --stdout > $null
$LASTEXITCODE
az group create --name rg-p16-kql --location eastus --output table
az deployment group what-if --resource-group rg-p16-kql --template-file .\main.bicep
```

The build returned `0`. The preview reported **4 to create**. The next command was the first attempt to provision the paid plan.

## 3. Trace the failed deployment

```powershell
az deployment group create --name deploy-p16-kql --resource-group rg-p16-kql --template-file .\main.bicep --query properties.provisioningState --output tsv
```

Azure returned `DeploymentFailed`. The failed resource was `Microsoft.Web/serverfarms/plan-p16`. Although the outer error said `Unauthorized`, the inner message identified the constraint: B1 current limit **0**, current usage **0**, instances required **1**. I checked what Azure had already created before attempting another deployment.

```powershell
az resource list --resource-group rg-p16-kql --query "[].{Name:name, Type:type, Region:location}" --output table
```

The only listed resource was `log-p16-eysnswkiquaf4`, a `Microsoft.OperationalInsights/workspaces` resource in `eastus`. I kept it for the lab.

## 4. Check another region and correct the template

I queried the App Service provider for East US 2 quota using the active subscription ID.

```powershell
$subId = az account show --query id -o tsv
$quotaUrl = "https://management.azure.com/subscriptions/$subId/providers/Microsoft.Web/locations/eastus2/usages?api-version=2026-03-15"
az rest --method get --url $quotaUrl --query "value[].{Quota:name.localizedValue, Used:currentValue, Limit:limit}" -o table
```

The response showed `B1 VMs` at **0 of 30**. I added a second parameter so I could test another app region while reusing the East US workspace.

```bicep
param location string = resourceGroup().location
param appLocation string = 'eastus2'
```

On the first validation, the Bicep linter warned that `appLocation` was declared but never used. That attempt still used the original region. I corrected the `location` property directly below `name` in both `appPlan` and `webApp` to `location: appLocation`. The workspace kept `location: location`.

```powershell
az deployment group validate --resource-group rg-p16-kql --template-file .\main.bicep --output none
$LASTEXITCODE
```

After the edit, the unused-parameter warning disappeared. App Service preflight still returned `SubscriptionIsOverQuotaForSku` with a limit of zero. I then tested Central US with a parameter override, without creating another resource group or workspace.

```powershell
az deployment group validate --resource-group rg-p16-kql --template-file .\main.bicep --parameters appLocation=centralus --output none
$LASTEXITCODE
```

Central US returned the same quota error and exit code `1`.

## 5. Compare the portal against deployment validation

In **Azure portal → Quotas → My quotas**, I checked **App Service (Public Preview)** and searched for **B1**. The portal describes **Total Regional VMs** as informational. The relevant rows were the individual B1 limits.

| Region | Portal B1 usage / limit | Result for this template |
|---|---:|---|
| East US | 0 / 30 | Deployment rejected one B1 instance; reported limit 0 |
| East US 2 | 0 / 30 | Preflight after the Bicep correction reported limit 0 |
| Central US | 0 / 0 | Preflight reported limit 0 and returned exit code 1 |

The East US and East US 2 portal values disagree with the limits App Service enforced. The cause of that discrepancy is still open. A quota request for East US with a new limit of one would be below the 30 already displayed.

## Troubleshooting evidence

| Capture | What the screenshot establishes |
|---|---|
| 01 · East US deployment error | The `plan-p16` create operation required one B1 instance and reported a limit of zero. |
| 02 · First region edit | The yellow unused-parameter warning explains why the first validation did not test the intended region. |
| 03 · Validation after correction | The quota error persisted after the unused-parameter warning disappeared. |
| 04 · Bicep resource blocks | Lines 16 and 26 show the plan and app both using `appLocation`. |

The Central US result was captured as terminal text. For a public copy, crop subscription IDs, tracking IDs and account details out of screenshots while keeping the resource type, region where visible, error code and quota values legible.



![Bicep resource blocks using appLocation](screenshots/Screenshot%202026-12-06%20153841.png)

*Bicep resource blocks using appLocation*

## 6. Escalate the Central US quota block

I requested a Central US B1 limit of one through **My quotas**. Azure could not apply the adjustment and directed me to support. I opened **Support + troubleshooting**, chose **Yes, need more help**, then **Create a support request**. In the form I selected **Service and subscription limits (quotas)** and **Function or Web App (Windows and Linux)**. Under **Additional details**, I entered **Central US**, **B1**, and a new limit of **1**.

After submission, Azure Notifications displayed a green check beside **New Support Request** and issued a case number. This confirms Microsoft received the case. Quota approval and a successful deployment are separate milestones.

**Screenshot caption:** Azure confirms creation of the support case after self-service adjustment failed. Omit the case number from the public image.

## 7. Deploy in West US 2 and establish the baseline

West US 2 validation returned exit code `0`. I deployed with the same region override and reused the East US Log Analytics workspace.

```powershell
az deployment group validate --resource-group rg-p16-kql --template-file .\main.bicep --parameters appLocation=westus2 --output none
az deployment group create --name deploy-p16-westus2 --resource-group rg-p16-kql --template-file .\main.bicep --parameters appLocation=westus2 --query properties.provisioningState --output tsv
```

I published `site.zip` with `index.html` and `status.html` at the ZIP root. PowerShell returned `200` and the expected headings for both pages. The workspace then showed both requests in `AppServiceHTTPLogs`.



![Resource group overview: web app, App Service plan and Log Analytics workspace](screenshots/Screenshot%202026-12-06%20165559.png)

*Resource group overview: web app, App Service plan and Log Analytics workspace*


![Running Azure Web App and B1 App Service plan](screenshots/Screenshot%202026-12-06%20170036.png)

*Running Azure Web App and B1 App Service plan*


![Diagnostic setting connected to Log Analytics workspace](screenshots/Screenshot%202026-12-06%20170158.png)

*Diagnostic setting connected to Log Analytics workspace*

## 8. Reproduce the failure and roll back

I built `site-incident.zip` with only `index.html` and deployed it with `--clean true`. The homepage still linked to `/status.html`, but the release omitted that file. Three paired requests returned three homepage `200`s and three status-page `404`s. Redeploying the original ZIP restored the missing page.

```powershell
# Incident release
Compress-Archive -LiteralPath .\site\index.html -DestinationPath .\site-incident.zip -Force
az webapp deploy --resource-group rg-p16-kql --name $appName --src-path .\site-incident.zip --type zip --clean true

# Rollback after capturing the failed requests
az webapp deploy --resource-group rg-p16-kql --name $appName --src-path .\site.zip --type zip --clean true
```

| UTC, December 6 | Evidence |
|---|---|
| 21:35:46.904 | KQL recorded `200` for `/status.html` before the change. |
| 21:41:08 | The incident ZIP completed deployment. |
| 21:41:56 | PowerShell first observed a status-page `404`. |
| 21:42:46.940–.941 | KQL recorded three status-page `404`s. The homepage returned `200` in all three paired checks. |
| 21:47:39 | The post-rollback PowerShell check showed `/status.html` returning `200`. |
| 21:48:46.925 | KQL recorded the first observed post-rollback `200` for the affected route. |

The initial incident query ended at 21:42:00 UTC, before the log timestamps of the failed requests. Widening the window exposed the failures. The following query produced the five-row recovery screenshot.

```kusto
AppServiceHTTPLogs
| where TimeGenerated >= datetime(2026-12-06 21:30:00)
| where CsUriStem == "/status.html"
| project TimeGenerated, ScStatus
| order by TimeGenerated asc
```

**Outcome.** The status page returned `200 → 404 → 404 → 404 → 200`. The observed interval from the first logged failure to the first logged recovery was 5 minutes 59.985 seconds. Requests were sampled, so the exact downtime is unknown. Resource group cleanup was verified: `az group exists --name rg-p16-kql` returned `false`.


## 9. Cleanup

```powershell
az group delete --name rg-p16-kql --yes --no-wait
az group exists --name rg-p16-kql
# false
```

The resource group deletion was verified.

## Repository structure

Keep `README.md` at the repository root and the original PNG files in `screenshots/`. The embedded paths preserve the original filenames.
