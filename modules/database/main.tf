resource "azurerm_private_dns_zone" "postgres" {
  name                = "${var.name_prefix}-${var.name_suffix}.private.postgres.database.azure.com"
  resource_group_name = var.rg_name
  tags                = var.tags
}

resource "azurerm_private_dns_zone_virtual_network_link" "postgres" {
  name                  = "${var.name_prefix}-psql-dns-link"
  private_dns_zone_name = azurerm_private_dns_zone.postgres.name
  virtual_network_id    = var.vnet_id
  resource_group_name   = var.rg_name
  tags                  = var.tags
}

resource "azurerm_postgresql_flexible_server" "this" {
  name                              = "${var.name_prefix}-psql-${var.name_suffix}"
  resource_group_name               = var.rg_name
  location                          = var.location
  version                           = var.postgres_version
  delegated_subnet_id               = var.delegated_subnet_id
  private_dns_zone_id               = azurerm_private_dns_zone.postgres.id
  public_network_access_enabled     = false
  administrator_login               = var.admin_username
  administrator_password_wo         = var.admin_password
  administrator_password_wo_version = var.admin_password_version
  storage_mb                        = var.storage_mb
  sku_name                          = var.sku_name
  backup_retention_days             = 7
  geo_redundant_backup_enabled      = false
  tags                              = var.tags

  # Prevents Azure DNS registration race conditions before the VNet link is ready
  depends_on = [azurerm_private_dns_zone_virtual_network_link.postgres]

  lifecycle {
    ignore_changes = [zone]

    postcondition {
      condition     = !self.public_network_access_enabled
      error_message = "PostgreSQL Flexible Server must remain private (public_network_access_enabled = false)."
    }
  }
}

resource "azurerm_postgresql_flexible_server_configuration" "this" {
  for_each = var.server_parameters

  name      = each.key
  server_id = azurerm_postgresql_flexible_server.this.id
  value     = each.value
}

resource "azurerm_postgresql_flexible_server_database" "this" {
  name      = var.db_name
  server_id = azurerm_postgresql_flexible_server.this.id
  collation = "en_US.utf8"
  charset   = "UTF8"
}
