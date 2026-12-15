# Pre-created by bootstrap/setup.sh so CI/CD Managed Identities only require
# Resource Group-scoped RBAC instead of subscription-level Contributor (ADR-003).
data "azurerm_resource_group" "this" {
  name = "${var.name_prefix}-rg"
}

resource "azurerm_virtual_network" "this" {
  name                = "${var.name_prefix}-vnet"
  address_space       = var.vnet_address_space
  location            = var.location
  resource_group_name = data.azurerm_resource_group.this.name
  tags                = var.tags
}

resource "azurerm_subnet" "public" {
  name                            = "${var.name_prefix}-public-snet"
  resource_group_name             = data.azurerm_resource_group.this.name
  virtual_network_name            = azurerm_virtual_network.this.name
  address_prefixes                = var.public_subnet_prefix
  default_outbound_access_enabled = false
}

resource "azurerm_subnet" "private" {
  name                            = "${var.name_prefix}-private-snet"
  resource_group_name             = data.azurerm_resource_group.this.name
  virtual_network_name            = azurerm_virtual_network.this.name
  address_prefixes                = var.private_subnet_prefix
  default_outbound_access_enabled = false
  service_endpoints               = ["Microsoft.Storage"]

  delegation {
    name = "fs-postgresql-delegation"

    service_delegation {
      name = "Microsoft.DBforPostgreSQL/flexibleServers"
      actions = [
        "Microsoft.Network/virtualNetworks/subnets/join/action",
      ]
    }
  }
}

resource "azurerm_network_security_group" "web" {
  name                = "${var.name_prefix}-web-nsg"
  location            = var.location
  resource_group_name = data.azurerm_resource_group.this.name
  tags                = var.tags

  security_rule {
    name                       = "Allow-HTTP-Inbound"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "80"
    source_address_prefix      = "Internet"
    destination_address_prefix = "*"
  }

  # Public SSH (port 22) is intentionally omitted for maximum security posture.
  # Operator access uses Azure CLI (`az vm run-command invoke` / Serial Console),
  # or Azure Bastion in production environments.
}

resource "azurerm_network_security_group" "db" {
  name                = "${var.name_prefix}-db-nsg"
  location            = var.location
  resource_group_name = data.azurerm_resource_group.this.name
  tags                = var.tags

  # Azure does not support ASGs on PostgreSQL Flexible Server delegated subnets,
  # so inbound access is scoped to the public web subnet CIDR.
  security_rule {
    name                       = "Allow-PostgreSQL-From-Web-Subnet"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = tostring(var.db_port)
    source_address_prefix      = var.public_subnet_prefix[0]
    destination_address_prefix = var.private_subnet_prefix[0]
  }

  # Required for PostgreSQL Flexible Server internal node and HA communication
  security_rule {
    name                       = "Allow-PostgreSQL-Intra-Subnet-Inbound"
    priority                   = 110
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_ranges    = ["5432", "6432"]
    source_address_prefix      = var.private_subnet_prefix[0]
    destination_address_prefix = var.private_subnet_prefix[0]
  }

  # Overrides Azure's default AllowVnetInBound (priority 65000) so only
  # explicit rules above are permitted into the private database subnet.
  security_rule {
    name                       = "Deny-All-Other-Inbound"
    priority                   = 200
    direction                  = "Inbound"
    access                     = "Deny"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = "*"
    destination_address_prefix = "*"
  }

  security_rule {
    name                       = "Allow-PostgreSQL-Intra-Subnet-Outbound"
    priority                   = 100
    direction                  = "Outbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_ranges    = ["5432", "6432"]
    source_address_prefix      = var.private_subnet_prefix[0]
    destination_address_prefix = var.private_subnet_prefix[0]
  }

  # Required by PostgreSQL Flexible Server for automated backups and WAL archival
  security_rule {
    name                       = "Allow-AzureStorage-Outbound"
    priority                   = 110
    direction                  = "Outbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "443"
    source_address_prefix      = var.private_subnet_prefix[0]
    destination_address_prefix = "Storage"
  }
}

resource "azurerm_subnet_network_security_group_association" "web" {
  subnet_id                 = azurerm_subnet.public.id
  network_security_group_id = azurerm_network_security_group.web.id
}

resource "azurerm_subnet_network_security_group_association" "db" {
  subnet_id                 = azurerm_subnet.private.id
  network_security_group_id = azurerm_network_security_group.db.id
}
