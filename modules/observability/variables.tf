variable "name_prefix" {
  type        = string
  description = "Prefix applied to observability resource names"
}

variable "name_suffix" {
  type        = string
  description = "Random lowercase suffix to avoid 14-day Log Analytics Workspace soft-delete naming collisions"
}

variable "location" {
  type        = string
  description = "Azure region for observability resources"
}

variable "rg_name" {
  type        = string
  description = "Name of the pre-created workload Resource Group"
}

variable "rg_id" {
  type        = string
  description = "ARM Resource ID of the workload Resource Group (for Activity Log Alerts and Budget scope)"
}

variable "tags" {
  type        = map(string)
  description = "Common tags applied across observability resources"
}

variable "web_vm_id" {
  type        = string
  description = "Resource ID of the Linux Web VM"
}

variable "web_public_ip" {
  type        = string
  description = "Public IPv4 address of the Web VM for synthetic /healthz probing"
}

variable "web_public_ip_id" {
  type        = string
  description = "Resource ID of the Web Public IP for Diagnostic Settings"
}

variable "db_server_id" {
  type        = string
  description = "Resource ID of the PostgreSQL Flexible Server"
}

variable "web_nsg_id" {
  type        = string
  description = "Resource ID of the web tier Network Security Group"
}

variable "db_nsg_id" {
  type        = string
  description = "Resource ID of the database tier Network Security Group"
}

variable "router_uami_id" {
  type        = string
  description = "ARM Resource ID of the pre-created uami-obs-router User-Assigned Managed Identity"

  validation {
    condition     = can(regex("^/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft\\.ManagedIdentity/userAssignedIdentities/[^/]+$", var.router_uami_id))
    error_message = "router_uami_id must be a valid Azure User-Assigned Managed Identity ARM resource ID with camelCase 'resourceGroups' (required by azurerm v4)."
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

variable "github_pat_secret_name" {
  type        = string
  description = "Name of the Key Vault secret holding the scoped GitHub Fine-Grained PAT"
  default     = "github-incident-pat"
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

variable "operator_alert_email" {
  type        = string
  description = "Operator email address for Action Group notifications and RG Budget alerts"
  sensitive   = true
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

  validation {
    condition     = length(var.availability_geo_locations) >= 1
    error_message = "At least one availability probe location must be configured."
  }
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
  default     = {}

  validation {
    condition = alltrue([
      for k, v in var.metric_alerts :
      v.severity >= 0 && v.severity <= 4 &&
      contains(["sev1", "sev2", "sev3"], v.action_tier) &&
      contains(["web_vm", "postgres"], v.target_key)
    ])
    error_message = "Each metric alert must use severity 0-4, action_tier in [sev1, sev2, sev3], and target_key in [web_vm, postgres]."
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
  default     = {}

  validation {
    condition = alltrue([
      for k, v in var.scheduled_query_alerts :
      v.severity >= 0 && v.severity <= 4 &&
      contains(["sev1", "sev2", "sev3"], v.action_tier)
    ])
    error_message = "Each scheduled query alert must use severity 0-4 and action_tier in [sev1, sev2, sev3]."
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
  default     = {}

  validation {
    condition = alltrue([
      for k, v in var.activity_log_alerts :
      contains(["sev1", "sev2", "sev3"], v.action_tier)
    ])
    error_message = "Each activity log alert must use action_tier in [sev1, sev2, sev3]."
  }
}
