# Azure Observability & SRE Incident Routing

Production-style observability, multi-signal alerting, and serverless incident routing platform on Azure — managing **54 Terraform resources** across an SSH-closed two-tier workload, backed by **7 automated CI/CD gates** (including native `terraform test`), **least-privilege 3-identity RBAC**, and verified end-to-end with **4 live chaos drills** and a **`$0/month` two-stage teardown**.

> **Architectural Deep Dive:** See **[ARCHITECTURE.md](ARCHITECTURE.md)** for ADRs 001–008, the scanner trade-off matrix, live engineering findings, and production/FinOps evolution notes.  
> **Portfolio Lineage:** Builds on **[Project #1: `azure-two-tier-vnet`](https://github.com/MichaelOlivier96/azure-two-tier-vnet)** (network & database baseline) and **[Project #2: `azure-terraform-cicd`](https://github.com/MichaelOlivier96/azure-terraform-cicd)** (keyless OIDC CI/CD, remote state, and ephemeral DB auth).

---

## Key Engineering Highlights

- **Advanced AMA Custom Log Pipeline (`NginxAccess_CL`):** Linux Web VM uses a `SystemAssigned` Managed Identity + `AzureMonitorLinuxAgent` (no shared workspace keys) shipping `Perf` (60s), `Syslog` (`Warning+`), and structured JSON Nginx logs (`/var/log/nginx-json/access.log`) through a DCE + DCR ingestion-time `transform_kql` (`parse_json` + `iff`) into typed Log Analytics columns.
- **Database & Network Diagnostics (`for_each` + `dynamic`):** PostgreSQL 16 Flexible Server exports `PostgreSQLLogs` (`log_checkpoints`, `log_connections`, `log_disconnections`, `connection_throttle.enable`, `log_min_duration_statement = 1000ms`) and `AllMetrics` — permanently clearing Trivy `AVD-AZU-0019` and `AVD-AZU-0024` — alongside NSG event/rule-counter diagnostics and Public IP metrics.
- **Black-Box External Availability:** Workspace-based Application Insights (`obs-dev-appi`) runs an external Standard Availability Test (`obs-dev-healthz-probe`) every 5 minutes from EMEA nodes (`emea-fr-pra-edge`, `emea-nl-ams-azr`) probing `/healthz`.
- **Serverless SRE Incident Router (`uami-obs-router`):** Severity-tiered Action Groups (`sev1`/`sev2`/`sev3`) with Common Alert Schema and weekly Sunday `02:00–04:00 UTC` maintenance suppression (`Sev2`/`Sev3` suppressed; `Sev1` pages through) invoke a Consumption Logic App that fetches a single-repo, Issues-only Fine-Grained PAT from Key Vault (`secureData` masked) and **auto-opens & auto-resolves labeled GitHub Issues** with clickable `docs/runbooks/*.md` links.
- **Least-Privilege 3-Identity Separation:** Strictly separates `uami-obs-plan` (RG `Reader` + custom `Obs Logic App Callback Reader` for `listCallbackUrl/action` + `db-admin-password` only), `uami-obs-apply` (`environment:production`-only RG `Contributor` + `Managed Identity Operator` scoped to `uami-obs-router` + `db-admin-password` only), and `uami-obs-router` (zero OIDC, single-secret `github-incident-pat` read only).
- **7 Automated PR Gates + Continuous Verification:** Enforces `fmt`, `validate`, `terraform test` (9 offline `mock_provider` unit tests), `tflint` (authenticated via `GITHUB_TOKEN`), `trivy`, `checkov` (`54 passed, 0 failed`), and live `terraform plan` in a single sticky PR comment (`<!-- terraform-plan-comment -->`), plus a non-blocking root `check "web_healthz"` smoke check.
- **Live-Lab Cost Guardrails (`$0/mo` After Teardown):** `daily_quota_gb = 0.5` (enforced via `validation` + `precondition`), 30-day retention (5 GB/mo free grant), parameterized `$0/mo` Azure Monitor Workbook (`templatefile()`), and a `$15/mo` RG Consumption Budget.

---

## CI/CD Workflows & SRE Runbooks

### GitHub Actions Workflows
| Workflow | Trigger | Identity | Purpose |
| :--- | :--- | :--- | :--- |
| [`terraform.yml`](.github/workflows/terraform.yml) | `pull_request` / `push` (`main`) | `uami-obs-plan` → `uami-obs-apply` | Runs all 7 gates (`fmt`, `validate`, `test`, `tflint`, `trivy`, `checkov`, `plan`), posts sticky PR comment, and pauses `apply` behind `environment: production` approval. |
| [`drift-detection.yml`](.github/workflows/drift-detection.yml) | Daily `cron` + `workflow_dispatch` | `uami-obs-plan` | Runs `terraform plan -detailed-exitcode`, failing on exit code `2` with a collapsible drift diff in the Job Summary. |
| [`terraform-destroy.yml`](.github/workflows/terraform-destroy.yml) | `workflow_dispatch` (`confirm=destroy`) | `uami-obs-apply` | Audited, `production`-gated CI/CD teardown of all 54 managed workload resources in `obs-dev-rg`. |

### Incident Runbooks (`docs/runbooks/`)
| Runbook | Triggering Alerts | Severity |
| :--- | :--- | :--- |
| [`web-availability-down.md`](docs/runbooks/web-availability-down.md) | `obs-dev-alert-web-availability`, `obs-dev-kql-vm-heartbeat-missing`, `obs-dev-act-vm-deallocate` | `Sev 1` / `Sev 2` |
| [`nginx-5xx-spike.md`](docs/runbooks/nginx-5xx-spike.md) | `obs-dev-kql-nginx-5xx-spike` | `Sev 1` |
| [`high-vm-cpu.md`](docs/runbooks/high-vm-cpu.md) | `obs-dev-alert-web-high-cpu` | `Sev 2` |
| [`postgres-slow-queries.md`](docs/runbooks/postgres-slow-queries.md) | `obs-dev-kql-postgres-slow-or-auth-errors`, `obs-dev-alert-postgres-high-cpu`, `obs-dev-alert-postgres-high-storage` | `Sev 2` |
| [`nsg-clickops-drift.md`](docs/runbooks/nsg-clickops-drift.md) | `obs-dev-act-nsg-rule-write` | `Sev 2` (`Sev4` in Activity Log schema) |

---

## Repository Structure

```text
.
├── .github/workflows/
│   ├── terraform.yml              # 7 PR gates, sticky plan comment, gated apply
│   ├── drift-detection.yml        # Scheduled & manual drift detection (-detailed-exitcode)
│   └── terraform-destroy.yml      # Gated Stage-1 workload teardown (confirm=destroy)
├── bootstrap/
│   ├── setup.sh                   # Idempotent Day-0 Azure, 3 UAMIs, OIDC, Key Vault & RBAC
│   └── teardown.sh                # Guarded Stage-2 bootstrap RG & custom role cleanup
├── modules/
│   ├── network/                   # data.azurerm_resource_group, VNet, subnets, NSGs
│   ├── database/                  # Private DNS, PostgreSQL 16 (_wo auth + 5 logging params)
│   ├── web/                       # Public IP, NIC, Ubuntu 24.04 VM (MI + JSON Nginx logs)
│   └── observability/             # LAW, DCE, NginxAccess_CL, DCR, Diag, AppIns, Logic App,
│                                  # Action Groups, Suppression, Alerts, Workbook, Budget
├── docs/
│   ├── runbooks/                  # 5 SRE Markdown triage & CLI remediation runbooks
│   └── screenshots/               # Live proof-of-work screenshots
├── tests/
│   └── observability.tftest.hcl   # 9 offline mock_provider unit tests across all 4 modules
├── .checkov.yaml                  # Checkov policy config + documented lab trade-offs
├── .tflint.hcl                    # TFLint local-module + azurerm ruleset config
├── .trivyignore                   # Trivy suppressions (AVD-AZU-0019/0024 cleared!)
├── backend.tf                     # Partial backend config (use_azuread_auth = true)
├── main.tf                        # Root composition, ephemeral KV read, check "web_healthz"
├── outputs.tf                     # Non-sensitive infrastructure & observability outputs
├── providers.tf                   # Terraform >= 1.11.0, azurerm, random, http
├── terraform.tfvars.example       # Example local tfvars template
├── variables.tf                   # Validated root inputs & declarative alert maps
├── ARCHITECTURE.md                # ADRs 001–008, scanner matrix, findings, FinOps/Prod notes
└── README.md
```

---

## Quickstart & Two-Stage `$0/month` Teardown

### 1. Day-0 Azure Bootstrap
Create a Fine-Grained GitHub PAT scoped strictly to **Only select repositories** (`MichaelOlivier96/azure-observability`) with **Issues: Read and write**, then run:
```bash
az login
./bootstrap/setup.sh
```
Save the printed values into **GitHub → Settings → Secrets and variables → Actions**:
- **11 Secrets:** `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID`, `AZURE_PLAN_CLIENT_ID`, `AZURE_APPLY_CLIENT_ID`, `TF_STATE_RESOURCE_GROUP`, `TF_STATE_STORAGE_ACCOUNT`, `TF_STATE_CONTAINER`, `TF_KEY_VAULT_ID`, `TF_KEY_VAULT_URI`, `TF_ROUTER_UAMI_ID`, `OPERATOR_ALERT_EMAIL`
- **1 Variable:** `SSH_PUBLIC_KEY`

### 2. GitHub Environment & Branch Ruleset
1. Create a **`production`** Environment under **Settings → Environments** with **Required reviewers** enabled.
2. Create an active **Ruleset** targeting `main` requiring Pull Requests and the **`Validate & Plan`** status check.

### 3. Two-Stage Teardown (`$0/month` Cost Control)
```bash
# Disable scheduled drift detection before teardown
gh workflow disable drift-detection.yml -R MichaelOlivier96/azure-observability
```
1. **Stage 1 (Workload via CI/CD):** Run **`Terraform Destroy (Gated)`** (`workflow_dispatch`, `confirm = destroy`) and approve the `production` Environment gate to destroy all 54 managed resources in `obs-dev-rg`.
2. **Stage 2 (Bootstrap Platform):** Once `obs-dev-rg` is empty, remove both Resource Groups and the custom `Obs Logic App Callback Reader` role:
   ```bash
   ./bootstrap/teardown.sh --yes
   ```

---

## Live Verification Proofs

### 1. All 7 CI/CD PR Gates Green & Sticky Plan Comment
PR #1 passed `fmt`, `validate`, `terraform test` (`9 passed, 0 failed`), `tflint`, `trivy`, `checkov` (`54 passed, 0 failed`), and live `terraform plan` (`54 to add, 0 to change, 0 to destroy`), updating one sticky PR comment in place:

![All 7 green PR CI/CD gates and sticky plan comment](docs/screenshots/01-pr-seven-green-gates.png)

### 2. Advanced AMA Custom JSON Log Pipeline (`NginxAccess_CL`)
Nginx structured JSON logs collected via `obs-dev-dce` + `obs-dev-vm-dcr` and parsed at ingestion time (`transform_kql`) into typed columns in `NginxAccess_CL`:

![Log Analytics NginxAccess_CL typed columns](docs/screenshots/02-log-analytics-nginx-custom-table.png)

### 3. Black-Box External Synthetic Availability (`/healthz`)
Workspace-based Application Insights (`obs-dev-appi`) probing `http://<web-public-ip>/healthz` every 5 minutes from EMEA nodes (`France Central` and `West Europe`):

![Application Insights Standard Availability Test](docs/screenshots/03-app-insights-availability-probe.png)

### 4. `$0/month` Azure Monitor Golden Signals Workbook
Parameterized workbook (`obs-dev-golden-signals-workbook`) deployed via `templatefile()` visualizing Nginx Golden Signals, EMEA probe availability, VM CPU + Heartbeat, and PostgreSQL/NSG audit logs:

| Golden Signals & Availability | VM Health, PostgreSQL & NSG Audit |
| :---: | :---: |
| ![Azure Monitor Workbook top panels](docs/screenshots/04-azure-monitor-workbook.png) | ![Azure Monitor Workbook lower panels](docs/screenshots/04-azure-monitor-workbook-2.png) |

### 5. Live Chaos Drills — Auto-Opened & Auto-Resolved GitHub Incident Issues
All 4 live chaos drills (VM CPU saturation at `100%`, Nginx `5xx` spike + outage, private PostgreSQL slow query `2001ms` + failed auth, and out-of-band Click-Ops NSG rule edit) fired real Azure Monitor alerts, opened labeled GitHub Issues with runbook links, and auto-resolved after recovery *(issues #3–#15 closed with verification notes so full incident history remains auditable)*:

![Auto-opened and auto-resolved GitHub incident issues](docs/screenshots/05-github-incident-issues.png)

### 6. Serverless Logic App Router & `secureData` Key Vault PAT Masking
`obs-dev-incident-router` authenticated as `uami-obs-router`, read `github-incident-pat` from Key Vault with `runtimeConfiguration.secureData` masking inputs/outputs (*"Content not shown due to security configuration"*), and posted directly to the GitHub Issues API:

![Logic App run history showing secureData masking](docs/screenshots/06-logic-app-securedata-run.png)

### 7. Multi-Signal Azure Monitor Alerts Blade
Fired and resolved alerts across Metric, KQL Log Search v2, Synthetic Availability, and Activity Log signals inside `obs-dev-rg`:

![Azure Monitor Alerts blade](docs/screenshots/07-azure-monitor-alerts.png)

### 8. Out-of-Band Click-Ops NSG Drift Detection (Exit Code `2`)
Injected a temporary `ClickOps-Test-Deny` rule (`TCP 8888`) onto `obs-dev-web-nsg`. Alongside the real-time Activity Log alert (Issue #8), [`drift-detection.yml`](https://github.com/MichaelOlivier96/azure-observability/actions/runs/50780491951) caught the drift with exact **Exit Code `2`**:

| Drift Detection Job Summary | Collapsible NSG Diff Output |
| :---: | :---: |
| ![Drift detection Exit Code 2 summary](docs/screenshots/08-drift-detection-exit-code-2.png) | ![Drift detection ClickOps NSG diff](docs/screenshots/08-drift-detection-exit-code-2-diff.png) |
