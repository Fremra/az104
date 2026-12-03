@description('Størrelsen på VM-ene')
param vmSize string = 'Standard_D2als_v6'

@description('Brukernavnet til administratoren')
param adminUsername string = 'azureuser'

@secure()
@description('Passordet til administratoren. Vi logger ikke inn på VM-ene, så du trenger det ikke')
param adminPassword string = 'Az-${newGuid()}'

var stNavn = 'stuke10${uniqueString(resourceGroup().id)}'

@description('Webserveren bruker Python, som allerede finnes i Ubuntu. Subnettene er private, så VM-ene kan ikke laste ned pakker')
var webserver = '''
#cloud-config
write_files:
  - path: /etc/systemd/system/web.service
    content: |
      [Unit]
      Description=Webserver som svarer med navnet til VM-en
      [Service]
      ExecStart=/usr/bin/python3 -m http.server 80 --directory /var/www
      Restart=always
      [Install]
      WantedBy=multi-user.target
runcmd:
  - mkdir -p /var/www
  - hostname > /var/www/index.html
  - systemctl daemon-reload
  - systemctl enable --now web
'''

@description('Skriptet sjekk tester det vm-klient skal få til: webserveren, navnet og blobene')
var sjekk = '''
#cloud-config
write_files:
  - path: /usr/local/bin/sjekk
    permissions: '0755'
    content: |
      #!/usr/bin/env python3
      import json, socket, subprocess, urllib.error, urllib.request

      def web():
          try:
              return urllib.request.urlopen('http://10.10.1.4', timeout=5).read().decode().strip()
          except Exception:
              return 'svarer ikke'

      def navn():
          subprocess.run(['resolvectl', 'flush-caches'], capture_output=True)
          try:
              return socket.gethostbyname('web.uke10.intern')
          except Exception:
              return 'finnes ikke'

      def blob():
          imds = 'http://169.254.169.254/metadata/identity/oauth2/token?api-version=2018-02-01&resource=https://storage.azure.com/'
          try:
              svar = urllib.request.urlopen(urllib.request.Request(imds, headers={'Metadata': 'true'}), timeout=5)
              token = json.load(svar)['access_token']
          except Exception:
              return 'fikk ikke token'
          url = 'https://__BLOB__/data?restype=container&comp=list'
          hode = {'Authorization': 'Bearer ' + token, 'x-ms-version': '2023-11-03'}
          try:
              urllib.request.urlopen(urllib.request.Request(url, headers=hode), timeout=10)
              return '200 OK'
          except urllib.error.HTTPError as e:
              return '%s %s' % (e.code, e.headers.get('x-ms-error-code', ''))
          except Exception:
              return 'svarer ikke'

      for tekst, svar in [('Webserveren 10.10.1.4', web()), ('Navnet web.uke10.intern', navn()), ('Blobene i containeren data', blob())]:
          print('%-30s%s' % (tekst + ':', svar))
'''

resource nsg 'Microsoft.Network/networkSecurityGroups@2024-05-01' = {
  name: 'nsg-app'
  location: resourceGroup().location
  properties: {
    securityRules: [
      {
        name: 'avvis-alt-inn'
        properties: {
          priority: 200
          direction: 'Inbound'
          access: 'Deny'
          protocol: '*'
          sourceAddressPrefix: '*'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '*'
        }
      }
      {
        name: 'tillat-web'
        properties: {
          priority: 300
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: '10.11.1.0/24'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '80'
        }
      }
    ]
  }
}

resource vnetApp 'Microsoft.Network/virtualNetworks@2024-05-01' = {
  name: 'vnet-app'
  location: resourceGroup().location
  properties: {
    addressSpace: {
      addressPrefixes: [ '10.10.0.0/16' ]
    }
    subnets: [
      {
        name: 'app'
        properties: {
          addressPrefix: '10.10.1.0/24'
          defaultOutboundAccess: false
          networkSecurityGroup: {
            id: nsg.id
          }
          serviceEndpoints: [
            {
              service: 'Microsoft.Storage'
            }
          ]
        }
      }
    ]
  }
}

resource vnetKlient 'Microsoft.Network/virtualNetworks@2024-05-01' = {
  name: 'vnet-klient'
  location: resourceGroup().location
  properties: {
    addressSpace: {
      addressPrefixes: [ '10.11.0.0/16' ]
    }
    subnets: [
      {
        name: 'klient'
        properties: {
          addressPrefix: '10.11.1.0/24'
          defaultOutboundAccess: false
        }
      }
    ]
  }
}

resource peering 'Microsoft.Network/virtualNetworks/virtualNetworkPeerings@2024-05-01' = {
  parent: vnetKlient
  name: 'klient-til-app'
  properties: {
    remoteVirtualNetwork: {
      id: vnetApp.id
    }
    allowVirtualNetworkAccess: true
  }
}

@description('Den private DNS-sonen gir webserveren navnet web.uke10.intern')
resource sone 'Microsoft.Network/privateDnsZones@2024-06-01' = {
  name: 'uke10.intern'
  location: 'global'
}

resource web 'Microsoft.Network/privateDnsZones/A@2024-06-01' = {
  parent: sone
  name: 'web'
  properties: {
    ttl: 60
    aRecords: [
      {
        ipv4Address: '10.10.1.4'
      }
    ]
  }
}

resource link 'Microsoft.Network/privateDnsZones/virtualNetworkLinks@2024-06-01' = {
  parent: sone
  name: 'app'
  location: 'global'
  properties: {
    virtualNetwork: {
      id: vnetApp.id
    }
    registrationEnabled: false
  }
}

var vmer = [
  {
    navn: 'vm-app'
    subnet: '${vnetApp.id}/subnets/app'
    ip: '10.10.1.4'
    customData: webserver
  }
  {
    navn: 'vm-klient'
    subnet: '${vnetKlient.id}/subnets/klient'
    ip: '10.11.1.4'
    customData: replace(sjekk, '__BLOB__', '${stNavn}.blob.${environment().suffixes.storage}')
  }
]

resource nic 'Microsoft.Network/networkInterfaces@2024-05-01' = [for v in vmer: {
  name: '${v.navn}-nic'
  location: resourceGroup().location
  properties: {
    ipConfigurations: [
      {
        name: 'ipconfig1'
        properties: {
          privateIPAllocationMethod: 'Static'
          privateIPAddress: v.ip
          subnet: {
            id: v.subnet
          }
        }
      }
    ]
  }
}]

@description('vm-klient har en managed identity, som den bruker til å lese blobene')
resource vm 'Microsoft.Compute/virtualMachines@2024-07-01' = [for (v, i) in vmer: {
  name: v.navn
  location: resourceGroup().location
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    hardwareProfile: {
      vmSize: vmSize
    }
    osProfile: {
      computerName: v.navn
      adminUsername: adminUsername
      adminPassword: adminPassword
      customData: base64(v.customData)
    }
    storageProfile: {
      imageReference: {
        publisher: 'Canonical'
        offer: 'ubuntu-24_04-lts'
        sku: 'server'
        version: 'latest'
      }
      osDisk: {
        name: '${v.navn}-osdisk'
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
          id: nic[i].id
          properties: {
            deleteOption: 'Delete'
          }
        }
      ]
    }
  }
}]

resource autoShutdown 'Microsoft.DevTestLab/schedules@2018-09-15' = [for (v, i) in vmer: {
  name: 'shutdown-computevm-${v.navn}'
  location: resourceGroup().location
  properties: {
    status: 'Enabled'
    taskType: 'ComputeVmShutdownTask'
    dailyRecurrence: {
      time: '2000'
    }
    timeZoneId: 'W. Europe Standard Time'
    targetResourceId: vm[i].id
    notificationSettings: {
      status: 'Disabled'
    }
  }
}]

@description('Storage accounten slipper bare inn trafikk fra utvalgte subnett')
resource st 'Microsoft.Storage/storageAccounts@2023-05-01' = {
  name: stNavn
  location: resourceGroup().location
  sku: {
    name: 'Standard_LRS'
  }
  kind: 'StorageV2'
  properties: {
    minimumTlsVersion: 'TLS1_2'
    allowBlobPublicAccess: false
    networkAcls: {
      defaultAction: 'Deny'
      bypass: 'AzureServices'
      virtualNetworkRules: [
        {
          id: vnetApp.properties.subnets[0].id
          action: 'Allow'
        }
      ]
    }
  }
}

resource blobber 'Microsoft.Storage/storageAccounts/blobServices@2023-05-01' = {
  parent: st
  name: 'default'
}

resource data 'Microsoft.Storage/storageAccounts/blobServices/containers@2023-05-01' = {
  parent: blobber
  name: 'data'
}

resource laas 'Microsoft.Authorization/locks@2020-05-01' = {
  scope: st
  name: 'ikke-slett'
  properties: {
    level: 'CanNotDelete'
    notes: 'Dataene skal ikke slettes'
  }
}

@description('Alert rulen skal gi en alert hver gang vm-app startes på nytt')
resource alert 'Microsoft.Insights/activityLogAlerts@2020-10-01' = {
  name: 'vm-app-omstart'
  location: 'Global'
  properties: {
    enabled: true
    scopes: [
      vm[1].id
    ]
    condition: {
      allOf: [
        {
          field: 'category'
          equals: 'Administrative'
        }
        {
          field: 'operationName'
          equals: 'Microsoft.Compute/virtualMachines/restart/action'
        }
        {
          field: 'status'
          equals: 'Succeeded'
        }
      ]
    }
    actions: {
      actionGroups: []
    }
  }
}
