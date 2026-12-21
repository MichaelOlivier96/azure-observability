# Runbook: PostgreSQL Slow Queries, Auth Errors & Saturation (`postgres-slow-queries.md`)

## Alert Summary & Severity
| Alert Rule Name | Signal Type | Severity | Action Group Tier |
| :--- | :--- | :--- | :--- |
| `obs-dev-kql-postgres-slow-or-auth-errors` | Log Search v2 (`AzureDiagnostics`) | `Sev 2` | `obs-dev-ag-sev2` (Email + GitHub Issue) |
| `obs-dev-alert-postgres-high-cpu` | Metric (`cpu_percent > 80`) | `Sev 2` | `obs-dev-ag-sev2` (Email + GitHub Issue) |
| `obs-dev-alert-postgres-high-storage` | Metric (`storage_percent > 80`) | `Sev 2` | `obs-dev-ag-sev2` (Email + GitHub Issue) |

- PostgreSQL 16 Flexible Server logs slow statements (`log_min_duration_statement = 1000` ms), checkpoints, connections, disconnections, and failed auth to Log Analytics via Diagnostic Settings (`PostgreSQLLogs`).

## Impact & Symptoms
- Application queries take `>= 1000 ms`, DB CPU or storage exceeds `80%`, or repeated `password authentication failed` events indicate misconfigured credentials or unauthorized login probing from the VNet.

## KQL Triage Queries
Run these in Log Analytics (`obs-dev-law-*`):

1. **Inspect slow queries (`>= 1000 ms`) and failed authentication events:**
   ```kusto
   AzureDiagnostics
   | where TimeGenerated > ago(1h)
   | where ResourceProvider == "MICROSOFT.DBFORPOSTGRESQL" and Category == "PostgreSQLLogs"
   | where Message contains "duration:" or Message contains "password authentication failed"
   | project TimeGenerated, LogicalServerName_s, Message
   | order by TimeGenerated desc
   ```

2. **Check connection bursts and throttling events:**
   ```kusto
   AzureDiagnostics
   | where TimeGenerated > ago(1h)
   | where ResourceProvider == "MICROSOFT.DBFORPOSTGRESQL" and Category == "PostgreSQLLogs"
   | where Message has_any ("connection received", "disconnection", "throttl", "checkpoint")
   | project TimeGenerated, Message
   | order by TimeGenerated desc
   ```

## Remediation Steps
1. **Locate the Flexible Server name and inspect metrics / parameters via Azure CLI:**
   ```bash
   SERVER_NAME=$(az postgres flexible-server list -g obs-dev-rg --query "[0].name" -o tsv)
   az postgres flexible-server show -g obs-dev-rg -n "${SERVER_NAME}" --query "{sku:sku.name, storageGb:storage.storageSizeGb, publicAccess:network.publicNetworkAccess, state:state}" -o json
   ```

2. **Inspect active sessions & blocking queries from `obs-dev-web-vm` (PostgreSQL is private inside the delegated subnet):**
   ```bash
   az vm run-command invoke -g obs-dev-rg -n obs-dev-web-vm \
     --command-id RunShellScript \
     --scripts "pg_isready -h <db-fqdn> -p 5432"
   ```
   *(Connect with `psql` using `psqladmin` and the password from Key Vault `db-admin-password` to inspect `pg_stat_activity` for long-running queries or lock contention, e.g. `SELECT pid, now() - query_start AS duration, state, query FROM pg_stat_activity WHERE state != 'idle' ORDER BY duration DESC;`.)*

3. **Respond to `password authentication failed` alerts:**
   - Verify whether an operator ran a failed login test or whether a client has stale `db-admin-password` after a write-only password rotation (`db_admin_password_version`).
   - Confirm `public_network_access_enabled` remains `Disabled` and `obs-dev-db-nsg` only permits `5432/TCP` from `10.10.1.0/24`.

4. **Respond to high storage (`storage_percent > 80`) or high CPU:**
   - Check table/index bloat or autovacuum lag inside `appdb`.
   - Never scale SKU or storage permanently in the Azure Portal; submit a Pull Request updating `db_sku_name` or `db_storage_mb` in Terraform.

## Verification & Resolution
- Confirm no active queries exceed `1000 ms` in `pg_stat_activity` and new `AzureDiagnostics` `PostgreSQLLogs` entries return to baseline.
- Confirm `auto_mitigation_enabled = true` clears the alert after the next clean 5-minute window.

## Escalation & Follow-Up
- If slow queries recur on valid workloads, capture `EXPLAIN (ANALYZE, BUFFERS)` output and add indexes or adjust application connection pooling.
