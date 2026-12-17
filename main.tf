locals {
  name_prefix = "${var.project_name}-${var.environment}"
  common_tags = merge(var.tags, {
    environment  = var.environment
    deployed_via = "github-actions"
  })
}

# Read DB password ephemerally from Key Vault via OIDC/Entra ID so it never
# enters terraform.tfstate, plan files, or CI shell environment variables.
ephemeral "azurerm_key_vault_secret" "db_admin_password" {
  name         = var.db_admin_password_secret_name
  key_vault_id = var.key_vault_id
}

# Ensures globally unique naming for the PostgreSQL Flexible Server and Private DNS Zone
resource "random_string" "db_suffix" {
  length  = 6
  special = false
  upper   = false
}

module "network" {
  source = "./modules/network"

  name_prefix           = local.name_prefix
  location              = var.location
  vnet_address_space    = var.vnet_address_space
  public_subnet_prefix  = var.public_subnet_prefix
  private_subnet_prefix = var.private_subnet_prefix
  db_port               = 5432
  tags                  = local.common_tags
}

module "database" {
  source = "./modules/database"

  name_prefix            = local.name_prefix
  name_suffix            = random_string.db_suffix.result
  location               = var.location
  rg_name                = module.network.rg_name
  vnet_id                = module.network.vnet_id
  delegated_subnet_id    = module.network.private_subnet_id
  admin_username         = var.db_admin_username
  admin_password         = ephemeral.azurerm_key_vault_secret.db_admin_password.value
  admin_password_version = var.db_admin_password_version
  sku_name               = var.db_sku_name
  postgres_version       = var.db_version
  storage_mb             = var.db_storage_mb
  db_name                = var.db_name
  server_parameters      = var.db_server_parameters
  tags                   = local.common_tags
}

module "web" {
  source = "./modules/web"

  name_prefix    = local.name_prefix
  location       = var.location
  rg_name        = module.network.rg_name
  subnet_id      = module.network.public_subnet_id
  vm_size        = var.web_vm_size
  admin_username = var.admin_username
  ssh_public_key = var.ssh_public_key
  db_fqdn        = module.database.db_fqdn
  db_port        = 5432
  tags           = local.common_tags
}
