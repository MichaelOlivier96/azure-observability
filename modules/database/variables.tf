variable "name_prefix" {
  type        = string
  description = "Prefix applied to database resource names"
}

variable "name_suffix" {
  type        = string
  description = "Random lowercase suffix for globally unique PostgreSQL naming"
}

variable "location" {
  type        = string
  description = "Azure region for the PostgreSQL Flexible Server"
}

variable "rg_name" {
  type        = string
  description = "Name of the Resource Group"
}

variable "vnet_id" {
  type        = string
  description = "Resource ID of the Virtual Network linked to the Private DNS Zone"
}

variable "delegated_subnet_id" {
  type        = string
  description = "Resource ID of the subnet delegated to Microsoft.DBforPostgreSQL/flexibleServers"
}

variable "admin_username" {
  type        = string
  description = "Administrator login for PostgreSQL Flexible Server"
}

variable "admin_password" {
  type        = string
  description = "Write-only administrator password for PostgreSQL Flexible Server"
  sensitive   = true
  ephemeral   = true
}

variable "admin_password_version" {
  type        = number
  description = "Version counter for write-only administrator_password_wo rotation"
}

variable "sku_name" {
  type        = string
  description = "SKU name for PostgreSQL Flexible Server (e.g., GP_Standard_D2s_v3, B_Standard_B1ms)"
}

variable "postgres_version" {
  type        = string
  description = "PostgreSQL engine major version"
}

variable "storage_mb" {
  type        = number
  description = "Provisioned storage in MB"
}

variable "db_name" {
  type        = string
  description = "Initial application database name"
}

variable "server_parameters" {
  type        = map(string)
  description = "Map of PostgreSQL Flexible Server configuration parameters (name => value)"
  default     = {}
}

variable "tags" {
  type        = map(string)
  description = "Tags applied to database resources"
}
