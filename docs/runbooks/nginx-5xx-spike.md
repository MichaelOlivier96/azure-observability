# Runbook: Nginx 5xx Spike (`nginx-5xx-spike.md`)

## Alert Summary & Severity
| Alert Rule Name | Signal Type | Severity | Action Group Tier |
| :--- | :--- | :--- | :--- |
| `obs-dev-kql-nginx-5xx-spike` | Log Search v2 (`NginxAccess_CL`) | `Sev 1` | `obs-dev-ag-sev1` (Email + GitHub Issue) |

- **Condition:** `NginxAccess_CL | where Status >= 500` count `>= 3` within a 5-minute window (`evaluation_frequency = PT5M`).

## Impact & Symptoms
- Clients or synthetic probes are receiving HTTP `5xx` responses (`500`, `502`, `503`, `504`) from Nginx on `obs-dev-web-vm`.
- Structured JSON logs from `/var/log/nginx-json/access.log` parsed into `NginxAccess_CL` confirm elevated server error rates.

## KQL Triage Queries
Run these in Log Analytics (`obs-dev-law-*`):

1. **Inspect recent HTTP 5xx requests by URI, client IP, and latency:**
   ```kusto
   NginxAccess_CL
   | where TimeGenerated > ago(30m) and Status >= 500
   | project TimeGenerated, RemoteAddr, Method, Uri, Status, RequestTime, BytesSent
   | order by TimeGenerated desc
   ```

2. **Compare 2xx/4xx/5xx distribution over time:**
   ```kusto
   NginxAccess_CL
   | where TimeGenerated > ago(1h)
   | summarize Requests = count() by bin(TimeGenerated, 5m), StatusClass = strcat(tostring(Status / 100), "xx")
   | order by TimeGenerated desc
   ```

3. **Check correlation with Syslog daemon/kernel warnings:**
   ```kusto
   Syslog
   | where TimeGenerated > ago(30m)
   | where ProcessName has "nginx" or SyslogMessage has_any ("nginx", "oom", "killed")
   | project TimeGenerated, SeverityLevel, ProcessName, SyslogMessage
   | order by TimeGenerated desc
   ```

## Remediation Steps
1. **Check Nginx configuration, service status, and `/var/log/nginx/error.log`:**
   ```bash
   az vm run-command invoke -g obs-dev-rg -n obs-dev-web-vm \
     --command-id RunShellScript \
     --scripts "systemctl status nginx --no-pager; tail -n 50 /var/log/nginx/error.log"
   ```

2. **Distinguish planned fault injection vs. real regression:**
   - If the `Uri` in `NginxAccess_CL` is `/simulate-500`, verify whether an active chaos drill or external scanner is hitting that endpoint.
   - If unexpected URIs (`/`, `/healthz`, upstream proxies) return `502`/`500`, inspect disk space, upstream DB reachability, and Nginx site configuration (`/etc/nginx/sites-available/default`).

3. **Verify local endpoints and PostgreSQL network reachability from the Web VM:**
   ```bash
   az vm run-command invoke -g obs-dev-rg -n obs-dev-web-vm \
     --command-id RunShellScript \
     --scripts "curl -i -s http://127.0.0.1/healthz; df -h /var/log/nginx-json"
   ```

4. **Reload Nginx cleanly if config drift or worker wedge occurred:**
   ```bash
   az vm run-command invoke -g obs-dev-rg -n obs-dev-web-vm \
     --command-id RunShellScript \
     --scripts "nginx -t && systemctl reload nginx"
   ```

## Verification & Resolution
- Confirm `NginxAccess_CL | where TimeGenerated > ago(5m) and Status >= 500` drops to `0`.
- Wait 1–2 evaluation cycles (`PT5M`) for `auto_mitigation_enabled = true` to resolve the alert automatically.

## Escalation & Follow-Up
- If `5xx` traffic originates from a single abusive `RemoteAddr` hitting `/simulate-500` or invalid paths, review `obs-dev-web-nsg` rules in Terraform before tightening ingress.
