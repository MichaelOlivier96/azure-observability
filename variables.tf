variable "subscription_id" {
  type        = string
  description = "Azure Subscription ID (leave null to read from ARM_SUBSCRIPTION_ID or Azure CLI context)"
  default     = null
}

variable "project_name" {
  type        = string
  description = "Short lowercase alphanumeric prefix used for naming resources"
  default     = "obs"

  validation {
    condition     = can(regex("^[a-z0-9]{2,12}$", var.project_name))
    error_message = "Project name must be 2 to 12 lowercase alphanumeric characters."
  }
}

variable "environment" {
  type        = string
  description = "Deployment environment (dev, staging, prod)"
  default     = "dev"

  validation {
    condition     = contains(["dev", "staging", "prod"], var.environment)
    error_message = "Environment must be one of: dev, staging, prod."
  }
}

variable "location" {
  type        = string
  description = "Azure region for resources"
  default     = "southafricanorth"
}

variable "vnet_address_space" {
  type        = list(string)
  description = "Address space for the Virtual Network"
  default     = ["10.10.0.0/16"]
}

variable "public_subnet_prefix" {
  type        = list(string)
  description = "CIDR block for the public web subnet"
  default     = ["10.10.1.0/24"]
}

variable "private_subnet_prefix" {
  type        = list(string)
  description = "CIDR block for the private delegated database subnet"
  default     = ["10.10.2.0/24"]
}

variable "web_vm_size" {
  type        = string
  description = "Azure VM size for the public web server"
  default     = "Standard_B2as_v2"
}

variable "admin_username" {
  type        = string
  description = "Admin username for the web Linux VM"
  default     = "azureadmin"
}

variable "ssh_public_key" {
  type        = string
  description = "SSH public key string required by azurerm_linux_virtual_machine (e.g., contents of ~/.ssh/id_ed25519.pub)"
}

variable "db_admin_username" {
  type        = string
  description = "Administrator login for Azure Database for PostgreSQL Flexible Server"
  default     = "psqladmin"

  validation {
    condition     = !contains(["admin", "administrator", "root", "guest", "azure_superuser", "postgres"], lower(var.db_admin_username))
    error_message = "Database admin username cannot be a reserved name (admin, administrator, root, guest, azure_superuser, postgres)."
  }
}

variable "key_vault_id" {
  type        = string
  description = "Azure Resource ID of the Key Vault storing runtime deployment secrets"
}

variable "db_admin_password_secret_name" {
  type        = string
  description = "Name of the Key Vault secret containing the PostgreSQL administrator password"
  default     = "db-admin-password"
}

variable "db_admin_password_version" {
  type        = number
  description = "Write-only password version counter (increment to rotate the PostgreSQL password)"
  default     = 1

  validation {
    condition     = var.db_admin_password_version >= 1 && floor(var.db_admin_password_version) == var.db_admin_password_version
    error_message = "Database admin password version must be a positive integer (>= 1)."
  }
}

variable "db_sku_name" {
  type        = string
  description = "SKU name for Azure Database for PostgreSQL Flexible Server"
  default     = "GP_Standard_D2s_v3"
}

variable "db_version" {
  type        = string
  description = "PostgreSQL major engine version"
  default     = "16"
}

variable "db_storage_mb" {
  type        = number
  description = "Allocated storage in MB for PostgreSQL Flexible Server"
  default     = 32768
}

variable "db_name" {
  type        = string
  description = "Name of the initial application database created on the PostgreSQL server"
  default     = "appdb"
}

variable "db_server_parameters" {
  type        = map(string)
  description = "PostgreSQL Flexible Server configuration parameters for logging, slow query auditing, and connection throttling"
  default = {
    log_checkpoints              = "on"
    log_connections              = "on"
    log_disconnections           = "on"
    "connection_throttle.enable" = "on"
    log_min_duration_statement   = "1000"
  }
}

variable "tags" {
  type        = map(string)
  description = "Common tags applied across resources"
  default = {
    managed_by = "terraform"
    project    = "azure-observability"
  }
}
