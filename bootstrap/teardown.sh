#!/usr/bin/env bash
set -euo pipefail

# Cleans up the Day-0 Azure bootstrap resources, custom RBAC role, and empty workload
# Resource Group after Stage 1 CI/CD workload teardown (`terraform-destroy.yml`) completes.

BOOTSTRAP_RG="${BOOTSTRAP_RG:-obs-bootstrap-rg}"
WORKLOAD_RG="${WORKLOAD_RG:-obs-dev-rg}"
CALLBACK_READER_ROLE_NAME="${CALLBACK_READER_ROLE_NAME:-Obs Logic App Callback Reader}"

AUTO_YES=false
FORCE=false

for arg in "$@"; do
  case "$arg" in
    --yes)
      AUTO_YES=true
      ;;
    --force)
      FORCE=true
      ;;
    -h|--help)
      echo "Usage: $0 [--yes] [--force]"
      echo "  --yes    Skip interactive 'teardown' confirmation prompt"
      echo "  --force  Delete workload RG even if resources still remain"
      exit 0
      ;;
    *)
      echo "Unknown argument: $arg" >&2
      exit 1
      ;;
  esac
done

command -v az >/dev/null 2>&1 || { echo "Azure CLI (az) is required." >&2; exit 1; }
az account show >/dev/null

# Safety guard: ensure workload resources were destroyed via CI/CD first
if az group show -n "$WORKLOAD_RG" >/dev/null 2>&1; then
  REMAINING_RESOURCES=$(az resource list -g "$WORKLOAD_RG" --query "length(@)" -o tsv)
  if [[ "$REMAINING_RESOURCES" != "0" && "$FORCE" != "true" ]]; then
    echo "ABORT: '${WORKLOAD_RG}' still contains ${REMAINING_RESOURCES} resource(s)." >&2
    echo "Run '.github/workflows/terraform-destroy.yml' first (or re-run with --force)." >&2
    exit 1
  fi
fi

if [[ "$AUTO_YES" != "true" ]]; then
  echo "This will permanently delete Resource Groups: '${WORKLOAD_RG}' and '${BOOTSTRAP_RG}'."
  read -r -p "Type 'teardown' to continue: " CONFIRM
  if [[ "$CONFIRM" != "teardown" ]]; then
    echo "Aborted."
    exit 1
  fi
fi

KEY_VAULTS=""
if az group show -n "$BOOTSTRAP_RG" >/dev/null 2>&1; then
  KEY_VAULTS=$(az keyvault list -g "$BOOTSTRAP_RG" --query "[].name" -o tsv || true)
fi

LOG_WORKSPACES=""
if az group show -n "$WORKLOAD_RG" >/dev/null 2>&1; then
  LOG_WORKSPACES=$(az monitor log-analytics workspace list -g "$WORKLOAD_RG" --query "[].name" -o tsv 2>/dev/null || true)
fi

CUSTOM_ROLE_ID=$(az role definition list \
  --custom-role-only true \
  --name "$CALLBACK_READER_ROLE_NAME" \
  --query "[0].name" -o tsv 2>/dev/null || true)

for rg in "$WORKLOAD_RG" "$BOOTSTRAP_RG"; do
  if az group show -n "$rg" >/dev/null 2>&1; then
    echo "[teardown] Deleting Resource Group '${rg}'..."
    az group delete --name "$rg" --yes
  else
    echo "[teardown] Resource Group '${rg}' does not exist (skipping)."
  fi
done

if [[ -n "$CUSTOM_ROLE_ID" ]]; then
  echo "[teardown] Deleting custom RBAC role '${CALLBACK_READER_ROLE_NAME}' (${CUSTOM_ROLE_ID})..."
  attempt=1
  max_attempts=6
  until az role definition delete --name "$CUSTOM_ROLE_ID" --custom-role-only true >/dev/null 2>&1; do
    if (( attempt >= max_attempts )); then
      echo "[teardown] WARNING: Could not delete custom role '${CALLBACK_READER_ROLE_NAME}' immediately (RBAC propagation may still be clearing)." >&2
      break
    fi
    sleep 5
    ((attempt++))
  done
fi

echo "[teardown] Bootstrap and workload Resource Groups removed."
if [[ -n "$KEY_VAULTS" ]]; then
  echo "[teardown] Note: Deleted Key Vault(s) enter 7-day soft-delete retention."
  for kv in $KEY_VAULTS; do
    echo "           Optional immediate purge: az keyvault purge --name ${kv}"
  done
fi
if [[ -n "$LOG_WORKSPACES" ]]; then
  echo "[teardown] Note: Any Log Analytics Workspace(s) deleted with '${WORKLOAD_RG}' enter 14-day soft-delete retention."
  for law in $LOG_WORKSPACES; do
    echo "           Optional immediate purge (if re-creating same name): az monitor log-analytics workspace delete --resource-group ${WORKLOAD_RG} --workspace-name ${law} --force true --yes"
  done
fi
