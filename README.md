# Azure Terraform CI/CD & DevSecOps Pipeline

Auditable, zero-secret GitHub Actions CI/CD governance layer for Azure infrastructure using **keyless OIDC authentication (with immutable subject claims)**, **dual least-privilege Managed Identities**, **Entra-only remote state**, **ephemeral Key Vault secrets**, **automated IaC security gates**, and **scheduled drift detection**.

> **Architectural Deep Dive:** See **[ARCHITECTURE.md](ARCHITECTURE.md)** for ADRs 001–008, the scanner trade-off matrix, and production evolution notes.  
> **Baseline Infrastructure Repo:** The underlying two-tier Azure topology (VNet `10.10.0.0/16`, SSH-closed Ubuntu 24.04 Nginx VM, and private delegated PostgreSQL 16 Flexible Server) is documented in **[MichaelOlivier96/azure-two-tier-vnet](https://github.com/MichaelOlivier96/azure-two-tier-vnet)**.

---

## Key Engineering Highlights

- **Keyless Azure OIDC (`azure/login@v2`):** Zero Service Principal secrets stored anywhere in GitHub or Azure. Dynamically tracks **GitHub Immutable OIDC Subject Claims** (`repo:owner@id/repo@id:...`) so repo renames or squatting cannot hijack trust (`AADSTS700213`-proofed in `bootstrap/setup.sh`).
- **Dual Identity Separation of Duties:**
  - `uami-tfcicd-plan` (`pull_request` & `main` refs): `Reader` on workload RG, `Storage Blob Data Contributor` on state container (for state lease locks), `Key Vault Reader` + `Key Vault Secrets User`.
  - `uami-tfcicd-apply` (**exclusively** `environment:production`): `Contributor` on workload RG, `Storage Blob Data Contributor` on state container, `Key Vault Reader` + `Key Vault Secrets User`.
- **Hardened Entra-Only Remote State:** `use_azuread_auth = true` in [`backend.tf`](backend.tf) backed by an Azure Storage Account with `--allow-shared-key-access false`, TLS 1.2 minimum, public access disabled, blob versioning, and 7-day soft delete — proven via a **live local-to-remote migration** of 15 active resources.
- **Zero-State-Secret Database Passwords:** `ephemeral "azurerm_key_vault_secret"` + write-only `administrator_password_wo` / `administrator_password_wo_version` (Terraform `1.15.9`, `azurerm ~> 4.20`) keeps `terraform.tfstate` completely free of database passwords (`"administrator_password": null`).
- **Defense-in-Depth PR Gates + Sticky Plan Comment:** Runs `terraform fmt -check -recursive`, `terraform validate`, `tflint` (`azurerm` ruleset), `trivy config`, and `checkov`, posting all results and collapsible `terraform plan` diffs into one updating PR comment (`<!-- terraform-plan-comment -->`).
- **Full Lifecycle Governance & `$0/month` Teardown:** Shared `terraform-prod` concurrency serialization, `-detailed-exitcode` drift detection, `production`-gated `terraform-destroy.yml` (Stage 1), and guarded `bootstrap/teardown.sh` cleanup (Stage 2).

---

## Workflow Overview

| Workflow | Trigger | Identity | Purpose |
| :--- | :--- | :--- | :--- |
| [`terraform.yml`](.github/workflows/terraform.yml) | `pull_request` / `push` (`main`) | `uami-tfcicd-plan` → `uami-tfcicd-apply` | Enforces `fmt`, `validate`, `tflint`, `trivy`, `checkov`, posts sticky PR plan comment, and pauses `apply` behind `environment: production` approval. |
| [`drift-detection.yml`](.github/workflows/drift-detection.yml) | Daily `cron` + `workflow_dispatch` | `uami-tfcicd-plan` | Runs `terraform plan -detailed-exitcode`, failing on exit code `2` with a collapsible drift diff in the Job Summary. |
| [`terraform-destroy.yml`](.github/workflows/terraform-destroy.yml) | `workflow_dispatch` (`confirm=destroy`) | `uami-tfcicd-apply` | Audited, `production`-gated CI/CD teardown of all 15 managed workload resources in `twotier-dev-rg`. |

---

## Repository Structure

```text
.
├── .github/workflows/
│   ├── terraform.yml              # PR quality/security gates, sticky plan, gated apply
│   ├── drift-detection.yml        # Scheduled & manual drift detection (-detailed-exitcode)
│   └── terraform-destroy.yml      # Gated workload teardown (confirm=destroy + production)
├── bootstrap/
│   ├── setup.sh                   # Idempotent Day-0 Azure + OIDC + RBAC + Key Vault setup
│   └── teardown.sh                # Guarded Stage-2 bootstrap RG cleanup ($0 spend)
├── modules/
│   ├── network/                   # data.azurerm_resource_group, VNet, subnets, NSGs
│   ├── database/                  # Private DNS, PostgreSQL 16 Flexible Server (_wo auth)
│   └── web/                       # Public IP, NIC, Ubuntu 24.04 Nginx VM
├── docs/screenshots/              # Captured live proof-of-work screenshots
├── .checkov.yaml                  # Checkov policy config + documented lab trade-offs
├── .tflint.hcl                    # TFLint local-module + azurerm ruleset config
├── .trivyignore                   # Trivy suppressions + inline engineering rationale
├── backend.tf                     # Partial backend config (use_azuread_auth = true)
├── main.tf                        # Root composition + ephemeral Key Vault secret read
├── outputs.tf                     # Non-sensitive infrastructure outputs
├── providers.tf                   # Terraform >= 1.11.0, azurerm ~> 4.20, random ~> 3.6
├── terraform.tfvars.example       # Example local tfvars template
├── variables.tf                   # Validated root variables
├── ARCHITECTURE.md                # ADRs 001-008, scanner matrix, production roadmap
└── README.md
```

---

## Quickstart & Clean Teardown

### 1. Day-0 Azure Bootstrap
```bash
az login
./bootstrap/setup.sh
```
Save the printed values into **GitHub → Settings → Secrets and variables → Actions**:
- **Secrets:** `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID`, `AZURE_PLAN_CLIENT_ID`, `AZURE_APPLY_CLIENT_ID`, `TF_STATE_RESOURCE_GROUP`, `TF_STATE_STORAGE_ACCOUNT`, `TF_STATE_CONTAINER`, `TF_KEY_VAULT_ID`
- **Variable:** `SSH_PUBLIC_KEY`

### 2. GitHub Environment & Branch Ruleset
1. Create a **`production`** Environment under **Settings → Environments** with **Required reviewers** enabled.
2. Create an active **Ruleset** targeting `main` requiring pull requests and the **`Validate & Plan`** status check before merging.

### 3. Two-Stage Teardown (`$0/month` Cost Control)
1. **Stage 1 (Workload via CI/CD):** Disable scheduled `drift-detection.yml`, run **`Terraform Destroy (Gated)`** (`workflow_dispatch`, input `confirm = destroy`), and approve the `production` Environment gate to destroy all 15 managed resources.
2. **Stage 2 (Bootstrap Platform):** Once `twotier-dev-rg` is verified empty, clean up the remote state Storage Account, Key Vault, UAMIs, and Resource Groups:
   ```bash
   ./bootstrap/teardown.sh --yes
   ```

---

## Live Verification Proofs

### 1. Bootstrap, OIDC Federated Credentials & GitHub Secrets
Idempotent provisioning of `tfcicd-bootstrap-rg`, pre-created `twotier-dev-rg`, Entra-only state storage, RBAC Key Vault, dual UAMIs, and GitHub secrets/variables:

| Bootstrap Output (`setup.sh`) | OIDC / Secrets Configuration |
| :---: | :---: |
| ![Bootstrap setup output part 1](docs/screenshots/bootstrap-setup.png) | ![GitHub Secrets and Variables](docs/screenshots/gh-secret-list.png) |
| ![Bootstrap setup output part 2](docs/screenshots/bootstrap-setup1.png) | |

### 2. Write-Only State Proof & Live Local-to-Remote State Migration
Deployed 15 live resources locally first, verified `"administrator_password": null` in state (ADR-005), migrated state live via `terraform init -migrate-state -backend-config=backend.local.hcl` with `No changes`, and confirmed immutable blob versioning under `--auth-mode login`:

| Ephemeral / Write-Only State Proof | Live State Migration (`terraform init -migrate-state`) |
| :---: | :---: |
| ![Write-only null password in state](docs/screenshots/03-state-migration-bonus.png) | ![State migration part 1](docs/screenshots/03-state-migration1.png) |
| ![Azure Storage Entra-only remote state](docs/screenshots/04-azure-remote-state.png) | ![State migration part 2](docs/screenshots/03-state-migration2.png) |

### 3. Intentional Failure PR — Security Gates Blocking `main`
Opened PR #1 with unformatted HCL and an insecure SSH rule (`22` from `*`). `fmt` and Checkov (`CKV_AZURE_10`) failed, skipped OIDC/Plan, posted the sticky PR status table, and kept `main` merge-blocked:

![Failed PR checks part 1](docs/screenshots/05-pr-failed-checks.png)
![Failed PR checks part 2](docs/screenshots/05-pr-failed-checks1.png)

### 4. Fix & In-Place Sticky PR Plan Comment
Removed the insecure SSH rule and added `deployed_via = "github-actions"`. All 6 gates passed and updated the **same** PR comment in-place with an in-place tag plan (`0 to add, 9 to change, 0 to destroy`), unblocking merge:

![Passing PR sticky plan part 1](docs/screenshots/06-pr-sticky-plan.png)
![Passing PR sticky plan part 2](docs/screenshots/06-pr-sticky-plan1.png)

### 5. `production` Environment Approval Gate & OIDC Apply
Merging PR #1 paused `Terraform Apply (Production)` prior to minting any OIDC JWT until manual approval, then applied all 9 tag updates via `uami-tfcicd-apply`:

![Production environment approval gate](docs/screenshots/07-prod-approval-gate.png)

### 6. Live Drift Detection (`-detailed-exitcode` = `2`)
Injected an out-of-band Click-Ops tag (`clickops_drift=untracked_manual_change`) on `twotier-dev-vnet`; `drift-detection.yml` caught it immediately with exit code `2` and masked Subscription IDs in public logs:

![Drift detection summary part 1](docs/screenshots/08-drift-detection.png)
![Drift detection diff part 2](docs/screenshots/08-drift-detection1.png)

### 7. Gated CI/CD Workload Teardown
Executed `terraform-destroy.yml` behind both `confirm = destroy` and the `production` Environment approval gate to tear down all 15 managed Azure resources cleanly inside CI/CD:

![Gated CI/CD Terraform destroy](docs/screenshots/09-gated-destroy.png)
