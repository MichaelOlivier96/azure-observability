output "log_analytics_workspace_id" {
  description = "Resource ID of the central Log Analytics Workspace"
  value       = azurerm_log_analytics_workspace.this.id
}

output "log_analytics_workspace_name" {
  description = "Name of the central Log Analytics Workspace"
  value       = azurerm_log_analytics_workspace.this.name
}

output "data_collection_endpoint_id" {
  description = "Resource ID of the Linux Data Collection Endpoint"
  value       = azurerm_monitor_data_collection_endpoint.this.id
}

output "data_collection_rule_id" {
  description = "Resource ID of the VM & Nginx Data Collection Rule"
  value       = azurerm_monitor_data_collection_rule.this.id
}

output "application_insights_name" {
  description = "Name of the Workspace-based Application Insights component"
  value       = azurerm_application_insights.this.name
}

output "standard_web_test_name" {
  description = "Name of the external /healthz Standard Availability Test"
  value       = azurerm_application_insights_standard_web_test.healthz.name
}

output "logic_app_name" {
  description = "Name of the Consumption Logic App incident router"
  value       = azurerm_logic_app_workflow.incident_router.name
}

output "workbook_name" {
  description = "Display name of the Azure Monitor Golden Signals Workbook"
  value       = azurerm_application_insights_workbook.this.display_name
}

output "action_group_names" {
  description = "Map of severity tier to Azure Monitor Action Group name"
  value       = { for tier, ag in azurerm_monitor_action_group.tiers : tier => ag.name }
}
