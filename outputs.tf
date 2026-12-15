output "resource_group_name" {
  description = "Name of the Azure Resource Group containing the two-tier deployment"
  value       = module.network.rg_name
}

output "web_public_ip" {
  description = "Public IPv4 address of the web server"
  value       = module.web.web_public_ip
}

output "web_private_ip" {
  description = "Private IPv4 address of the web server inside the public subnet"
  value       = module.web.web_private_ip
}

output "web_vm_name" {
  description = "Name of the web Linux Virtual Machine (for az vm run-command invoke)"
  value       = module.web.web_vm_name
}

output "web_url" {
  description = "HTTP URL for reaching the web server from the internet"
  value       = "http://${module.web.web_public_ip}"
}

output "db_fqdn" {
  description = "Private FQDN of the Azure Database for PostgreSQL Flexible Server"
  value       = module.database.db_fqdn
}

output "db_server_name" {
  description = "Resource name of the Azure Database for PostgreSQL Flexible Server"
  value       = module.database.db_server_name
}

output "db_name" {
  description = "Name of the initial PostgreSQL application database"
  value       = module.database.db_name
}
