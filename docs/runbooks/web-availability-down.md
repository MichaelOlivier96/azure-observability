# Runbook: Web Tier Availability Down (`web-availability-down.md`)

## Alert Summary & Severity
| Alert Rule Name | Signal Type | Severity | Action Group Tier |
| :--- | :--- | :--- | :--- |
| `obs-dev-alert-web-availability` | Metric (Standard Availability Test `/healthz`) | `Sev 1` | `obs-dev-ag-sev1` (Email + GitHub Issue) |
| `obs-dev-kql-vm-heartbeat-missing` | Log Search v2 (`Heartbeat`) | `Sev 1` | `obs-dev-ag-sev1` (Email + GitHub Issue) |
| `obs-dev-act-vm-deallocate` | Activity Log (`virtualMachines/deallocate/action`) | `Sev 2` | `obs-dev-ag-sev2` (Email + GitHub Issue) |

*Note: `Sev 1` alerts bypass the Sunday 02:00–04:00 UTC maintenance suppression rule.*

## Impact & Symptoms
- External EMEA synthetic probes (`emea-fr-pra-edge`, `emea-nl-ams-azr`) cannot reach `http://<web-public-ip>/healthz` with HTTP `200`, **or** the Web VM has stopped emitting AMA heartbeats, **or** the VM was deallocated out-of-band.
- End-user traffic to `obs-dev-web-vm` is failing or timing out.

## KQL Triage Queries
Run these in Log Analytics (`obs-dev-law-*`):

1. **Check recent external `/healthz` synthetic probe results:**
   ```kusto
   AppAvailabilityResults
   | where TimeGenerated > ago(30m)
   | project TimeGenerated, Name, Location, Success, DurationMs, Message
   | order by TimeGenerated desc
   ```

2. **Check last VM AMA Heartbeat and recent Warning+ Syslog errors:**
   ```kusto
   Heartbeat
   | summarize LastHeartbeat = max(TimeGenerated) by Computer
   ```
   ```kusto
   Syslog
   | where TimeGenerated > ago(30m)
   | project TimeGenerated, Computer, Facility, SeverityLevel, SyslogMessage
   | order by TimeGenerated desc
   ```

3. **Check whether an operator or script stopped/deallocated the VM:**
   ```kusto
   AzureActivity
   | where TimeGenerated > ago(1h)
   | where OperationNameValue has "Microsoft.Compute/virtualMachines"
   | project TimeGenerated, OperationNameValue, ActivityStatusValue, Caller, ResourceId
   | order by TimeGenerated desc
   ```

## Remediation Steps
Public SSH (`:22`) is closed by design; use Azure CLI (`az vm run-command invoke`) and VM power-state commands.

1. **Verify VM power state:**
   ```bash
   az vm get-instance-view -g obs-dev-rg -n obs-dev-web-vm --query "instanceView.statuses[?starts_with(code, 'PowerState/')].displayStatus" -o tsv
   ```
   If deallocated/stopped, start the VM:
   ```bash
   az vm start -g obs-dev-rg -n obs-dev-web-vm
   ```

2. **Inspect Nginx and Azure Monitor Agent health on the VM:**
   ```bash
   az vm run-command invoke -g obs-dev-rg -n obs-dev-web-vm \
     --command-id RunShellScript \
     --scripts "systemctl status nginx --no-pager; nginx -t; curl -i -s http://127.0.0.1/healthz; systemctl status azuremonitoragent --no-pager"
   ```

3. **Recover Nginx if stopped:**
   ```bash
   az vm run-command invoke -g obs-dev-rg -n obs-dev-web-vm \
     --command-id RunShellScript \
     --scripts "nginx -t && systemctl restart nginx && curl -fsS http://127.0.0.1/healthz"
   ```

4. **Verify NSG port 80 ingress is intact:**
   ```bash
   az network nsg rule list -g obs-dev-rg --nsg-name obs-dev-web-nsg -o table
   ```

## Verification & Resolution
- Confirm `curl -i http://<web-public-ip>/healthz` returns `HTTP/1.1 200 OK` with `{"status":"healthy"}`.
- Confirm `AppAvailabilityResults` shows `Success == true` and `Heartbeat` resumes within 5 minutes so the auto-mitigated alert resolves automatically.

## Escalation & Follow-Up
- If Nginx fails `nginx -t` or crashes repeatedly after restart, inspect `/var/log/nginx/error.log` via `az vm run-command invoke`.
- If `obs-dev-web-nsg` was modified manually, reconcile via Terraform (`terraform.yml` / `drift-detection.yml`) per [nsg-clickops-drift.md](nsg-clickops-drift.md).
