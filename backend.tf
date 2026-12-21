# Partial backend configuration: environment-specific storage account details are
# passed via `-backend-config` (`backend.local.hcl` locally or GitHub Secrets in
# CI/CD) so no bootstrap names are hardcoded in this public repository (ADR-004).
terraform {
  backend "azurerm" {
    key              = "azure-observability.tfstate"
    use_azuread_auth = true
  }
}
