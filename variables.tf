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

variable "key_vault_uri" {
  type        = string
  description = "Base URI of the bootstrap Key Vault storing runtime routing secrets"

  validation {
    condition     = can(regex("^https://[a-zA-Z0-9-]+\\.vault\\.azure\\.net/?$", var.key_vault_uri))
    error_message = "key_vault_uri must be a valid Azure Key Vault HTTPS URI (e.g., https://kv-obs-xxxx.vault.azure.net/)."
  }
}

variable "router_uami_id" {
  type        = string
  description = "ARM Resource ID of the pre-created uami-obs-router User-Assigned Managed Identity"

  validation {
    condition     = can(regex("^/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft\\.ManagedIdentity/userAssignedIdentities/[^/]+$", var.router_uami_id))
    error_message = "router_uami_id must be a valid Azure User-Assigned Managed Identity ARM resource ID with camelCase 'resourceGroups' (required by azurerm v4)."
  }
}

variable "operator_alert_email" {
  type        = string
  description = "Operator email address for Azure Monitor Action Groups and RG Consumption Budget alerts"
  sensitive   = true
}

variable "github_owner" {
  type        = string
  description = "GitHub repository owner for auto-opened incident issues and runbook URLs"
  default     = "MichaelOlivier96"
}

variable "github_repo" {
  type        = string
  description = "GitHub repository name for auto-opened incident issues and runbook URLs"
  default     = "azure-observability"
}

variable "github_pat_secret_name" {
  type        = string
  description = "Name of the Key Vault secret holding the scoped GitHub Fine-Grained PAT"
  default     = "github-incident-pat"
}

variable "law_retention_days" {
  type        = number
  description = "Log Analytics Workspace retention in days (30 days included at no extended-retention charge)"
  default     = 30

  validation {
    condition     = var.law_retention_days >= 30 && var.law_retention_days <= 90
    error_message = "Log Analytics retention must be between 30 and 90 days for lab cost control."
  }
}

variable "law_daily_quota_gb" {
  type        = number
  description = "Hard daily ingestion cap (GB/day) protecting the 5 GB/month free grant"
  default     = 0.5

  validation {
    condition     = var.law_daily_quota_gb > 0 && var.law_daily_quota_gb <= 1.0
    error_message = "Log Analytics daily_quota_gb must be > 0 and <= 1.0 GB/day to protect free-tier lab bounds."
  }
}

variable "budget_amount_usd" {
  type        = number
  description = "Monthly Azure Consumption Budget threshold (USD) on the workload Resource Group"
  default     = 15

  validation {
    condition     = var.budget_amount_usd >= 5 && var.budget_amount_usd <= 100
    error_message = "Monthly RG budget must be between $5 and $100 USD."
  }
}

variable "budget_start_date" {
  type        = string
  description = "First day of the month for the RG consumption budget period (YYYY-MM-01T00:00:00Z)"
  default     = "2026-12-01T00:00:00Z"

  validation {
    condition     = can(regex("^[0-9]{4}-[0-9]{2}-01T00:00:00Z$", var.budget_start_date))
    error_message = "budget_start_date must be formatted as YYYY-MM-01T00:00:00Z."
  }
}

variable "availability_geo_locations" {
  type        = list(string)
  description = "Azure Monitor synthetic availability probe population tags (EMEA nodes probing southafricanorth)"
  default     = ["emea-fr-pra-edge", "emea-nl-ams-azr"]
}

variable "metric_alerts" {
  type = map(object({
    description      = string
    target_key       = string
    metric_namespace = string
    metric_name      = string
    aggregation      = string
    operator         = string
    threshold        = number
    severity         = number
    frequency        = string
    window_size      = string
    action_tier      = string
    runbook          = string
  }))
  description = "Declarative map of Azure Monitor Metric Alerts keyed by alert slug"
  default = {
    web_high_cpu = {
      description      = "Web VM CPU utilization exceeded 80% over 5 minutes."
      target_key       = "web_vm"
      metric_namespace = "Microsoft.Compute/virtualMachines"
      metric_name      = "Percentage CPU"
      aggregation      = "Average"
      operator         = "GreaterThan"
      threshold        = 80
      severity         = 2
      frequency        = "PT1M"
      window_size      = "PT5M"
      action_tier      = "sev2"
      runbook          = "high-vm-cpu.md"
    }
    postgres_high_cpu = {
      description      = "PostgreSQL Flexible Server CPU utilization exceeded 80% over 5 minutes."
      target_key       = "postgres"
      metric_namespace = "Microsoft.DBforPostgreSQL/flexibleServers"
      metric_name      = "cpu_percent"
      aggregation      = "Average"
      operator         = "GreaterThan"
      threshold        = 80
      severity         = 2
      frequency        = "PT1M"
      window_size      = "PT5M"
      action_tier      = "sev2"
      runbook          = "postgres-slow-queries.md"
    }
    postgres_high_storage = {
      description      = "PostgreSQL Flexible Server storage utilization exceeded 80%."
      target_key       = "postgres"
      metric_namespace = "Microsoft.DBforPostgreSQL/flexibleServers"
      metric_name      = "storage_percent"
      aggregation      = "Average"
      operator         = "GreaterThan"
      threshold        = 80
      severity         = 2
      frequency        = "PT5M"
      window_size      = "PT15M"
      action_tier      = "sev2"
      runbook          = "postgres-slow-queries.md"
    }
  }
}

variable "scheduled_query_alerts" {
  type = map(object({
    description             = string
    query                   = string
    time_aggregation_method = string
    operator                = string
    threshold               = number
    metric_measure_column   = optional(string)
    evaluation_frequency    = string
    window_duration         = string
    severity                = number
    action_tier             = string
    runbook                 = string
  }))
  description = "Declarative map of Log Analytics KQL Scheduled Query v2 Alerts keyed by alert slug"
  default = {
    vm_heartbeat_missing = {
      description             = "No AMA Heartbeat received from Web VM in the last 5 minutes."
      query                   = "Heartbeat | summarize LastHeartbeat = max(TimeGenerated) by Computer | where LastHeartbeat < ago(5m)"
      time_aggregation_method = "Count"
      operator                = "GreaterThan"
      threshold               = 0
      evaluation_frequency    = "PT5M"
      window_duration         = "PT15M"
      severity                = 1
      action_tier             = "sev1"
      runbook                 = "web-availability-down.md"
    }
    nginx_5xx_spike = {
      description             = "Nginx emitted 3 or more HTTP 5xx responses within 5 minutes."
      query                   = "NginxAccess_CL | where Status >= 500"
      time_aggregation_method = "Count"
      operator                = "GreaterThanOrEqual"
      threshold               = 3
      evaluation_frequency    = "PT5M"
      window_duration         = "PT5M"
      severity                = 1
      action_tier             = "sev1"
      runbook                 = "nginx-5xx-spike.md"
    }
    postgres_slow_or_auth_errors = {
      description             = "PostgreSQL logged slow queries (>= 1000ms) or failed password authentication."
      query                   = "AzureDiagnostics | where ResourceProvider == \"MICROSOFT.DBFORPOSTGRESQL\" and Category == \"PostgreSQLLogs\" and (Message contains \"duration:\" or Message contains \"password authentication failed\")"
      time_aggregation_method = "Count"
      operator                = "GreaterThan"
      threshold               = 0
      evaluation_frequency    = "PT5M"
      window_duration         = "PT5M"
      severity                = 2
      action_tier             = "sev2"
      runbook                 = "postgres-slow-queries.md"
    }
  }
}

variable "activity_log_alerts" {
  type = map(object({
    description    = string
    operation_name = string
    action_tier    = string
    runbook        = string
  }))
  description = "Declarative map of RG-scoped Azure Activity Log Alerts keyed by alert slug"
  default = {
    nsg_rule_write = {
      description    = "Out-of-band NSG security rule change detected in obs-dev-rg."
      operation_name = "Microsoft.Network/networkSecurityGroups/securityRules/write"
      action_tier    = "sev2"
      runbook        = "nsg-clickops-drift.md"
    }
    vm_deallocate = {
      description    = "Web VM was deallocated via Azure control plane."
      operation_name = "Microsoft.Compute/virtualMachines/deallocate/action"
      action_tier    = "sev2"
      runbook        = "web-availability-down.md"
    }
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
