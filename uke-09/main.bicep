@description('Størrelsen på VM-en')
param vmSize string = 'Standard_D2als_v6'

@description('Brukernavnet til administratoren')
param adminUsername string = 'azureuser'

@secure()
@description('Passordet til administratoren. Vi logger ikke inn på VM-en, så du trenger det ikke')
param adminPassword string = 'Az-${newGuid()}'

resource pip 'Microsoft.Network/publicIPAddresses@2024-05-01' = {
  name: 'pip-ng'
  location: resourceGroup().location
  sku: {
    name: 'Standard'
  }
  properties: {
    publicIPAllocationMethod: 'Static'
  }
}

@description('NAT gatewayen gir VM-en vei ut. Agentene for backup, Site Recovery og Azure Monitor sender data til offentlige endepunkter')
resource ng 'Microsoft.Network/natGateways@2024-05-01' = {
  name: 'ng-uke09'
  location: resourceGroup().location
  sku: {
    name: 'Standard'
  }
  properties: {
    publicIpAddresses: [
      {
        id: pip.id
      }
    ]
  }
}

resource vnet 'Microsoft.Network/virtualNetworks@2024-05-01' = {
  name: 'vnet-uke09'
  location: resourceGroup().location
  properties: {
    addressSpace: {
      addressPrefixes: [ '10.9.0.0/16' ]
    }
    subnets: [
      {
        name: 'vm'
        properties: {
          addressPrefix: '10.9.1.0/24'
          defaultOutboundAccess: false
          natGateway: {
            id: ng.id
          }
        }
      }
    ]
  }
}

resource nic 'Microsoft.Network/networkInterfaces@2024-05-01' = {
  name: 'vm-uke09-nic'
  location: resourceGroup().location
  properties: {
    ipConfigurations: [
      {
        name: 'ipconfig1'
        properties: {
          privateIPAllocationMethod: 'Static'
          privateIPAddress: '10.9.1.4'
          subnet: {
            id: vnet.properties.subnets[0].id
          }
        }
      }
    ]
  }
}

@description('VM-en kjører Windows Server, fordi Site Recovery ikke støtter kjernene i de nyeste Ubuntu-bildene')
resource vm 'Microsoft.Compute/virtualMachines@2024-07-01' = {
  name: 'vm-uke09'
  location: resourceGroup().location
  properties: {
    hardwareProfile: {
      vmSize: vmSize
    }
    osProfile: {
      computerName: 'vm-uke09'
      adminUsername: adminUsername
      adminPassword: adminPassword
    }
    storageProfile: {
      imageReference: {
        publisher: 'MicrosoftWindowsServer'
        offer: 'WindowsServer'
        sku: '2022-datacenter-azure-edition-smalldisk'
        version: 'latest'
      }
      osDisk: {
        name: 'vm-uke09-osdisk'
        createOption: 'FromImage'
        deleteOption: 'Delete'
        managedDisk: {
          storageAccountType: 'StandardSSD_LRS'
        }
      }
    }
    networkProfile: {
      networkInterfaces: [
        {
          id: nic.id
          properties: {
            deleteOption: 'Delete'
          }
        }
      ]
    }
  }
}

resource autoShutdown 'Microsoft.DevTestLab/schedules@2018-09-15' = {
  name: 'shutdown-computevm-vm-uke09'
  location: resourceGroup().location
  properties: {
    status: 'Enabled'
    taskType: 'ComputeVmShutdownTask'
    dailyRecurrence: {
      time: '2000'
    }
    timeZoneId: 'W. Europe Standard Time'
    targetResourceId: vm.id
    notificationSettings: {
      status: 'Disabled'
    }
  }
}

@description('Log Analytics-workspacen som loggene og VM insights skriver til')
resource logg 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: 'log-uke09'
  location: resourceGroup().location
  properties: {
    sku: {
      name: 'PerGB2018'
    }
    retentionInDays: 30
  }
}

@description('Storage accounten er cache for Site Recovery og staging location når du gjenoppretter VM-en')
resource st 'Microsoft.Storage/storageAccounts@2023-05-01' = {
  name: 'stuke09${uniqueString(resourceGroup().id)}'
  location: resourceGroup().location
  sku: {
    name: 'Standard_LRS'
  }
  kind: 'StorageV2'
  properties: {
    minimumTlsVersion: 'TLS1_2'
    allowBlobPublicAccess: false
  }
}
