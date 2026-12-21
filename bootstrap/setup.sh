#!/usr/bin/env bash
set -euo pipefail

# Idempotent Day-0 Azure bootstrap for MichaelOlivier96/azure-observability.
# Provisions:
#   1. Bootstrap Resource Group (Storage Account for tfstate, RBAC Key Vault, Plan/Apply/Router UAMIs)
#   2. Pre-created Workload Resource Group (so CI/CD UAMIs stay scoped to RG-level RBAC)
#   3. Key Vault secrets (db-admin-password + github-incident-pat) seeded before secret-scoped RBAC
#   4. OIDC Federated Identity Credentials (plan/apply only) & 3-identity least-privilege RBAC

LOCATION="${LOCATION:-southafricanorth}"
BOOTSTRAP_RG="${BOOTSTRAP_RG:-obs-bootstrap-rg}"
WORKLOAD_RG="${WORKLOAD_RG:-obs-dev-rg}"
GITHUB_OWNER="${GITHUB_OWNER:-MichaelOlivier96}"
GITHUB_REPO="${GITHUB_REPO:-azure-observability}"
GITHUB_ENV="${GITHUB_ENV:-production}"
OIDC_SUB_PREFIX="${OIDC_SUB_PREFIX:-}"
STATE_CONTAINER="${STATE_CONTAINER:-tfstate}"
DB_SECRET_NAME="${DB_SECRET_NAME:-db-admin-password}"
GITHUB_PAT_SECRET_NAME="${GITHUB_PAT_SECRET_NAME:-github-incident-pat}"

PLAN_IDENTITY_NAME="${PLAN_IDENTITY_NAME:-uami-obs-plan}"
APPLY_IDENTITY_NAME="${APPLY_IDENTITY_NAME:-uami-obs-apply}"
ROUTER_IDENTITY_NAME="${ROUTER_IDENTITY_NAME:-uami-obs-router}"
CALLBACK_READER_ROLE_NAME="${CALLBACK_READER_ROLE_NAME:-Obs Logic App Callback Reader}"

log() {
  printf '[bootstrap] %s\n' "$*" >&2
}

retry_cmd() {
  local max_attempts=12
  local sleep_seconds=5
  local attempt=1
  until "$@"; do
    if (( attempt >= max_attempts )); then
      printf '[bootstrap] ERROR: Command failed after %d attempts: %s\n' "$max_attempts" "$*" >&2
      return 1
    fi
    log "Waiting ${sleep_seconds}s for Azure RBAC propagation (attempt ${attempt}/${max_attempts})..."
    sleep "$sleep_seconds"
    ((attempt++))
  done
}

ensure_role_assignment() {
  local principal_id="$1"
  local principal_type="$2"
  local role="$3"
  local scope="$4"

  local existing
  existing=$(az role assignment list \
    --assignee "$principal_id" \
    --scope "$scope" \
    --role "$role" \
    --query "length(@)" -o tsv)

  if [[ "$existing" == "0" ]]; then
    log "Assigning role '${role}' at scope '${scope}'"
    az role assignment create \
      --assignee-object-id "$principal_id" \
      --assignee-principal-type "$principal_type" \
      --role "$role" \
      --scope "$scope" >/dev/null
  else
    log "Role '${role}' already assigned at scope '${scope}'"
  fi
}

ensure_federated_cred() {
  local identity_name="$1"
  local cred_name="$2"
  local subject="$3"

  local existing_subject
  existing_subject=$(az identity federated-credential show \
    --name "$cred_name" \
    --identity-name "$identity_name" \
    --resource-group "$BOOTSTRAP_RG" \
    --query subject -o tsv 2>/dev/null || true)

  if [[ -z "$existing_subject" ]]; then
    log "Creating federated credential '${cred_name}' on '${identity_name}' (sub: ${subject})"
    az identity federated-credential create \
      --name "$cred_name" \
      --identity-name "$identity_name" \
      --resource-group "$BOOTSTRAP_RG" \
      --issuer "https://token.actions.githubusercontent.com" \
      --subject "$subject" \
      --audiences "api://AzureADTokenExchange" >/dev/null
  elif [[ "$existing_subject" != "$subject" ]]; then
    log "Updating federated credential '${cred_name}' on '${identity_name}' (sub: ${subject})"
    az identity federated-credential update \
      --name "$cred_name" \
      --identity-name "$identity_name" \
      --resource-group "$BOOTSTRAP_RG" \
      --issuer "https://token.actions.githubusercontent.com" \
      --subject "$subject" \
      --audiences "api://AzureADTokenExchange" >/dev/null
  else
    log "Federated credential '${cred_name}' already matches on '${identity_name}' (sub: ${subject})"
  fi
}

ensure_callback_reader_role() {
  local role_def_json
  read -r -d '' role_def_json <<EOF || true
{
  "Name": "${CALLBACK_READER_ROLE_NAME}",
  "IsCustom": true,
  "Description": "Read-only permission to call listCallbackUrl on Logic App triggers during Terraform plan state refresh in ${WORKLOAD_RG}.",
  "Actions": [
    "Microsoft.Logic/workflows/triggers/listCallbackUrl/action"
  ],
  "NotActions": [],
  "DataActions": [],
  "NotDataActions": [],
  "AssignableScopes": [
    "${WORKLOAD_RG_ID}"
  ]
}
EOF

  local existing_count
  existing_count=$(az role definition list \
    --custom-role-only true \
    --name "$CALLBACK_READER_ROLE_NAME" \
    --query "length(@)" -o tsv)

  if [[ "$existing_count" == "0" ]]; then
    log "Creating custom RBAC role '${CALLBACK_READER_ROLE_NAME}' scoped to '${WORKLOAD_RG}'"
    az role definition create --role-definition "$role_def_json" >/dev/null
  else
    local scope_present
    scope_present=$(az role definition list \
      --custom-role-only true \
      --name "$CALLBACK_READER_ROLE_NAME" \
      --query "[0].assignableScopes[?@=='${WORKLOAD_RG_ID}'] | length(@)" -o tsv)
    if [[ "$scope_present" == "0" ]]; then
      log "Updating custom RBAC role '${CALLBACK_READER_ROLE_NAME}' assignable scope to '${WORKLOAD_RG}'"
      az role definition update --role-definition "$role_def_json" >/dev/null
    else
      log "Custom RBAC role '${CALLBACK_READER_ROLE_NAME}' already exists for '${WORKLOAD_RG}'"
    fi
  fi
}

command -v az >/dev/null 2>&1 || { echo "Azure CLI (az) is required." >&2; exit 1; }
command -v openssl >/dev/null 2>&1 || { echo "openssl is required." >&2; exit 1; }

SUBSCRIPTION_ID=$(az account show --query id -o tsv)
TENANT_ID=$(az account show --query tenantId -o tsv)
SIGNED_IN_USER_OBJECT_ID=$(az ad signed-in-user show --query id -o tsv)

log "Using subscription: ${SUBSCRIPTION_ID} (tenant: ${TENANT_ID})"

# 1. Resource Groups (Bootstrap + Pre-Created Workload RG)
for rg in "$BOOTSTRAP_RG" "$WORKLOAD_RG"; do
  if az group show -n "$rg" >/dev/null 2>&1; then
    log "Resource Group '${rg}' already exists"
  else
    log "Creating Resource Group '${rg}' in ${LOCATION}"
    az group create \
      --name "$rg" \
      --location "$LOCATION" \
      --tags managed_by=bootstrap project="$GITHUB_REPO" >/dev/null
  fi
done

WORKLOAD_RG_ID=$(az group show -n "$WORKLOAD_RG" --query id -o tsv)

# 2. Unique suffix (reuses existing stobs* storage account suffix if re-run)
if [[ -z "${SUFFIX:-}" ]]; then
  EXISTING_SA=$(az storage account list \
    -g "$BOOTSTRAP_RG" \
    --query "[?starts_with(name, 'stobs')].name | [0]" -o tsv)
  if [[ -n "$EXISTING_SA" ]]; then
    SUFFIX="${EXISTING_SA#stobs}"
    log "Reusing existing bootstrap suffix '${SUFFIX}' from storage account '${EXISTING_SA}'"
  else
    SUFFIX=$(openssl rand -hex 3)
    log "Generated unique bootstrap suffix: ${SUFFIX}"
  fi
fi

SA_NAME="stobs${SUFFIX}"
KV_NAME="kv-obs-${SUFFIX}"

# 3. Hardened Storage Account for Terraform Remote State
if az storage account show -g "$BOOTSTRAP_RG" -n "$SA_NAME" >/dev/null 2>&1; then
  log "Storage Account '${SA_NAME}' already exists"
else
  log "Creating Storage Account '${SA_NAME}' (Entra-only auth, TLS 1.2, no public blob access)"
  az storage account create \
    --name "$SA_NAME" \
    --resource-group "$BOOTSTRAP_RG" \
    --location "$LOCATION" \
    --sku Standard_LRS \
    --kind StorageV2 \
    --min-tls-version TLS1_2 \
    --https-only true \
    --allow-blob-public-access false \
    --allow-shared-key-access false \
    --tags managed_by=bootstrap project="$GITHUB_REPO" >/dev/null
fi

log "Enabling blob versioning and 7-day soft delete on '${SA_NAME}'"
az storage account blob-service-properties update \
  --account-name "$SA_NAME" \
  --resource-group "$BOOTSTRAP_RG" \
  --enable-versioning true \
  --enable-delete-retention true \
  --delete-retention-days 7 \
  --enable-container-delete-retention true \
  --container-delete-retention-days 7 >/dev/null

SA_ID=$(az storage account show -g "$BOOTSTRAP_RG" -n "$SA_NAME" --query id -o tsv)
ensure_role_assignment "$SIGNED_IN_USER_OBJECT_ID" "User" "Storage Blob Data Contributor" "$SA_ID"

CONTAINER_CREATED=$(retry_cmd az storage container create \
  --name "$STATE_CONTAINER" \
  --account-name "$SA_NAME" \
  --auth-mode login \
  --query created -o tsv)

if [[ "$CONTAINER_CREATED" == "true" ]]; then
  log "Created blob container '${STATE_CONTAINER}' using Entra ID auth"
else
  log "Blob container '${STATE_CONTAINER}' already exists"
fi

CONTAINER_SCOPE="${SA_ID}/blobServices/default/containers/${STATE_CONTAINER}"

# 4. RBAC-Enabled Azure Key Vault (secrets seeded BEFORE secret-scoped RBAC role assignments)
if az keyvault show -g "$BOOTSTRAP_RG" -n "$KV_NAME" >/dev/null 2>&1; then
  log "Key Vault '${KV_NAME}' already exists"
else
  log "Creating RBAC Key Vault '${KV_NAME}' (Standard SKU, 7-day soft-delete retention)"
  az keyvault create \
    --name "$KV_NAME" \
    --resource-group "$BOOTSTRAP_RG" \
    --location "$LOCATION" \
    --sku standard \
    --enable-rbac-authorization true \
    --retention-days 7 \
    --tags managed_by=bootstrap project="$GITHUB_REPO" >/dev/null
fi

KV_ID=$(az keyvault show -g "$BOOTSTRAP_RG" -n "$KV_NAME" --query id -o tsv)
KV_URI=$(az keyvault show -g "$BOOTSTRAP_RG" -n "$KV_NAME" --query properties.vaultUri -o tsv)
ensure_role_assignment "$SIGNED_IN_USER_OBJECT_ID" "User" "Key Vault Reader" "$KV_ID"
ensure_role_assignment "$SIGNED_IN_USER_OBJECT_ID" "User" "Key Vault Secrets Officer" "$KV_ID"

EXISTING_DB_SECRET_COUNT=$(retry_cmd az keyvault secret list \
  --vault-name "$KV_NAME" \
  --query "[?name=='${DB_SECRET_NAME}'] | length(@)" -o tsv)

if [[ -n "${DB_ADMIN_PASSWORD:-}" ]]; then
  log "Seeding Key Vault secret '${DB_SECRET_NAME}' from DB_ADMIN_PASSWORD environment variable"
  retry_cmd az keyvault secret set \
    --vault-name "$KV_NAME" \
    --name "$DB_SECRET_NAME" \
    --value "$DB_ADMIN_PASSWORD" >/dev/null
  unset DB_ADMIN_PASSWORD
elif [[ "$EXISTING_DB_SECRET_COUNT" != "0" ]]; then
  log "Key Vault secret '${DB_SECRET_NAME}' already exists (skipping)"
else
  read -r -s -p "Enter PostgreSQL admin password for Key Vault '${KV_NAME}' (leave blank to auto-generate): " INPUT_DB_PASSWORD
  echo
  if [[ -z "$INPUT_DB_PASSWORD" ]]; then
    INPUT_DB_PASSWORD="Pgsql!$(openssl rand -hex 10)9A"
    log "Auto-generated a strong random PostgreSQL admin password (stored only in Key Vault)"
  fi
  retry_cmd az keyvault secret set \
    --vault-name "$KV_NAME" \
    --name "$DB_SECRET_NAME" \
    --value "$INPUT_DB_PASSWORD" >/dev/null
  unset INPUT_DB_PASSWORD
fi

EXISTING_PAT_SECRET_COUNT=$(retry_cmd az keyvault secret list \
  --vault-name "$KV_NAME" \
  --query "[?name=='${GITHUB_PAT_SECRET_NAME}'] | length(@)" -o tsv)

if [[ -n "${GITHUB_INCIDENT_PAT:-}" ]]; then
  log "Seeding Key Vault secret '${GITHUB_PAT_SECRET_NAME}' from GITHUB_INCIDENT_PAT environment variable"
  retry_cmd az keyvault secret set \
    --vault-name "$KV_NAME" \
    --name "$GITHUB_PAT_SECRET_NAME" \
    --value "$GITHUB_INCIDENT_PAT" >/dev/null
  unset GITHUB_INCIDENT_PAT
elif [[ "$EXISTING_PAT_SECRET_COUNT" != "0" ]]; then
  log "Key Vault secret '${GITHUB_PAT_SECRET_NAME}' already exists (skipping)"
else
  read -r -s -p "Enter GitHub Fine-Grained PAT (Issues: Read & write on ${GITHUB_OWNER}/${GITHUB_REPO}) for '${KV_NAME}': " INPUT_GITHUB_PAT
  echo
  if [[ -z "$INPUT_GITHUB_PAT" ]]; then
    log "ERROR: A GitHub Fine-Grained PAT scoped strictly to 'Issues: Read and write' on ${GITHUB_OWNER}/${GITHUB_REPO} is required (or pass GITHUB_INCIDENT_PAT=...)."
    exit 1
  fi
  retry_cmd az keyvault secret set \
    --vault-name "$KV_NAME" \
    --name "$GITHUB_PAT_SECRET_NAME" \
    --value "$INPUT_GITHUB_PAT" >/dev/null
  unset INPUT_GITHUB_PAT
fi

# 5. Three User-Assigned Managed Identities (Plan, Apply, and Runtime Incident Router)
for identity in "$PLAN_IDENTITY_NAME" "$APPLY_IDENTITY_NAME" "$ROUTER_IDENTITY_NAME"; do
  if az identity show -g "$BOOTSTRAP_RG" -n "$identity" >/dev/null 2>&1; then
    log "Managed Identity '${identity}' already exists"
  else
    log "Creating Managed Identity '${identity}'"
    az identity create \
      --name "$identity" \
      --resource-group "$BOOTSTRAP_RG" \
      --location "$LOCATION" \
      --tags managed_by=bootstrap project="$GITHUB_REPO" >/dev/null
  fi
done

PLAN_CLIENT_ID=$(az identity show -g "$BOOTSTRAP_RG" -n "$PLAN_IDENTITY_NAME" --query clientId -o tsv)
PLAN_PRINCIPAL_ID=$(az identity show -g "$BOOTSTRAP_RG" -n "$PLAN_IDENTITY_NAME" --query principalId -o tsv)
APPLY_CLIENT_ID=$(az identity show -g "$BOOTSTRAP_RG" -n "$APPLY_IDENTITY_NAME" --query clientId -o tsv)
APPLY_PRINCIPAL_ID=$(az identity show -g "$BOOTSTRAP_RG" -n "$APPLY_IDENTITY_NAME" --query principalId -o tsv)
ROUTER_IDENTITY_ID=$(az identity show -g "$BOOTSTRAP_RG" -n "$ROUTER_IDENTITY_NAME" --query id -o tsv)
# Azure CLI can return lowercase /resourcegroups/, while azurerm v4 strictly requires camelCase /resourceGroups/.
ROUTER_IDENTITY_ID="${ROUTER_IDENTITY_ID/\/resourcegroups\//\/resourceGroups\/}"
ROUTER_PRINCIPAL_ID=$(az identity show -g "$BOOTSTRAP_RG" -n "$ROUTER_IDENTITY_NAME" --query principalId -o tsv)

# 6. OIDC Federated Identity Credentials (Plan & Apply ONLY; uami-obs-router has ZERO OIDC trust)
if [[ -z "$OIDC_SUB_PREFIX" ]] && command -v gh >/dev/null 2>&1; then
  OIDC_SUB_PREFIX=$(gh api "repos/${GITHUB_OWNER}/${GITHUB_REPO}/actions/oidc/customization/sub" \
    --jq '.sub_claim_prefix // empty' 2>/dev/null || true)
fi
OIDC_SUB_PREFIX="${OIDC_SUB_PREFIX:-repo:${GITHUB_OWNER}/${GITHUB_REPO}}"
log "Using OIDC subject prefix: ${OIDC_SUB_PREFIX}"

ensure_federated_cred "$PLAN_IDENTITY_NAME" "github-pr" "${OIDC_SUB_PREFIX}:pull_request"
ensure_federated_cred "$PLAN_IDENTITY_NAME" "github-main" "${OIDC_SUB_PREFIX}:ref:refs/heads/main"
ensure_federated_cred "$APPLY_IDENTITY_NAME" "github-prod-env" "${OIDC_SUB_PREFIX}:environment:${GITHUB_ENV}"

# 7. Custom Role + Least-Privilege Secret-Scoped RBAC Assignments (ADR-006)
ensure_callback_reader_role

DB_SECRET_SCOPE="${KV_ID}/secrets/${DB_SECRET_NAME}"
GITHUB_PAT_SECRET_SCOPE="${KV_ID}/secrets/${GITHUB_PAT_SECRET_NAME}"

# uami-obs-plan: Read-only on obs-dev-rg + listCallbackUrl/action + tfstate lease + db-admin-password only
ensure_role_assignment "$PLAN_PRINCIPAL_ID" "ServicePrincipal" "Reader" "$WORKLOAD_RG_ID"
retry_cmd ensure_role_assignment "$PLAN_PRINCIPAL_ID" "ServicePrincipal" "$CALLBACK_READER_ROLE_NAME" "$WORKLOAD_RG_ID"
ensure_role_assignment "$PLAN_PRINCIPAL_ID" "ServicePrincipal" "Storage Blob Data Contributor" "$CONTAINER_SCOPE"
ensure_role_assignment "$PLAN_PRINCIPAL_ID" "ServicePrincipal" "Key Vault Reader" "$KV_ID"
ensure_role_assignment "$PLAN_PRINCIPAL_ID" "ServicePrincipal" "Key Vault Secrets User" "$DB_SECRET_SCOPE"

# uami-obs-apply: Contributor on obs-dev-rg + attach uami-obs-router only + tfstate + db-admin-password only
ensure_role_assignment "$APPLY_PRINCIPAL_ID" "ServicePrincipal" "Contributor" "$WORKLOAD_RG_ID"
ensure_role_assignment "$APPLY_PRINCIPAL_ID" "ServicePrincipal" "Managed Identity Operator" "$ROUTER_IDENTITY_ID"
ensure_role_assignment "$APPLY_PRINCIPAL_ID" "ServicePrincipal" "Storage Blob Data Contributor" "$CONTAINER_SCOPE"
ensure_role_assignment "$APPLY_PRINCIPAL_ID" "ServicePrincipal" "Key Vault Reader" "$KV_ID"
ensure_role_assignment "$APPLY_PRINCIPAL_ID" "ServicePrincipal" "Key Vault Secrets User" "$DB_SECRET_SCOPE"

# uami-obs-router: Runtime Logic App identity with strictly single-secret read on github-incident-pat
ensure_role_assignment "$ROUTER_PRINCIPAL_ID" "ServicePrincipal" "Key Vault Secrets User" "$GITHUB_PAT_SECRET_SCOPE"

cat <<EOF

====================================================================
Bootstrap complete!
====================================================================

1) GitHub Repository Secrets (Settings -> Secrets and variables -> Actions -> Secrets):
   AZURE_TENANT_ID          = ${TENANT_ID}
   AZURE_SUBSCRIPTION_ID    = ${SUBSCRIPTION_ID}
   AZURE_PLAN_CLIENT_ID     = ${PLAN_CLIENT_ID}
   AZURE_APPLY_CLIENT_ID    = ${APPLY_CLIENT_ID}
   TF_STATE_RESOURCE_GROUP  = ${BOOTSTRAP_RG}
   TF_STATE_STORAGE_ACCOUNT = ${SA_NAME}
   TF_STATE_CONTAINER       = ${STATE_CONTAINER}
   TF_KEY_VAULT_ID          = ${KV_ID}
   TF_KEY_VAULT_URI         = ${KV_URI}
   TF_ROUTER_UAMI_ID        = ${ROUTER_IDENTITY_ID}
   OPERATOR_ALERT_EMAIL     = <your ops notification email>

2) GitHub Repository Variable (Settings -> Secrets and variables -> Actions -> Variables):
   SSH_PUBLIC_KEY           = <paste a dedicated lab ~/.ssh/id_ed25519.pub>

3) Local terraform.tfvars values (gitignored):
   subscription_id      = "${SUBSCRIPTION_ID}"
   key_vault_id         = "${KV_ID}"
   key_vault_uri        = "${KV_URI}"
   router_uami_id       = "${ROUTER_IDENTITY_ID}"
   operator_alert_email = "<your ops notification email>"
   ssh_public_key       = "<your lab SSH public key>"

4) Local backend.local.hcl values (gitignored):
   resource_group_name  = "${BOOTSTRAP_RG}"
   storage_account_name = "${SA_NAME}"
   container_name       = "${STATE_CONTAINER}"
   key                  = "azure-observability.tfstate"
   use_azuread_auth     = true
====================================================================
EOF
