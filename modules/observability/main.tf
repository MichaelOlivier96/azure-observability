locals {
  kv_uri_trimmed   = trimsuffix(var.key_vault_uri, "/")
  runbook_base_url = "https://github.com/${var.github_owner}/${var.github_repo}/blob/main/docs/runbooks"

  metric_target_ids = {
    web_vm   = var.web_vm_id
    postgres = var.db_server_id
  }

  diagnostic_targets = {
    postgres = {
      target_resource_id = var.db_server_id
      logs               = ["PostgreSQLLogs"]
      metrics            = ["AllMetrics"]
    }
    web_nsg = {
      target_resource_id = var.web_nsg_id
      logs               = ["NetworkSecurityGroupEvent", "NetworkSecurityGroupRuleCounter"]
      metrics            = []
    }
    db_nsg = {
      target_resource_id = var.db_nsg_id
      logs               = ["NetworkSecurityGroupEvent", "NetworkSecurityGroupRuleCounter"]
      metrics            = []
    }
    web_pip = {
      target_resource_id = var.web_public_ip_id
      logs               = []
      metrics            = ["AllMetrics"]
    }
  }

  action_group_tiers = {
    sev1 = {
      short_name        = "obs-sev1"
      include_logic_app = true
    }
    sev2 = {
      short_name        = "obs-sev2"
      include_logic_app = true
    }
    sev3 = {
      short_name        = "obs-sev3"
      include_logic_app = false
    }
  }
}

# -----------------------------------------------------------------------------
# 1. Central Log Analytics Workspace (5 GB/mo free tier + hard daily quota cap)
# -----------------------------------------------------------------------------

resource "azurerm_log_analytics_workspace" "this" {
  name                = "${var.name_prefix}-law-${var.name_suffix}"
  location            = var.location
  resource_group_name = var.rg_name
  sku                 = "PerGB2018"
  retention_in_days   = var.law_retention_days
  daily_quota_gb      = var.law_daily_quota_gb
  tags                = var.tags

  lifecycle {
    precondition {
      condition     = var.law_daily_quota_gb <= 1.0
      error_message = "Refusing to provision Log Analytics Workspace with daily_quota_gb > 1.0 GB/day in lab configuration."
    }
  }
}

# -----------------------------------------------------------------------------
# 2. Modern AMA Telemetry Pipeline (DCE + Custom Table _CL + AMA + DCR)
# -----------------------------------------------------------------------------

resource "azurerm_monitor_data_collection_endpoint" "this" {
  name                          = "${var.name_prefix}-dce"
  location                      = var.location
  resource_group_name           = var.rg_name
  kind                          = "Linux"
  public_network_access_enabled = true
  description                   = "Linux AMA ingestion endpoint for ${var.name_prefix}"
  tags                          = var.tags
}

resource "azurerm_log_analytics_workspace_table_custom_log" "nginx_access" {
  name                    = "NginxAccess_CL"
  workspace_id            = azurerm_log_analytics_workspace.this.id
  retention_in_days       = var.law_retention_days
  total_retention_in_days = var.law_retention_days

  column {
    name = "TimeGenerated"
    type = "dateTime"
  }
  column {
    name = "RemoteAddr"
    type = "string"
  }
  column {
    name = "Method"
    type = "string"
  }
  column {
    name = "Uri"
    type = "string"
  }
  column {
    name = "Status"
    type = "int"
  }
  column {
    name = "RequestTime"
    type = "real"
  }
  column {
    name = "BytesSent"
    type = "int"
  }
  column {
    name = "RawData"
    type = "string"
  }
}

resource "azurerm_virtual_machine_extension" "ama" {
  name                       = "AzureMonitorLinuxAgent"
  virtual_machine_id         = var.web_vm_id
  publisher                  = "Microsoft.Azure.Monitor"
  type                       = "AzureMonitorLinuxAgent"
  type_handler_version       = "1.33"
  auto_upgrade_minor_version = true
  automatic_upgrade_enabled  = true
  tags                       = var.tags
}

resource "azurerm_monitor_data_collection_rule" "this" {
  name                        = "${var.name_prefix}-vm-dcr"
  location                    = var.location
  resource_group_name         = var.rg_name
  kind                        = "Linux"
  data_collection_endpoint_id = azurerm_monitor_data_collection_endpoint.this.id
  description                 = "Collects VM Perf, Warning+ Syslog, and parsed Nginx JSON access logs"
  tags                        = var.tags

  # Azure rejects DCR creation if the custom target table does not yet exist
  depends_on = [azurerm_log_analytics_workspace_table_custom_log.nginx_access]

  destinations {
    log_analytics {
      name                  = "law-dest"
      workspace_resource_id = azurerm_log_analytics_workspace.this.id
    }
  }

  stream_declaration {
    stream_name = "Custom-Text-NginxAccess"

    column {
      name = "TimeGenerated"
      type = "datetime"
    }
    column {
      name = "RawData"
      type = "string"
    }
  }

  data_sources {
    performance_counter {
      name                          = "vm-perf-counters"
      streams                       = ["Microsoft-Perf"]
      sampling_frequency_in_seconds = 60
      counter_specifiers = [
        "Processor(*)\\% Processor Time",
        "Memory(*)\\Available MBytes Memory",
        "Memory(*)\\% Used Memory",
        "Logical Disk(*)\\% Used Space",
        "Network(*)\\Total Bytes Transmitted",
        "Network(*)\\Total Bytes Received",
      ]
    }

    syslog {
      name           = "vm-syslog-warnings"
      streams        = ["Microsoft-Syslog"]
      facility_names = ["auth", "authpriv", "daemon", "kern", "syslog"]
      log_levels     = ["Warning", "Error", "Critical", "Alert", "Emergency"]
    }

    log_file {
      name          = "nginx-json-access"
      format        = "text"
      streams       = ["Custom-Text-NginxAccess"]
      file_patterns = ["/var/log/nginx-json/access.log"]

      settings {
        text {
          record_start_timestamp_format = "ISO 8601"
        }
      }
    }
  }

  data_flow {
    streams      = ["Microsoft-Perf", "Microsoft-Syslog"]
    destinations = ["law-dest"]
  }

  data_flow {
    streams       = ["Custom-Text-NginxAccess"]
    destinations  = ["law-dest"]
    output_stream = "Custom-NginxAccess_CL"
    transform_kql = <<-KQL
      source
      | extend d = parse_json(RawData)
      | project
          TimeGenerated = iff(isnotnull(todatetime(d["time"])), todatetime(d["time"]), TimeGenerated),
          RemoteAddr    = tostring(d["remote_addr"]),
          Method        = tostring(d["method"]),
          Uri           = tostring(d["uri"]),
          Status        = toint(d["status"]),
          RequestTime   = todouble(d["request_time"]),
          BytesSent     = toint(d["bytes_sent"]),
          RawData       = tostring(RawData)
    KQL
  }
}

# DCE association (name omitted so Azure assigns configurationAccessEndpoint)
resource "azurerm_monitor_data_collection_rule_association" "vm_dce" {
  target_resource_id          = var.web_vm_id
  data_collection_endpoint_id = azurerm_monitor_data_collection_endpoint.this.id
  description                 = "Associates Linux Web VM with the Data Collection Endpoint"
}

resource "azurerm_monitor_data_collection_rule_association" "vm_dcr" {
  name                    = "${var.name_prefix}-vm-dcr-assoc"
  target_resource_id      = var.web_vm_id
  data_collection_rule_id = azurerm_monitor_data_collection_rule.this.id
  description             = "Associates Linux Web VM with the observability DCR"
}

# -----------------------------------------------------------------------------
# 3. Platform Diagnostic Settings (for_each + dynamic v4 blocks)
# -----------------------------------------------------------------------------

resource "azurerm_monitor_diagnostic_setting" "this" {
  for_each = local.diagnostic_targets

  name                       = "${var.name_prefix}-${each.key}-diag"
  target_resource_id         = each.value.target_resource_id
  log_analytics_workspace_id = azurerm_log_analytics_workspace.this.id

  dynamic "enabled_log" {
    for_each = each.value.logs
    content {
      category = enabled_log.value
    }
  }

  dynamic "enabled_metric" {
    for_each = each.value.metrics
    content {
      category = enabled_metric.value
    }
  }
}

# -----------------------------------------------------------------------------
# 4. Black-Box Synthetic Availability (Workspace App Insights + Web Test)
# -----------------------------------------------------------------------------

resource "azurerm_application_insights" "this" {
  name                = "${var.name_prefix}-appi"
  location            = var.location
  resource_group_name = var.rg_name
  workspace_id        = azurerm_log_analytics_workspace.this.id
  application_type    = "web"
  tags                = var.tags
}

resource "azurerm_application_insights_standard_web_test" "healthz" {
  name                    = "${var.name_prefix}-healthz-probe"
  location                = var.location
  resource_group_name     = var.rg_name
  application_insights_id = azurerm_application_insights.this.id
  frequency               = 300
  timeout                 = 30
  enabled                 = true
  retry_enabled           = true
  geo_locations           = var.availability_geo_locations
  description             = "External HTTP 200 availability probe against Nginx /healthz"
  tags                    = var.tags

  request {
    url = "http://${var.web_public_ip}/healthz"
  }

  validation_rules {
    expected_status_code = 200
  }
}

# -----------------------------------------------------------------------------
# 5. Serverless SRE Incident Router (Logic App + Action Groups + Suppression)
# -----------------------------------------------------------------------------

resource "azurerm_logic_app_workflow" "incident_router" {
  name                = "${var.name_prefix}-incident-router"
  location            = var.location
  resource_group_name = var.rg_name
  tags                = var.tags

  identity {
    type         = "UserAssigned"
    identity_ids = [var.router_uami_id]
  }
}

resource "azurerm_logic_app_trigger_http_request" "alert_webhook" {
  name         = "When_Azure_Monitor_Alert_Fires"
  logic_app_id = azurerm_logic_app_workflow.incident_router.id

  schema = jsonencode({
    type = "object"
    properties = {
      schemaId = { type = "string" }
      data = {
        type = "object"
        properties = {
          essentials = {
            type = "object"
            properties = {
              alertId          = { type = "string" }
              alertRule        = { type = "string" }
              severity         = { type = "string" }
              signalType       = { type = "string" }
              monitorCondition = { type = "string" }
              firedDateTime    = { type = "string" }
              description      = { type = "string" }
              alertTargetIDs   = { type = "array" }
            }
          }
        }
      }
    }
  })
}

resource "azurerm_logic_app_action_custom" "get_github_pat" {
  name         = "Get_GitHub_PAT_From_Key_Vault"
  logic_app_id = azurerm_logic_app_workflow.incident_router.id

  body = jsonencode({
    type     = "Http"
    runAfter = {}
    inputs = {
      method = "GET"
      uri    = "${local.kv_uri_trimmed}/secrets/${var.github_pat_secret_name}?api-version=7.4"
      authentication = {
        type     = "ManagedServiceIdentity"
        identity = var.router_uami_id
        audience = "https://vault.azure.net"
      }
    }
    runtimeConfiguration = {
      secureData = {
        properties = ["inputs", "outputs"]
      }
    }
  })
}

resource "azurerm_logic_app_action_custom" "create_github_issue" {
  name         = "Create_GitHub_Incident_Issue"
  logic_app_id = azurerm_logic_app_workflow.incident_router.id
  depends_on   = [azurerm_logic_app_action_custom.get_github_pat]

  body = jsonencode({
    type = "Http"
    runAfter = {
      Get_GitHub_PAT_From_Key_Vault = ["Succeeded"]
    }
    inputs = {
      method = "POST"
      uri    = "https://api.github.com/repos/${var.github_owner}/${var.github_repo}/issues"
      headers = {
        Accept               = "application/vnd.github+json"
        Authorization        = "Bearer @{body('Get_GitHub_PAT_From_Key_Vault')?['value']}"
        User-Agent           = "azure-observability-logicapp"
        X-GitHub-Api-Version = "2022-11-28"
      }
      body = {
        title = "[@{triggerBody()?['data']?['essentials']?['monitorCondition']}] [@{triggerBody()?['data']?['essentials']?['severity']}] @{triggerBody()?['data']?['essentials']?['alertRule']}"
        body  = "## Azure Monitor Incident\n\n- **Alert Rule:** @{triggerBody()?['data']?['essentials']?['alertRule']}\n- **Condition:** @{triggerBody()?['data']?['essentials']?['monitorCondition']}\n- **Severity:** @{triggerBody()?['data']?['essentials']?['severity']}\n- **Signal Type:** @{triggerBody()?['data']?['essentials']?['signalType']}\n- **Fired (UTC):** @{triggerBody()?['data']?['essentials']?['firedDateTime']}\n\n### Triage & Runbook\n@{triggerBody()?['data']?['essentials']?['description']}\n\n### Affected Targets\n```\n@{string(triggerBody()?['data']?['essentials']?['alertTargetIDs'])}\n```"
        labels = [
          "incident",
          "@{toLower(coalesce(triggerBody()?['data']?['essentials']?['severity'], 'sev2'))}"
        ]
      }
    }
    runtimeConfiguration = {
      secureData = {
        properties = ["inputs"]
      }
    }
  })
}

resource "azurerm_monitor_action_group" "tiers" {
  for_each = local.action_group_tiers

  name                = "${var.name_prefix}-ag-${each.key}"
  resource_group_name = var.rg_name
  short_name          = each.value.short_name
  tags                = var.tags

  email_receiver {
    name                    = "ops-email-${each.key}"
    email_address           = var.operator_alert_email
    use_common_alert_schema = true
  }

  dynamic "logic_app_receiver" {
    for_each = each.value.include_logic_app ? [1] : []
    content {
      name                    = "github-issue-router"
      resource_id             = azurerm_logic_app_workflow.incident_router.id
      callback_url            = azurerm_logic_app_trigger_http_request.alert_webhook.callback_url
      use_common_alert_schema = true
    }
  }
}

resource "azurerm_monitor_alert_processing_rule_suppression" "maintenance" {
  name                = "${var.name_prefix}-weekly-maintenance"
  resource_group_name = var.rg_name
  scopes              = [var.rg_id]
  description         = "Suppress Sev2/Sev3 notifications during Sunday 02:00-04:00 UTC maintenance while letting Sev1 page through"
  tags                = var.tags

  condition {
    severity {
      operator = "Equals"
      values   = ["Sev2", "Sev3"]
    }
  }

  schedule {
    effective_from = "2026-12-01T00:00:00"
    time_zone      = "UTC"

    recurrence {
      weekly {
        days_of_week = ["Sunday"]
        start_time   = "02:00:00"
        end_time     = "04:00:00"
      }
    }
  }
}

# -----------------------------------------------------------------------------
# 6. Multi-Signal Alert Suite (Availability, Metric, KQL Log, Activity Log)
# -----------------------------------------------------------------------------

resource "azurerm_monitor_metric_alert" "availability" {
  name                = "${var.name_prefix}-alert-web-availability"
  resource_group_name = var.rg_name
  description         = "External /healthz probe failed from >= 1 EMEA location. Runbook: ${local.runbook_base_url}/web-availability-down.md"
  severity            = 1
  frequency           = "PT1M"
  window_size         = "PT5M"
  auto_mitigate       = true
  tags                = var.tags

  # Web Test ID must appear before the App Insights component ID
  scopes = [
    azurerm_application_insights_standard_web_test.healthz.id,
    azurerm_application_insights.this.id,
  ]

  application_insights_web_test_location_availability_criteria {
    web_test_id           = azurerm_application_insights_standard_web_test.healthz.id
    component_id          = azurerm_application_insights.this.id
    failed_location_count = 1
  }

  action {
    action_group_id = azurerm_monitor_action_group.tiers["sev1"].id
  }
}

resource "azurerm_monitor_metric_alert" "resource" {
  for_each = var.metric_alerts

  name                = "${var.name_prefix}-alert-${replace(each.key, "_", "-")}"
  resource_group_name = var.rg_name
  scopes              = [local.metric_target_ids[each.value.target_key]]
  description         = "${each.value.description} Runbook: ${local.runbook_base_url}/${each.value.runbook}"
  severity            = each.value.severity
  frequency           = each.value.frequency
  window_size         = each.value.window_size
  auto_mitigate       = true
  tags                = var.tags

  criteria {
    metric_namespace = each.value.metric_namespace
    metric_name      = each.value.metric_name
    aggregation      = each.value.aggregation
    operator         = each.value.operator
    threshold        = each.value.threshold
  }

  action {
    action_group_id = azurerm_monitor_action_group.tiers[each.value.action_tier].id
  }
}

resource "azurerm_monitor_scheduled_query_rules_alert_v2" "this" {
  for_each = var.scheduled_query_alerts

  name                    = "${var.name_prefix}-kql-${replace(each.key, "_", "-")}"
  location                = var.location
  resource_group_name     = var.rg_name
  scopes                  = [azurerm_log_analytics_workspace.this.id]
  description             = "${each.value.description} Runbook: ${local.runbook_base_url}/${each.value.runbook}"
  severity                = each.value.severity
  enabled                 = true
  auto_mitigation_enabled = true
  evaluation_frequency    = each.value.evaluation_frequency
  window_duration         = each.value.window_duration
  skip_query_validation   = true
  tags                    = var.tags

  depends_on = [azurerm_log_analytics_workspace_table_custom_log.nginx_access]

  criteria {
    query                   = each.value.query
    time_aggregation_method = each.value.time_aggregation_method
    operator                = each.value.operator
    threshold               = each.value.threshold
    metric_measure_column   = each.value.metric_measure_column

    failing_periods {
      minimum_failing_periods_to_trigger_alert = 1
      number_of_evaluation_periods             = 1
    }
  }

  action {
    action_groups = [azurerm_monitor_action_group.tiers[each.value.action_tier].id]
  }
}

resource "azurerm_monitor_activity_log_alert" "this" {
  for_each = var.activity_log_alerts

  name                = "${var.name_prefix}-act-${replace(each.key, "_", "-")}"
  resource_group_name = var.rg_name
  location            = "global"
  scopes              = [var.rg_id]
  description         = "${each.value.description} Runbook: ${local.runbook_base_url}/${each.value.runbook}"
  enabled             = true
  tags                = var.tags

  criteria {
    category       = "Administrative"
    operation_name = each.value.operation_name
    status         = "Succeeded"
  }

  action {
    action_group_id = azurerm_monitor_action_group.tiers[each.value.action_tier].id
  }
}

# -----------------------------------------------------------------------------
# 7. Azure Monitor Workbook ($0/mo) & RG Consumption Budget Guardrail
# -----------------------------------------------------------------------------

resource "random_uuid" "workbook" {}

resource "azurerm_application_insights_workbook" "this" {
  name                = random_uuid.workbook.result
  resource_group_name = var.rg_name
  location            = var.location
  display_name        = "${var.name_prefix}-golden-signals-workbook"
  source_id           = lower(azurerm_log_analytics_workspace.this.id)
  tags                = var.tags

  data_json = templatefile("${path.module}/workbook.json.tftpl", {
    workspace_id = azurerm_log_analytics_workspace.this.id
    name_prefix  = var.name_prefix
  })
}

resource "azurerm_consumption_budget_resource_group" "this" {
  name              = "${var.name_prefix}-monthly-budget"
  resource_group_id = var.rg_id
  amount            = var.budget_amount_usd
  time_grain        = "Monthly"

  time_period {
    start_date = var.budget_start_date
  }

  notification {
    enabled        = true
    threshold      = 50
    operator       = "GreaterThan"
    threshold_type = "Actual"
    contact_emails = [var.operator_alert_email]
  }

  notification {
    enabled        = true
    threshold      = 80
    operator       = "GreaterThan"
    threshold_type = "Actual"
    contact_emails = [var.operator_alert_email]
  }

  notification {
    enabled        = true
    threshold      = 100
    operator       = "GreaterThan"
    threshold_type = "Forecasted"
    contact_emails = [var.operator_alert_email]
  }

  lifecycle {
    ignore_changes = [time_period]
  }
}
