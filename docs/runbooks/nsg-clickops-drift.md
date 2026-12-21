# Runbook: NSG Click-Ops Drift Detected (`nsg-clickops-drift.md`)

## Alert Summary & Severity
| Alert Rule Name | Signal Type | Severity | Action Group Tier |
| :--- | :--- | :--- | :--- |
| `obs-dev-act-nsg-rule-write` | Activity Log (`securityRules/write`) | `Sev 2` | `obs-dev-ag-sev2` (Email + GitHub Issue) |

- **Condition:** Control-plane `Administrative` `Succeeded` event for `Microsoft.Network/networkSecurityGroups/securityRules/write` within `obs-dev-rg`.

## Impact & Symptoms
- Someone created or modified an NSG security rule directly via the Azure Portal, Azure CLI, or REST API ("Click-Ops"), bypassing Pull Request review, `trivy`/`checkov` static gates, and Terraform state.
- An unauthorized change could expose restricted ports (such as SSH `:22` or PostgreSQL `:5432`) or break Nginx `/healthz` ingress.

## KQL Triage Queries
Run this in Log Analytics (`obs-dev-law-*`):

1. **Identify who changed which NSG rule and when:**
   ```kusto
   AzureActivity
   | where TimeGenerated > ago(24h)
   | where OperationNameValue == "Microsoft.Network/networkSecurityGroups/securityRules/write"
   | where ActivityStatusValue == "Succeeded"
   | project TimeGenerated, Caller, CallerIpAddress, ResourceGroup, Resource, OperationNameValue, Properties
   | order by TimeGenerated desc
   ```

## Remediation Steps
1. **Inspect current rules on both NSGs immediately:**
   ```bash
   az network nsg rule list -g obs-dev-rg --nsg-name obs-dev-web-nsg -o table
   az network nsg rule list -g obs-dev-rg --nsg-name obs-dev-db-nsg -o table
   ```

2. **Check GitHub Actions Drift Detection (`drift-detection.yml`):**
   - Trigger **Terraform Drift Detection** manually in GitHub Actions (or run `gh workflow run drift-detection.yml`) to view the exact `terraform plan -detailed-exitcode` diff (exit code `2`).

3. **Revert unauthorized Click-Ops rules vs. codify legitimate emergency rules:**
   - **If unauthorized:** Delete the out-of-band rule via Azure CLI or run a PR/merge to re-apply Terraform state so the declarative NSG baseline is restored:
     ```bash
     az network nsg rule delete -g obs-dev-rg --nsg-name obs-dev-web-nsg --name <rogue-rule-name>
     ```
   - **If legitimately needed:** Open a Pull Request updating `modules/network/main.tf` so `trivy`, `checkov`, `tflint`, and `terraform test` validate the rule before merging to `main`.

## Verification & Resolution
- Re-run `drift-detection.yml` and verify `terraform plan -detailed-exitcode` exits with `0` (`No Drift Detected`).
- Verify `obs-dev-web-nsg` keeps SSH `:22` closed and `obs-dev-db-nsg` restricts `:5432` strictly to the public web subnet (`10.10.1.0/24`).

## Escalation & Follow-Up
- Confirm the `Caller` in `AzureActivity` matches an expected engineer/break-glass action; review RG RBAC assignments if an unexpected principal modified network rules.
