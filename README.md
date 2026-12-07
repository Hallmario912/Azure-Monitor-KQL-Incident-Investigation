# Project 16 | Azure Infrastructure Troubleshooting & KQL Incident Investigation

**December 6, 2026 · Production-style lab · Recovery verified · Resources deleted**

## Executive summary

This hands-on Azure engineering lab involved two distinct investigations: an unexpected infrastructure provisioning blocker and a deliberately simulated application incident. I used Bicep, Azure CLI, PowerShell 7.7.1, Azure Monitor and KQL to investigate both, document evidence and verify recovery.

| Investigation | Finding | Outcome |
|---|---|---|
| Infrastructure deployment | B1 App Service quota enforcement blocked deployment; an unused Bicep location parameter also prevented the intended regional test | Corrected the template, escalated the quota issue and successfully deployed in West US 2 |
| Application incident | A deliberately incomplete ZIP release omitted `status.html` | Isolated HTTP 404 failures, corrected the KQL search window, rolled back and verified HTTP 200 recovery |

The underlying quota discrepancy was not confirmed resolved by Microsoft. The regional workaround enabled the lab to proceed. The application incident was simulated, not a real customer outage.

## Architecture

```mermaid
flowchart LR
    Client[PowerShell HTTP requests] --> App[Windows Web App - West US 2]
    Plan[B1 App Service plan - West US 2] --- App
    App --> Diag[Diagnostic setting: AppServiceHTTPLogs]
    Diag --> LAW[Log Analytics workspace - East US]
    LAW --> KQL[KQL incident investigation]
    Bicep[Bicep + Azure CLI] -. provisions .-> Plan
    Bicep -. provisions .-> App
    Bicep -. provisions .-> LAW
```

## Investigation A — Infrastructure deployment and quota troubleshooting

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



**Evidence — Initial deployment failure: nested B1 quota error**

![Initial deployment failure: nested B1 quota error](screenshots/Screenshot%202026-12-06%20152243.png)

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



**Evidence — First validation: unused appLocation warning and quota failure**

![First validation: unused appLocation warning and quota failure](screenshots/Screenshot%202026-12-06%20153020.png)

After the edit, the unused-parameter warning disappeared. App Service preflight still returned `SubscriptionIsOverQuotaForSku` with a limit of zero. I then tested Central US with a parameter override, without creating another resource group or workspace.

```powershell
az deployment group validate --resource-group rg-p16-kql --template-file .\main.bicep --parameters appLocation=centralus --output none
$LASTEXITCODE
```

Central US returned the same quota error and exit code `1`.



**Evidence — Validation after parameter correction: quota still blocks deployment**

![Validation after parameter correction: quota still blocks deployment](screenshots/Screenshot%202026-12-06%20153800.png)



**Evidence — Corrected Bicep resource blocks: App Service plan and web app use appLocation**

![Corrected Bicep resource blocks: App Service plan and web app use appLocation](screenshots/Screenshot%202026-12-06%20153841.png)

## 5. Compare the portal against deployment validation

In **Azure portal → Quotas → My quotas**, I checked **App Service (Public Preview)** and searched for **B1**. The portal describes **Total Regional VMs** as informational. The relevant rows were the individual B1 limits.

| Region | Portal B1 usage / limit | Result for this template |
|---|---:|---|
| East US | 0 / 30 | Deployment rejected one B1 instance; reported limit 0 |
| East US 2 | 0 / 30 | Preflight after the Bicep correction reported limit 0 |
| Central US | 0 / 0 | Preflight reported limit 0 and returned exit code 1 |

The East US and East US 2 portal values disagree with the limits App Service enforced. The cause of that discrepancy is still open. A quota request for East US with a new limit of one would be below the 30 already displayed.

## 6. Escalate the Central US quota block

I requested a Central US B1 limit of one through **My quotas**. Azure could not apply the adjustment and directed me to support. I opened **Support + troubleshooting**, chose **Yes, need more help**, then **Create a support request**. In the form I selected **Service and subscription limits (quotas)** and **Function or Web App (Windows and Linux)**. Under **Additional details**, I entered **Central US**, **B1**, and a new limit of **1**.



**Evidence — Central US quota request: increase B1 limit from zero to one**

![Central US quota request: increase B1 limit from zero to one](screenshots/Screenshot%202026-12-06%20155243.png)



**Evidence — Self-service quota adjustment rejected**

![Self-service quota adjustment rejected](screenshots/Screenshot%202026-12-06%20155345.png)



**Evidence — Azure portal guided troubleshooting: resource selection**

![Azure portal guided troubleshooting: resource selection](screenshots/Screenshot%202026-12-06%20160306.png)



**Evidence — Copilot guidance recommends quota support escalation**

![Copilot guidance recommends quota support escalation](screenshots/Screenshot%202026-12-06%20160528.png)



**Evidence — Guidance for creating an Azure support request**

![Guidance for creating an Azure support request](screenshots/Screenshot%202026-12-06%20160802.png)



**Evidence — Support and troubleshooting service selection**

![Support and troubleshooting service selection](screenshots/Screenshot%202026-12-06%20160900.png)

After submission, Azure Notifications displayed a green check beside **New Support Request** and issued a case number. This confirms Microsoft received the case. Quota approval and a successful deployment are separate milestones.

**Evidence — Azure notification confirms creation of the support request (redact case number before publishing)**

![Azure notification confirms creation of the support request (redact case number before publishing)](screenshots/Screenshot%202026-12-06%20162221.png)

## 7. Deploy in West US 2 and establish the baseline

West US 2 validation returned exit code `0`. I deployed with the same region override and reused the East US Log Analytics workspace.

```powershell
az deployment group validate --resource-group rg-p16-kql --template-file .\main.bicep --parameters appLocation=westus2 --output none
az deployment group create --name deploy-p16-westus2 --resource-group rg-p16-kql --template-file .\main.bicep --parameters appLocation=westus2 --query properties.provisioningState --output tsv
```



**Evidence — West US 2 validation succeeds with exit code zero**

![West US 2 validation succeeds with exit code zero](screenshots/Screenshot%202026-12-06%20162939.png)

## Investigation B — Application incident and recovery

I published `site.zip` with `index.html` and `status.html` at the ZIP root. PowerShell returned `200` and the expected headings for both pages. The workspace then showed both requests in `AppServiceHTTPLogs`.



**Evidence — Successful baseline ZIP deployment**

![Successful baseline ZIP deployment](screenshots/Screenshot%202026-12-06%20163443.png)



**Evidence — PowerShell baseline checks: both routes return HTTP 200**

![PowerShell baseline checks: both routes return HTTP 200](screenshots/Screenshot%202026-12-06%20163533.png)

The first route-filtered KQL query returned no rows. A subsequent broader query returned the expected HTTP records; the initial absence of results alone does not establish the cause.


**Evidence — Initial KQL baseline query returns no results**

![Initial KQL baseline query returns no results](screenshots/Screenshot%202026-12-06%20163839.png)



**Evidence — Broader KQL query confirms successful requests for both routes**

![Broader KQL query confirms successful requests for both routes](screenshots/Screenshot%202026-12-06%20164018.png)

## 8. Reproduce the application incident

I deliberately built `site-incident.zip` with only `index.html` and deployed it with `--clean true`. The homepage still linked to `/status.html`, but that file was missing from the release. This was a controlled fault in my lab.

```powershell
Compress-Archive -LiteralPath .\site\index.html -DestinationPath .\site-incident.zip -Force
az webapp deploy --resource-group rg-p16-kql --name $appName --src-path .\site-incident.zip --type zip --clean true
```


**Evidence — Incomplete incident ZIP deploys successfully — deployment success does not guarantee application health**

![Incomplete incident ZIP deploys successfully — deployment success does not guarantee application health](screenshots/Screenshot%202026-12-06%20164130.png)

I generated three paired requests using PowerShell. The homepage returned HTTP 200 every time, while the status page returned HTTP 404 every time.

```powershell
1..3 | ForEach-Object {
    foreach ($page in 'index.html', 'status.html') {
        $response = Invoke-WebRequest -Uri "$baseUrl/$page" -SkipHttpErrorCheck
        "$([DateTime]::UtcNow.ToString('HH:mm:ss')) UTC | /$page | HTTP $($response.StatusCode)"
    }
}
```


**Evidence — Three paired HTTP tests isolate the failure to status.html**

![Three paired HTTP tests isolate the failure to status.html](screenshots/Screenshot%202026-12-06%20164222.png)

## 9. Troubleshoot the KQL investigation

The first incident query used a narrow UTC window ending at 21:42:00 and returned no results. The failure records later shown in Log Analytics had timestamps around 21:42:46, outside that window. I widened the time filter and removed the exact host filter to inspect both routes directly.


**Evidence — Initial incident query returns no results within the narrow time window**

![Initial incident query returns no results within the narrow time window](screenshots/Screenshot%202026-12-06%20164338.png)

```kusto
AppServiceHTTPLogs
| where TimeGenerated >= datetime(2026-12-06 21:30:00)
| where CsUriStem in ("/index.html", "/status.html")
| project TimeGenerated, CsHost, CsUriStem, ScStatus
| order by TimeGenerated desc
```


**Evidence — Broader KQL query reveals three status-page 404s alongside successful homepage requests**

![Broader KQL query reveals three status-page 404s alongside successful homepage requests](screenshots/Screenshot%202026-12-06%20164424.png)

**Root cause:** the simulated release omitted `status.html`. The homepage remained available, so the evidence supports a route-specific failure rather than a complete App Service outage.

## 10. Roll back and verify recovery

I redeployed the original ZIP containing both pages, then checked the affected route directly.

```powershell
az webapp deploy --resource-group rg-p16-kql --name $appName --src-path .\site.zip --type zip --clean true --query provisioningState --output tsv
$response = Invoke-WebRequest -Uri "$baseUrl/status.html" -SkipHttpErrorCheck
$response.StatusCode
```


**Evidence — Rollback succeeds and the affected route returns HTTP 200 at 21:47:39 UTC**

![Rollback succeeds and the affected route returns HTTP 200 at 21:47:39 UTC](screenshots/Screenshot%202026-12-06%20164754.png)

The first post-rollback KQL capture still showed only the baseline and failure records. I checked the query again rather than treating the missing recovery record as proof that the rollback had failed.

```kusto
AppServiceHTTPLogs
| where TimeGenerated >= datetime(2026-12-06 21:30:00)
| where CsUriStem == "/status.html"
| project TimeGenerated, ScStatus
| order by TimeGenerated asc
```


**Evidence — Initial post-rollback log view: recovery record not yet visible**

![Initial post-rollback log view: recovery record not yet visible](screenshots/Screenshot%202026-12-06%20164850.png)



**Evidence — Final KQL evidence: 200, three 404s, then 200**

![Final KQL evidence: 200, three 404s, then 200](screenshots/Screenshot%202026-12-06%20165019.png)

### Incident timeline (UTC)

| December 6, 2026 | Evidence |
|---|---|
| 21:35:46.904 | Baseline status-page HTTP 200 recorded in KQL |
| 21:41:08 | Incomplete ZIP deployment completed |
| 21:41:56 | PowerShell first observed HTTP 404 |
| 21:42:46.940–.941 | KQL recorded three status-page failures |
| 21:47:39 | Direct post-rollback HTTP test returned 200 |
| 21:48:46.925 | First observed post-rollback HTTP 200 recorded in KQL |

The interval between the first logged failure and first logged recovery was **5 minutes 59.985 seconds**. These are sampled records, not a measurement of exact downtime. Direct requests and telemetry timestamps differed; I did not assume a specific ingestion delay or root cause for that difference.

## 11. Final infrastructure evidence


**Evidence — Resource group: Web App and B1 plan in West US 2, Log Analytics in East US**

![Resource group: Web App and B1 plan in West US 2, Log Analytics in East US](screenshots/Screenshot%202026-12-06%20165559.png)



**Evidence — Running Windows Web App on the B1 plan (redact subscription ID and account details)**

![Running Windows Web App on the B1 plan (redact subscription ID and account details)](screenshots/Screenshot%202026-12-06%20170036.png)



**Evidence — Diagnostic setting routes logs to the Log Analytics workspace**

![Diagnostic setting routes logs to the Log Analytics workspace](screenshots/Screenshot%202026-12-06%20170158.png)

## 12. Resource cleanup

After capturing evidence, I deleted the lab resource group and checked whether it still existed.

```powershell
az group delete --name rg-p16-kql --yes --no-wait
az group exists --name rg-p16-kql
```

The existence check initially returned `true` while deletion was pending, then returned `false`. Resource group deletion was verified. The web application is no longer hosted for live demonstration.

## 13. Lessons learned and operational improvements

- Read nested Azure deployment errors instead of relying on outer error codes.
- Treat quota portal values and actual deployment validation as separate evidence; escalate discrepancies instead of assuming approval.
- Parameterize resource locations and validate the intended region before deploying paid resources.
- A successful release is not proof that every application route works. Add route-level smoke tests and artifact completeness checks.
- Start with broader KQL queries when expected telemetry is absent; narrow the filters after confirming actual records and UTC timestamps.
- Verify recovery through direct HTTP tests and centralized logs, then document the evidence and clean up resources.

## Skills demonstrated

Azure App Service · Azure Monitor · Log Analytics · KQL · Bicep · Infrastructure as Code · Azure CLI · PowerShell · Regional quota troubleshooting · Support escalation · Application deployment and rollback · HTTP diagnostics · Root cause analysis · Cost-aware resource cleanup

## Post-Incident Update — Microsoft Support Resolution

**Date:** December 7, 2026

Microsoft Azure Support confirmed fulfillment of the
quota increase request following the B1 App Service
deployment failure.

- Service: Azure App Service
- SKU: Basic B1
- Region: Central US
- Previous quota: 0
- Approved quota: 1
- Support status: Request fulfilled
- Independent validation: Pending

### Microsoft Support Confirmation

![Microsoft Support Quota Approval](screenshots/IMG_0286.jpeg)

This update demonstrates real-world infrastructure
troubleshooting, vendor escalation, Azure quota
management, and remediation documentation.
