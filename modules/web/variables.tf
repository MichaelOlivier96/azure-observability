variable "name_prefix" {
  type        = string
  description = "Prefix applied to web tier resource names"
}

variable "location" {
  type        = string
  description = "Azure region for web tier resources"
}

variable "rg_name" {
  type        = string
  description = "Name of the Resource Group"
}

variable "subnet_id" {
  type        = string
  description = "Resource ID of the public web subnet"
}

variable "vm_size" {
  type        = string
  description = "Azure VM size for the web server"
}

variable "admin_username" {
  type        = string
  description = "Admin username for the web Linux VM"
}

variable "ssh_public_key" {
  type        = string
  description = "SSH public key string required by azurerm_linux_virtual_machine"
}

variable "db_fqdn" {
  type        = string
  description = "Private FQDN of the PostgreSQL Flexible Server"
}

variable "db_port" {
  type        = number
  description = "TCP port of the PostgreSQL Flexible Server"
}

variable "tags" {
  type        = map(string)
  description = "Tags applied to web tier resources"
}
