output "web_vm_id" {
  description = "Resource ID of the web Linux Virtual Machine"
  value       = azurerm_linux_virtual_machine.web.id
}

output "web_public_ip_id" {
  description = "Resource ID of the web public IP address"
  value       = azurerm_public_ip.web.id
}

output "web_public_ip" {
  description = "Public IPv4 address assigned to the web server"
  value       = azurerm_public_ip.web.ip_address
}

output "web_private_ip" {
  description = "Private IPv4 address assigned to the web server NIC"
  value       = azurerm_network_interface.web.private_ip_address
}

output "web_vm_name" {
  description = "Name of the web Linux Virtual Machine"
  value       = azurerm_linux_virtual_machine.web.name
}
