output "db_server_id" {
  description = "Resource ID of the PostgreSQL Flexible Server"
  value       = azurerm_postgresql_flexible_server.this.id
}

output "db_fqdn" {
  description = "Private FQDN of the Azure Database for PostgreSQL Flexible Server"
  value       = azurerm_postgresql_flexible_server.this.fqdn
}

output "db_server_name" {
  description = "Name of the PostgreSQL Flexible Server resource"
  value       = azurerm_postgresql_flexible_server.this.name
}

output "db_name" {
  description = "Name of the initial application database"
  value       = azurerm_postgresql_flexible_server_database.this.name
}

output "private_dns_zone_name" {
  description = "Name of the Private DNS Zone linked to the VNet"
  value       = azurerm_private_dns_zone.postgres.name
}
