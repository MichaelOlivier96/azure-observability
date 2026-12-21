# Architecture & Design Decisions — Azure Observability & SRE Incident Routing

This document records the observability, alerting, identity-separation, cost-control, and live engineering Architectural Decision Records (ADRs 001–008) for **`MichaelOlivier96/azure-observability`** (**54 Terraform-managed resources** in pre-created `obs-dev-rg`).

> **Portfolio Lineage:**
> - **Project #1 — Baseline Two-Tier Infrastructure:** **[MichaelOlivier96/azure-two-tier-vnet](https://github.com/MichaelOlivier96/azure-two-tier-vnet)** (VNet `10.10.0.0/16`, SSH-closed Ubuntu 24.04 Nginx VM, NSG micro-segmentation, private delegated PostgreSQL 16 Flexible Server + Private DNS).
> - **Project #2 — Keyless Terraform CI/CD & DevSecOps:** **[MichaelOlivier96/azure-terraform-cicd](https://github.com/MichaelOlivier96/azure-terraform-cicd)** (GitHub OIDC with immutable subject claims, Entra-only remote state, ephemeral write-only Key Vault DB auth, dual IaC scanners, drift detection, gated two-stage teardown).
> - **Project #3 — Observability & SRE Incident Routing (this repo):** Seeded cleanly from Project #2 (`f203f22`) so the full observability & incident-routing diff is auditable commit-by-commit.

---

## System Architecture

```mermaid
flowchart TD
    subgraph Workload["Workload Tier (obs-dev-rg)"]
        WebVM["Web VM (Standard_B2as_v2)<br/>SystemAssigned MI + AMA + Nginx<br/>/ , /healthz (200), /simulate-500 (500)<br/>/var/log/nginx-json/access.log"]
        Postgres["PostgreSQL 16 Flexible Server<br/>(GP_Standard_D2s_v3, Private Subnet)<br/>log_checkpoints, log_connections,<br/>log_disconnections, connection_throttle.enable,<br/>log_min_duration_statement=1000ms"]
        Net["Web NSG + DB NSG + Public IP"]
    end

    subgraph Ingestion["Telemetry Ingestion & Synthetic Probes"]
        DCE["Data Collection Endpoint (obs-dev-dce)"]
        DCR["Data Collection Rule (obs-dev-vm-dcr)<br/>Perf (60s) + Syslog (Warning+)<br/>+ log_file + transform_kql (parse_json)"]
        Diag["4 Diagnostic Settings (for_each + dynamic)<br/>PostgreSQLLogs + AllMetrics + NSG Events"]
        AppIns["Workspace App Insights (obs-dev-appi)<br/>+ Standard Web Test (/healthz, EMEA probes)"]
    end

    subgraph Store["Central Observability Store"]
        LAW["Log Analytics Workspace (obs-dev-law-*)<br/>PerGB2018 | 30d Retention | daily_quota_gb = 0.5<br/>Perf, Syslog, NginxAccess_CL,<br/>AzureDiagnostics, AppAvailabilityResults"]
        Workbook["Azure Monitor Workbook ($0/mo)<br/>Golden Signals, Availability, VM, Postgres, NSG"]
        Budget["RG Consumption Budget ($15/mo cap)"]
    end

    subgraph Routing["Alerting & Serverless Incident Routing"]
        Alerts["Multi-Signal Alerts (for_each)<br/>Metric + KQL Scheduled Query v2 + Activity Log"]
        Suppress["Alert Processing Rule<br/>Weekly Maintenance (suppress Sev2/Sev3; Sev1 passes)"]
        AG["Tiered Action Groups (sev1 / sev2 / sev3)<br/>use_common_alert_schema = true"]
        LogicApp["Consumption Logic App (obs-dev-incident-router)<br/>uami-obs-router + secureData masking"]
        KV["Bootstrap Key Vault (obs-bootstrap-rg)<br/>Secret-Scoped RBAC:<br/>db-admin-password | github-incident-pat"]
        Target["GitHub Issues (labeled + runbook links)<br/>+ Operator Email"]
    end

    WebVM -->|"JSON Access Log"| DCE
    DCE --> DCR
    WebVM -->|"Perf + Syslog via AMA"| DCR
    DCR --> LAW
    Postgres --> Diag
    Net --> Diag
    Diag --> LAW
    AppIns -->|"External HTTP /healthz"| WebVM
    AppIns --> LAW

    LAW --> Workbook
    LAW --> Alerts
    Alerts --> Suppress
    Suppress --> AG
    AG -->|"Email"| Target
    AG -->|"Common Alert Schema"| LogicApp
    LogicApp -->|"Managed Identity GET (secureData)"| KV
    LogicApp -->|"POST Labeled Incident Issue"| Target
```

---

## Architectural Decision Records (ADRs 001–008)

### ADR-001 — Azure Monitor Agent (AMA) + DCR vs. Legacy MMA
- **Decision:** Attach a `SystemAssigned` Managed Identity to `obs-dev-web-vm`, install the `AzureMonitorLinuxAgent` VM extension (`automatic_upgrade_enabled = true`), and route host telemetry through a Data Collection Rule (DCR) instead of the retired MMA/OMS agent.
- **Rationale:** AMA authenticates to Azure Monitor using Entra ID workload identity tokens instead of shared workspace primary keys. This eliminates static ingestion secrets and ensures `uami-obs-plan` never needs `listSharedKeys` permissions.

### ADR-002 — Advanced AMA Log Pipeline (`DCE` + `NginxAccess_CL` + `transform_kql`) vs. Syslog-Only Forwarding
- **Decision:** Configure Nginx to emit structured JSON access logs to `/var/log/nginx-json/access.log` (`0644`), collect them via a Linux Data Collection Endpoint (`DCE`) and DCR `log_file` source, and parse them at ingestion time via `transform_kql` (`parse_json`) into typed columns (`TimeGenerated`, `RemoteAddr`, `Method`, `Uri`, `Status`, `RequestTime`, `BytesSent`, `RawData`) in the custom table `NginxAccess_CL` (`azurerm_log_analytics_workspace_table_custom_log`).
- **Counterpart Not Chosen — Syslog-Only Forwarding:** Forwarding unstructured Nginx text lines into the `Syslog` table avoids creating a DCE or custom `_CL` table, but forces every Golden Signal latency/error-rate alert and dashboard query to execute expensive query-time regex extraction against raw strings rather than indexing typed numeric `Status` and `RequestTime` columns.

### ADR-003 — Black-Box External Availability (Workspace App Insights + Standard Test) vs. White-Box Host Telemetry Alone
- **Decision:** Deploy Workspace-based `azurerm_application_insights` (`obs-dev-appi`) plus `azurerm_application_insights_standard_web_test` (`obs-dev-healthz-probe`) probing `http://<web_public_ip>/healthz` every 300s (`retry_enabled = true`, HTTP `200`) from EMEA population tags (`["emea-fr-pra-edge", "emea-nl-ams-azr"]`).
- **Counterpart Not Chosen — White-Box Host Telemetry Alone:** Relying strictly on VM `Perf`, `Heartbeat`, and `Syslog` leaves a critical blind spot: host metrics stay green even when an NSG misconfiguration, Public IP issue, or Nginx crash makes the web tier completely unreachable from the public internet.
- **Region Note:** Azure Application Insights has no native synthetic test probe agent inside `southafricanorth`; EMEA nodes provide reliable external black-box coverage.

### ADR-004 — Parameterized Azure Monitor Workbooks (`$0/mo`) vs. Azure Managed Grafana
- **Decision:** Provision a parameterized Azure Monitor Workbook (`obs-dev-golden-signals-workbook`) loaded via Terraform `templatefile()` from [`modules/observability/workbook.json.tftpl`](modules/observability/workbook.json.tftpl) (`$0/mo`).
- **Counterpart Not Chosen — Azure Managed Grafana:** Azure Managed Grafana Standard X1 carries a `~$31–$32/mo` base charge plus per-user fees, making it disproportionate for a single-workload portfolio stack. Managed Grafana + Azure Monitor Managed Prometheus remain the preferred choice for multi-cluster/AKS production environments.

### ADR-005 — Multi-Signal Alerting, Severity Tiering & Weekly Maintenance Suppression
- **Decision:** Combine three alert signal families driven declaratively via `for_each` maps:
  - **Metric Alerts** (`azurerm_monitor_metric_alert`): External `/healthz` availability (`Sev 1`), Web VM CPU `> 80%` (`Sev 2`), PostgreSQL CPU `> 80%` & storage `> 80%` (`Sev 2`).
  - **KQL Scheduled Query v2 Alerts** (`azurerm_monitor_scheduled_query_rules_alert_v2`, `skip_query_validation = true` so empty workspaces deploy cleanly before first ingestion): Missing VM `Heartbeat` (`Sev 1`), Nginx `5xx` spike `>= 3` in `5m` (`Sev 1`), PostgreSQL slow queries `>= 1000ms` / failed password auth (`Sev 2`).
  - **Activity Log Alerts** (`azurerm_monitor_activity_log_alert`): Real-time out-of-band NSG `securityRules/write` and VM `deallocate/action` in `obs-dev-rg`.
- Route alerts to severity-tiered Action Groups (`sev1`/`sev2`/`sev3`, `use_common_alert_schema = true`; Logic App webhook attached only to `sev1`/`sev2`). Pair with an `azurerm_monitor_alert_processing_rule_suppression` suppressing `Sev2`/`Sev3` during Sunday `02:00–04:00 UTC` maintenance while allowing `Sev1` to page through.

### ADR-006 — Least-Privilege 3-Identity Separation, Secret-Scoped Key Vault RBAC & Serverless Incident Router
- **Decision:** Route `sev1`/`sev2` Action Group webhooks to a Consumption Logic App (`obs-dev-incident-router`) attached strictly to a dedicated runtime identity (`uami-obs-router`), which reads `github-incident-pat` from Key Vault (`runtimeConfiguration.secureData` masking inputs/outputs) and opens labeled GitHub Issues with embedded links to [`docs/runbooks/*.md`](docs/runbooks/).
- **Identity Matrix (Zero Cross-Plane Privilege Creep):**

| Identity | Trust / Trigger | Permissions & Rationale |
| :--- | :--- | :--- |
| **`uami-obs-plan`** | GitHub OIDC (`pull_request`, `ref:refs/heads/main`) | `Reader` on `obs-dev-rg`, `Storage Blob Data Contributor` on `tfstate` container (lease locks), `Key Vault Reader` on vault, `Key Vault Secrets User` scoped **strictly** to `.../secrets/db-admin-password`, and custom role **`Obs Logic App Callback Reader`** (`Microsoft.Logic/workflows/triggers/listCallbackUrl/action` on `obs-dev-rg` so `terraform plan` and `drift-detection.yml` can refresh `alert_webhook.callback_url` without `Contributor`). |
| **`uami-obs-apply`** | GitHub OIDC (`environment:production` **only**) | `Contributor` on `obs-dev-rg`, `Storage Blob Data Contributor` on `tfstate` container, `Key Vault Reader` on vault, `Key Vault Secrets User` scoped **strictly** to `.../secrets/db-admin-password`, and **`Managed Identity Operator`** scoped **strictly** to `uami-obs-router` (allows Terraform to bind `uami-obs-router` to the Logic App without `Owner` or `User Access Administrator`). **Never attached to the Logic App itself.** |
| **`uami-obs-router`** | **Zero OIDC trust** (runtime Logic App MI only) | `Key Vault Secrets User` scoped **strictly** to `.../secrets/github-incident-pat` (cannot list vault secrets, read `db-admin-password`, or touch workload infrastructure). |

- **Why `uami-obs-apply` Must Never Run the Logic App:** Attaching a deployment-plane identity (holding RG `Contributor`, `tfstate` write access, and `production` trust) to an HTTP-triggered runtime workflow violates separation of duties and drastically expands blast radius.

### ADR-007 — NSG Diagnostic Settings vs. VNet Flow Logs & Traffic Analytics
- **Decision:** Attach `azurerm_monitor_diagnostic_setting` (`NetworkSecurityGroupEvent` + `NetworkSecurityGroupRuleCounter`) via `for_each` + `dynamic` v4 blocks across `obs-dev-web-nsg` and `obs-dev-db-nsg` (alongside PostgreSQL `PostgreSQLLogs` + `AllMetrics` and Web Public IP `AllMetrics`).
- **Counterpart Not Chosen — Flow Logs + Traffic Analytics:** NSG Flow Logs are on the retirement path, and VNet Flow Logs + Traffic Analytics require Network Watcher enablement, a dedicated flow Storage Account, and extra processing fees unnecessary for a single-VNet lab.

### ADR-008 — Live-Lab Cost Guardrails & Soft-Delete Teardown Hygiene
- **Decision:** Enforce Log Analytics `daily_quota_gb = 0.5` (guarded by variable `validation` + resource `precondition`), `retention_in_days = 30` (within Azure's 5 GB/mo free grant), a randomized 6-hex workspace suffix (`obs-dev-law-<suffix>` to avoid 14-day soft-delete naming collisions on rebuilds), and an `$15/mo` RG Consumption Budget (`azurerm_consumption_budget_resource_group`, alerting at 50%/80% actual & 100% forecasted; `lifecycle { ignore_changes = [time_period] }`).
- **Scope Note:** These guardrails are intentionally scoped to live-lab spend protection and clean two-stage `$0/mo` teardown discipline; broader enterprise FinOps practices are documented under **What I Would Do Differently in Production**.

---

## Security & Scanner Trade-Off Matrix

Only verified, intentional lab trade-offs or confirmed scanner false positives are suppressed with inline rationale; critical misconfigurations remain **strictly hard-blocked**.

| Scanner | Rule ID | Target | Disposition | Engineering Rationale |
| :--- | :--- | :--- | :--- | :--- |
| Trivy | `AVD-AZU-0019`, `AVD-AZU-0024` | `modules/database/main.tf` | **Resolved & Removed** | Enabling `log_checkpoints = "on"` and `log_connections = "on"` in `var.db_server_parameters` permanently cleared both findings from `.trivyignore`. |
| Trivy | `AVD-AZU-0021` | `modules/database/main.tf` | Suppressed in [`.trivyignore`](.trivyignore) | **Verified false positive (Trivy `v0.70.0`):** PostgreSQL 16 Flexible Server enables connection throttling via `"connection_throttle.enable" = "on"` (set in [`variables.tf`](variables.tf)), while Trivy still checks the legacy Single Server parameter name (`connection_throttling`). |
| Trivy | `AVD-AZU-0047` | `modules/network/main.tf` | Suppressed in [`.trivyignore`](.trivyignore) | Demo Nginx VM intentionally exposes HTTP `:80` (`Allow-HTTP-Inbound`); production places ingress behind Application Gateway / Front Door with TLS termination. |
| Trivy | `AVD-AZU-0026` | `modules/database/main.tf` | Suppressed in [`.trivyignore`](.trivyignore) | PostgreSQL 16 Flexible Server enforces TLS 1.2+ (`require_secure_transport = on`) by default inside a private delegated subnet. |
| Checkov | `CKV_AZURE_136`, `160`, `50`, `119`, `CKV2_AZURE_57` | `database`, `network`, `web` | Suppressed in [`.checkov.yaml`](.checkov.yaml) | Inherited Project #1/#2 lab trade-offs (single-region backup, public demo `:80`, `run-command` with SSH `:22` closed, delegated subnet vs. Private Endpoint exclusivity, direct Public IP). Zero new Checkov suppressions required for `modules/observability` (`54 passed, 0 failed`). |
| **Hard-Blocked** | `CKV_AZURE_10` / `CKV_AZURE_9` / `CKV_AZURE_179` / `AVD-AZU-0050` / `AVD-AZU-0022` | All modules | **Enforced (Never Suppressed)** | Any PR opening public SSH (`22`), RDP (`3389`), or public database access fails CI immediately and blocks merge into `main`. |

---

## Real-World Engineering Findings (Verified Live)

1. **DCR `transform_kql` Restricted KQL Engine:** Azure ARM only returned a generic `400 Bad Request: InvalidPayload`, so querying `az monitor activity-log list` extracted the exact inner `InvalidTransformQuery` diagnostics:
   - `time` is a reserved KQL keyword — switched JSON field access from `d.time` to bracket notation (`d["time"]`, etc.) in PR #5.
   - `coalesce()` is unsupported in Azure Monitor's ingestion-time KQL runtime (`SemanticError:0x00000009`) — replaced with `iff(isnotnull(todatetime(d["time"])), todatetime(d["time"]), TimeGenerated)` in PR #6.
2. **`azurerm` v4 Strict `resourceGroups` Case Sensitivity:** `az identity show` returned lowercase `/resourcegroups/` in `uami-obs-router`'s ARM ID, which `azurerm` v4 rejected during `terraform plan`. Fixed in `TF_ROUTER_UAMI_ID`, normalized in [`bootstrap/setup.sh`](bootstrap/setup.sh), and tightened the validation regex in both `variables.tf` files to enforce camelCase `resourceGroups`.
3. **Workbook `source_id` Lowercase Requirement:** `azurerm_application_insights_workbook.source_id` rejects uppercase letters; wrapped in `lower(azurerm_log_analytics_workspace.this.id)`.
4. **Terraform `v1.15.9` `mock_provider` + `ephemeral` Boundary:** Terraform's `mock_provider` framework does not yet mock `ephemeral` resource blocks (`Error: No ephemeral resource types in mock providers`). Offline `$0.00` unit tests in [`tests/observability.tftest.hcl`](tests/observability.tftest.hcl) therefore target all 4 child modules directly while live PR `terraform plan` exercises root `ephemeral "azurerm_key_vault_secret"` and `check "web_healthz"`.
5. **Ubuntu 24.04 `logrotate` Duplicate-Glob Avoidance:** Writing JSON access logs to `/var/log/nginx-json/access.log` (dedicated `0755` dir, `0644` file) avoids colliding with Ubuntu's stock `/etc/logrotate.d/nginx` (`/var/log/nginx/*.log`, `create 0640`) so `azuremonitoragent` can always tail logs.
6. **GitHub Actions `tflint --init` Rate-Limit Hardening:** Passing `GITHUB_TOKEN: ${{ github.token }}` in [`.github/workflows/terraform.yml`](.github/workflows/terraform.yml) avoids unauthenticated `60 req/hr` shared-runner IP `403` errors when downloading `tflint-ruleset-azurerm`.
7. **Activity Log Alert Severity in Common Alert Schema:** `azurerm_monitor_activity_log_alert` emits `Sev4` (Informational) in the Common Alert Schema payload by default regardless of the attached Action Group tier name (observed live on Issue #8).

---

## What I Would Do Differently in Production

1. **Production Incident-Routing Evolution:**
   - Mature SRE teams typically connect Azure Monitor Action Groups directly to dedicated incident management platforms such as **PagerDuty, Opsgenie, ServiceNow, or incident.io** for on-call schedules, SMS/phone escalation trees, cross-alert deduplication, and MTTA/MTTR SLA tracking.
   - Replace the Fine-Grained PAT (which ties automation to an individual user account) with a **GitHub App** issuing automatic 1-hour installation tokens.
   - Restrict the Consumption Logic App HTTP trigger with `access_control` IP ranges (Azure Monitor Action Group service tag) or OAuth/APIM authentication and schedule periodic SAS key rotation.
2. **Enterprise FinOps Evolution:**
   - Enforce mandatory allocation/chargeback tags via **Azure Policy**, evaluate **Log Analytics Commitment Tiers** (100 GB+/day discounts), route verbose access logs to **Basic/Auxiliary** log tiers, apply DCR ingestion-time drop filtering for noisy health-check traffic (`/healthz`), and adopt Azure Advisor right-sizing plus Reservations/Savings Plans.
3. **Private Telemetry & Identity Hardening:**
   - Place DCE and Log Analytics behind an **Azure Monitor Private Link Scope (AMPLS)** so telemetry never traverses public endpoints.
   - Adopt passwordless Microsoft Entra ID authentication for PostgreSQL, Entra PIM Just-In-Time elevation for operators, and SHA-pinned GitHub Actions.
