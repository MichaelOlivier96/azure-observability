# Runbook: High Web VM CPU (`high-vm-cpu.md`)

## Alert Summary & Severity
| Alert Rule Name | Signal Type | Severity | Action Group Tier |
| :--- | :--- | :--- | :--- |
| `obs-dev-alert-web-high-cpu` | Metric (`Microsoft.Compute/virtualMachines` `Percentage CPU`) | `Sev 2` | `obs-dev-ag-sev2` (Email + GitHub Issue) |

- **Condition:** Average `Percentage CPU > 80%` over a 5-minute window (`frequency = PT1M`).

## Impact & Symptoms
- Request latency (`RequestTime` in `NginxAccess_CL`) may increase or `/healthz` probes may begin timing out if CPU saturation persists.
- Note that `obs-dev-web-vm` uses burstable SKU `Standard_B2as_v2`; sustained load above baseline depletes CPU credits.

## KQL Triage Queries
Run these in Log Analytics (`obs-dev-law-*`):

1. **Inspect VM CPU, Memory, and Disk utilization from AMA `Perf` counters:**
   ```kusto
   Perf
   | where TimeGenerated > ago(1h)
   | where ObjectName == "Processor" and CounterName == "% Processor Time"
   | summarize AvgCPU = avg(CounterValue), MaxCPU = max(CounterValue) by bin(TimeGenerated, 1m), Computer
   | order by TimeGenerated desc
   ```

2. **Check whether an HTTP traffic spike is driving Nginx CPU usage:**
   ```kusto
   NginxAccess_CL
   | where TimeGenerated > ago(1h)
   | summarize RequestCount = count(), AvgLatency = avg(RequestTime) by bin(TimeGenerated, 1m), Uri
   | order by TimeGenerated desc
   ```

## Remediation Steps
1. **Identify the top CPU-consuming processes on `obs-dev-web-vm`:**
   ```bash
   az vm run-command invoke -g obs-dev-rg -n obs-dev-web-vm \
     --command-id RunShellScript \
     --scripts "ps -eo pid,ppid,cmd,%mem,%cpu --sort=-%cpu | head -n 15; uptime; vmstat 1 3"
   ```

2. **Stop stray load/stress processes (if caused by a chaos drill or runaway script):**
   ```bash
   az vm run-command invoke -g obs-dev-rg -n obs-dev-web-vm \
     --command-id RunShellScript \
     --scripts "pkill -f stress-ng || pkill -f 'yes' || true"
   ```

3. **Check `azuremonitoragent` or `apt` background tasks:**
   - Unattended security updates (`unattended-upgrades`) or package installs can spike CPU briefly on `B2as_v2`; verify whether load drops once complete.

## Verification & Resolution
- Confirm `ps` shows idle CPU returning below `20%` and `Perf` metrics fall below `80%` for 5 consecutive minutes so `auto_mitigate = true` clears the alert.
- Check `/healthz` latency in `NginxAccess_CL` (`RequestTime < 0.1`).

## Escalation & Follow-Up
- If legitimate traffic sustains CPU `> 80%`, propose resizing `web_vm_size` via a Pull Request in Terraform (do not resize out-of-band in the Azure Portal, as `drift-detection.yml` will flag it).
