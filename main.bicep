param location string = resourceGroup().location
param appLocation string = 'eastus2'
resource workspace 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: 'log-p16-${uniqueString(resourceGroup().id)}'
  location: location
  properties: {
    sku: {
      name: 'PerGB2018'
    }
    retentionInDays: 30
  }
}

  resource appPlan 'Microsoft.Web/serverfarms@2023-12-01' = {
  name: 'plan-p16'
  location: appLocation
  sku: {
    name: 'B1'
    tier: 'Basic'
    capacity: 1
  }
}

resource webApp 'Microsoft.Web/sites@2023-12-01' = {
  name: 'app-p16-${uniqueString(resourceGroup().id)}'
  location: appLocation
  properties: {
    serverFarmId: appPlan.id
    httpsOnly: true
  }
}

resource requestLogs 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  name: 'send-http-logs-to-workspace'
  scope: webApp
  properties: {
    workspaceId: workspace.id
    logAnalyticsDestinationType: 'Dedicated'
    logs: [
      {
        category: 'AppServiceHTTPLogs'
        enabled: true
      }
    ]
  }
}
