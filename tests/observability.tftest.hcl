# Offline unit tests using mock providers ($0.00 Azure cost, zero credentials).
# Terraform's mock_provider framework does not yet support `ephemeral` resource blocks
# (`ephemeral.azurerm_key_vault_secret.db_admin_password` in root main.tf), so these
# unit tests target all four child modules directly while PR `terraform plan` exercises
# the root ephemeral lookup and `check "web_healthz"`.

mock_provider "azurerm" {}

mock_provider "random" {}

run "observability_module_guardrails_and_routing" {
  command = plan

  module {
    source = "./modules/observability"
  }

  variables {
    name_prefix          = "obs-dev"
    name_suffix          = "test01"
    location             = "southafricanorth"
    rg_name              = "obs-dev-rg"
    rg_id                = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/obs-dev-rg"
    web_vm_id            = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/obs-dev-rg/providers/Microsoft.Compute/virtualMachines/obs-dev-web-vm"
    web_public_ip        = "203.0.113.10"
    web_public_ip_id     = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/obs-dev-rg/providers/Microsoft.Network/publicIPAddresses/obs-dev-web-pip"
    db_server_id         = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/obs-dev-rg/providers/Microsoft.DBforPostgreSQL/flexibleServers/obs-dev-psql-test01"
    web_nsg_id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/obs-dev-rg/providers/Microsoft.Network/networkSecurityGroups/obs-dev-web-nsg"
    db_nsg_id            = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/obs-dev-rg/providers/Microsoft.Network/networkSecurityGroups/obs-dev-db-nsg"
    router_uami_id       = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/obs-bootstrap-rg/providers/Microsoft.ManagedIdentity/userAssignedIdentities/uami-obs-router"
    key_vault_uri        = "https://kv-obs-test01.vault.azure.net/"
    operator_alert_email = "ops-alerts@example.com"
    tags = {
      managed_by  = "terraform"
      project     = "azure-observability"
      environment = "dev"
    }

    metric_alerts = {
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
    }

    scheduled_query_alerts = {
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
    }

    activity_log_alerts = {
      nsg_rule_write = {
        description    = "Out-of-band NSG security rule change detected in obs-dev-rg."
        operation_name = "Microsoft.Network/networkSecurityGroups/securityRules/write"
        action_tier    = "sev2"
        runbook        = "nsg-clickops-drift.md"
      }
    }
  }

  assert {
    condition     = azurerm_log_analytics_workspace.this.daily_quota_gb == 0.5
    error_message = "Log Analytics Workspace must enforce the 0.5 GB/day ingestion cap."
  }

  assert {
    condition     = azurerm_log_analytics_workspace.this.retention_in_days == 30
    error_message = "Log Analytics Workspace retention must be 30 days."
  }

  assert {
    condition     = azurerm_consumption_budget_resource_group.this.amount == 15
    error_message = "RG consumption budget must be capped at $15 USD/month."
  }

  assert {
    condition     = length(azurerm_monitor_diagnostic_setting.this) == 4
    error_message = "Diagnostic settings must target all 4 platform resources (postgres, web_nsg, db_nsg, web_pip)."
  }

  assert {
    condition     = length(azurerm_monitor_action_group.tiers["sev1"].logic_app_receiver) == 1
    error_message = "Sev1 Action Group must attach the Logic App GitHub incident router."
  }

  assert {
    condition     = length(azurerm_monitor_action_group.tiers["sev2"].logic_app_receiver) == 1
    error_message = "Sev2 Action Group must attach the Logic App GitHub incident router."
  }

  assert {
    condition     = length(azurerm_monitor_action_group.tiers["sev3"].logic_app_receiver) == 0
    error_message = "Sev3 Action Group must omit the Logic App receiver to prevent low-priority issue noise."
  }

  assert {
    condition     = azurerm_logic_app_workflow.incident_router.identity[0].type == "UserAssigned"
    error_message = "Logic App workflow must use UserAssigned managed identity."
  }

  assert {
    condition     = contains(azurerm_logic_app_workflow.incident_router.identity[0].identity_ids, var.router_uami_id)
    error_message = "Logic App workflow must bind only the dedicated router_uami_id identity."
  }

  assert {
    condition     = azurerm_monitor_scheduled_query_rules_alert_v2.this["nginx_5xx_spike"].severity == 1
    error_message = "nginx_5xx_spike alert must be configured as Sev1."
  }

  assert {
    condition     = azurerm_monitor_metric_alert.resource["web_high_cpu"].severity == 2
    error_message = "web_high_cpu alert must be configured as Sev2."
  }

  assert {
    condition     = azurerm_application_insights_standard_web_test.healthz.request[0].url == "http://203.0.113.10/healthz"
    error_message = "Standard Availability Test must probe the Web VM /healthz endpoint."
  }
}

run "network_module_enforces_zero_ssh_and_db_isolation" {
  command = plan

  module {
    source = "./modules/network"
  }

  variables {
    name_prefix           = "obs-dev"
    location              = "southafricanorth"
    vnet_address_space    = ["10.10.0.0/16"]
    public_subnet_prefix  = ["10.10.1.0/24"]
    private_subnet_prefix = ["10.10.2.0/24"]
    db_port               = 5432
    tags = {
      managed_by  = "terraform"
      project     = "azure-observability"
      environment = "dev"
    }
  }

  assert {
    condition     = !contains([for r in azurerm_network_security_group.web.security_rule : r.destination_port_range], "22")
    error_message = "Web NSG must keep public SSH port 22 closed."
  }

  assert {
    condition     = azurerm_subnet.private.default_outbound_access_enabled == false
    error_message = "Private delegated database subnet must disable default outbound internet access."
  }

  assert {
    condition     = contains([for r in azurerm_network_security_group.db.security_rule : r.name], "Deny-All-Other-Inbound")
    error_message = "DB NSG must explicitly deny all other inbound traffic."
  }
}

run "web_module_uses_system_assigned_identity" {
  command = plan

  module {
    source = "./modules/web"
  }

  variables {
    name_prefix    = "obs-dev"
    location       = "southafricanorth"
    rg_name        = "obs-dev-rg"
    subnet_id      = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/obs-dev-rg/providers/Microsoft.Network/virtualNetworks/obs-dev-vnet/subnets/public-subnet"
    vm_size        = "Standard_B2as_v2"
    admin_username = "azureadmin"
    ssh_public_key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEB test@example.com"
    db_fqdn        = "obs-dev-psql-test01.private.postgres.database.azure.com"
    db_port        = 5432
    tags = {
      managed_by  = "terraform"
      project     = "azure-observability"
      environment = "dev"
    }
  }

  assert {
    condition     = azurerm_linux_virtual_machine.web.identity[0].type == "SystemAssigned"
    error_message = "Web VM must enable SystemAssigned identity for AMA token acquisition."
  }

  assert {
    condition     = azurerm_linux_virtual_machine.web.disable_password_authentication == true
    error_message = "Web VM must disable password authentication."
  }
}

run "database_module_enforces_private_access_and_logging" {
  command = plan

  module {
    source = "./modules/database"
  }

  variables {
    name_prefix            = "obs-dev"
    name_suffix            = "test01"
    location               = "southafricanorth"
    rg_name                = "obs-dev-rg"
    vnet_id                = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/obs-dev-rg/providers/Microsoft.Network/virtualNetworks/obs-dev-vnet"
    delegated_subnet_id    = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/obs-dev-rg/providers/Microsoft.Network/virtualNetworks/obs-dev-vnet/subnets/private-subnet"
    admin_username         = "psqladmin"
    admin_password         = "NotARealTestPassword123!"
    admin_password_version = 1
    sku_name               = "GP_Standard_D2s_v3"
    postgres_version       = "16"
    storage_mb             = 32768
    db_name                = "appdb"
    server_parameters = {
      log_checkpoints              = "on"
      log_connections              = "on"
      log_disconnections           = "on"
      "connection_throttle.enable" = "on"
      log_min_duration_statement   = "1000"
    }
    tags = {
      managed_by  = "terraform"
      project     = "azure-observability"
      environment = "dev"
    }
  }

  assert {
    condition     = azurerm_postgresql_flexible_server.this.public_network_access_enabled == false
    error_message = "PostgreSQL Flexible Server must enforce private-only network access."
  }

  assert {
    condition     = length(azurerm_postgresql_flexible_server_configuration.this) == 5
    error_message = "Database module must configure all 5 logging and throttling server parameters."
  }
}

run "reject_excessive_law_daily_quota" {
  command = plan

  module {
    source = "./modules/observability"
  }

  variables {
    name_prefix          = "obs-dev"
    name_suffix          = "test01"
    location             = "southafricanorth"
    rg_name              = "obs-dev-rg"
    rg_id                = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/obs-dev-rg"
    web_vm_id            = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/obs-dev-rg/providers/Microsoft.Compute/virtualMachines/obs-dev-web-vm"
    web_public_ip        = "203.0.113.10"
    web_public_ip_id     = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/obs-dev-rg/providers/Microsoft.Network/publicIPAddresses/obs-dev-web-pip"
    db_server_id         = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/obs-dev-rg/providers/Microsoft.DBforPostgreSQL/flexibleServers/obs-dev-psql-test01"
    web_nsg_id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/obs-dev-rg/providers/Microsoft.Network/networkSecurityGroups/obs-dev-web-nsg"
    db_nsg_id            = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/obs-dev-rg/providers/Microsoft.Network/networkSecurityGroups/obs-dev-db-nsg"
    router_uami_id       = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/obs-bootstrap-rg/providers/Microsoft.ManagedIdentity/userAssignedIdentities/uami-obs-router"
    key_vault_uri        = "https://kv-obs-test01.vault.azure.net/"
    operator_alert_email = "ops-alerts@example.com"
    law_daily_quota_gb   = 5.0
    tags = {
      managed_by = "terraform"
    }
  }

  expect_failures = [
    var.law_daily_quota_gb,
  ]
}

run "reject_out_of_range_law_retention" {
  command = plan

  module {
    source = "./modules/observability"
  }

  variables {
    name_prefix          = "obs-dev"
    name_suffix          = "test01"
    location             = "southafricanorth"
    rg_name              = "obs-dev-rg"
    rg_id                = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/obs-dev-rg"
    web_vm_id            = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/obs-dev-rg/providers/Microsoft.Compute/virtualMachines/obs-dev-web-vm"
    web_public_ip        = "203.0.113.10"
    web_public_ip_id     = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/obs-dev-rg/providers/Microsoft.Network/publicIPAddresses/obs-dev-web-pip"
    db_server_id         = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/obs-dev-rg/providers/Microsoft.DBforPostgreSQL/flexibleServers/obs-dev-psql-test01"
    web_nsg_id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/obs-dev-rg/providers/Microsoft.Network/networkSecurityGroups/obs-dev-web-nsg"
    db_nsg_id            = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/obs-dev-rg/providers/Microsoft.Network/networkSecurityGroups/obs-dev-db-nsg"
    router_uami_id       = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/obs-bootstrap-rg/providers/Microsoft.ManagedIdentity/userAssignedIdentities/uami-obs-router"
    key_vault_uri        = "https://kv-obs-test01.vault.azure.net/"
    operator_alert_email = "ops-alerts@example.com"
    law_retention_days   = 15
    tags = {
      managed_by = "terraform"
    }
  }

  expect_failures = [
    var.law_retention_days,
  ]
}

run "reject_invalid_key_vault_uri" {
  command = plan

  module {
    source = "./modules/observability"
  }

  variables {
    name_prefix          = "obs-dev"
    name_suffix          = "test01"
    location             = "southafricanorth"
    rg_name              = "obs-dev-rg"
    rg_id                = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/obs-dev-rg"
    web_vm_id            = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/obs-dev-rg/providers/Microsoft.Compute/virtualMachines/obs-dev-web-vm"
    web_public_ip        = "203.0.113.10"
    web_public_ip_id     = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/obs-dev-rg/providers/Microsoft.Network/publicIPAddresses/obs-dev-web-pip"
    db_server_id         = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/obs-dev-rg/providers/Microsoft.DBforPostgreSQL/flexibleServers/obs-dev-psql-test01"
    web_nsg_id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/obs-dev-rg/providers/Microsoft.Network/networkSecurityGroups/obs-dev-web-nsg"
    db_nsg_id            = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/obs-dev-rg/providers/Microsoft.Network/networkSecurityGroups/obs-dev-db-nsg"
    router_uami_id       = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/obs-bootstrap-rg/providers/Microsoft.ManagedIdentity/userAssignedIdentities/uami-obs-router"
    key_vault_uri        = "http://insecure-vault.example.com/"
    operator_alert_email = "ops-alerts@example.com"
    tags = {
      managed_by = "terraform"
    }
  }

  expect_failures = [
    var.key_vault_uri,
  ]
}

run "reject_invalid_router_uami_id" {
  command = plan

  module {
    source = "./modules/observability"
  }

  variables {
    name_prefix          = "obs-dev"
    name_suffix          = "test01"
    location             = "southafricanorth"
    rg_name              = "obs-dev-rg"
    rg_id                = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/obs-dev-rg"
    web_vm_id            = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/obs-dev-rg/providers/Microsoft.Compute/virtualMachines/obs-dev-web-vm"
    web_public_ip        = "203.0.113.10"
    web_public_ip_id     = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/obs-dev-rg/providers/Microsoft.Network/publicIPAddresses/obs-dev-web-pip"
    db_server_id         = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/obs-dev-rg/providers/Microsoft.DBforPostgreSQL/flexibleServers/obs-dev-psql-test01"
    web_nsg_id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/obs-dev-rg/providers/Microsoft.Network/networkSecurityGroups/obs-dev-web-nsg"
    db_nsg_id            = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/obs-dev-rg/providers/Microsoft.Network/networkSecurityGroups/obs-dev-db-nsg"
    router_uami_id       = "not-an-arm-resource-id"
    key_vault_uri        = "https://kv-obs-test01.vault.azure.net/"
    operator_alert_email = "ops-alerts@example.com"
    tags = {
      managed_by = "terraform"
    }
  }

  expect_failures = [
    var.router_uami_id,
  ]
}

run "reject_invalid_metric_alert_severity" {
  command = plan

  module {
    source = "./modules/observability"
  }

  variables {
    name_prefix          = "obs-dev"
    name_suffix          = "test01"
    location             = "southafricanorth"
    rg_name              = "obs-dev-rg"
    rg_id                = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/obs-dev-rg"
    web_vm_id            = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/obs-dev-rg/providers/Microsoft.Compute/virtualMachines/obs-dev-web-vm"
    web_public_ip        = "203.0.113.10"
    web_public_ip_id     = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/obs-dev-rg/providers/Microsoft.Network/publicIPAddresses/obs-dev-web-pip"
    db_server_id         = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/obs-dev-rg/providers/Microsoft.DBforPostgreSQL/flexibleServers/obs-dev-psql-test01"
    web_nsg_id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/obs-dev-rg/providers/Microsoft.Network/networkSecurityGroups/obs-dev-web-nsg"
    db_nsg_id            = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/obs-dev-rg/providers/Microsoft.Network/networkSecurityGroups/obs-dev-db-nsg"
    router_uami_id       = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/obs-bootstrap-rg/providers/Microsoft.ManagedIdentity/userAssignedIdentities/uami-obs-router"
    key_vault_uri        = "https://kv-obs-test01.vault.azure.net/"
    operator_alert_email = "ops-alerts@example.com"
    tags = {
      managed_by  = "terraform"
      project     = "azure-observability"
      environment = "dev"
    }

    metric_alerts = {
      bad_alert = {
        description      = "Invalid alert severity test."
        target_key       = "web_vm"
        metric_namespace = "Microsoft.Compute/virtualMachines"
        metric_name      = "Percentage CPU"
        aggregation      = "Average"
        operator         = "GreaterThan"
        threshold        = 80
        severity         = 9
        frequency        = "PT1M"
        window_size      = "PT5M"
        action_tier      = "sev9"
        runbook          = "high-vm-cpu.md"
      }
    }
  }

  expect_failures = [
    var.metric_alerts,
  ]
}
