output "rg_id" {
  description = "Resource ID of the pre-created Azure Resource Group"
  value       = data.azurerm_resource_group.this.id
}

output "rg_name" {
  description = "Name of the pre-created Azure Resource Group"
  value       = data.azurerm_resource_group.this.name
}

output "vnet_id" {
  description = "Resource ID of the Virtual Network"
  value       = azurerm_virtual_network.this.id
}

# Referencing the NSG association guarantees the NSG is attached before any
# subnet consumer (VM NIC or Flexible Server) is created.
output "public_subnet_id" {
  description = "Resource ID of the public web subnet (after NSG association)"
  value       = azurerm_subnet_network_security_group_association.web.subnet_id
}

output "private_subnet_id" {
  description = "Resource ID of the private delegated DB subnet (after NSG association)"
  value       = azurerm_subnet_network_security_group_association.db.subnet_id
}

output "web_nsg_id" {
  description = "Resource ID of the web tier Network Security Group"
  value       = azurerm_network_security_group.web.id
}

output "db_nsg_id" {
  description = "Resource ID of the database tier Network Security Group"
  value       = azurerm_network_security_group.db.id
}
