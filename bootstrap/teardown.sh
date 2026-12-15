#!/usr/bin/env bash
set -euo pipefail

# Cleans up the Day-0 Azure bootstrap resources and empty workload Resource Group
# after Phase 5 CI/CD workload teardown (`terraform-destroy.yml`) has completed.

BOOTSTRAP_RG="${BOOTSTRAP_RG:-tfcicd-bootstrap-rg}"
WORKLOAD_RG="${WORKLOAD_RG:-twotier-dev-rg}"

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

for rg in "$WORKLOAD_RG" "$BOOTSTRAP_RG"; do
  if az group show -n "$rg" >/dev/null 2>&1; then
    echo "[teardown] Deleting Resource Group '${rg}'..."
    az group delete --name "$rg" --yes
  else
    echo "[teardown] Resource Group '${rg}' does not exist (skipping)."
  fi
done

echo "[teardown] Bootstrap and workload Resource Groups removed."
if [[ -n "$KEY_VAULTS" ]]; then
  echo "[teardown] Note: Deleted Key Vault(s) enter 7-day soft-delete retention."
  for kv in $KEY_VAULTS; do
    echo "           Optional immediate purge: az keyvault purge --name ${kv}"
  done
fi
