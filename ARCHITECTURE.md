# Architecture & Design Decisions — Azure Terraform CI/CD & DevSecOps

This document records the CI/CD, identity, remote-state, secret-management, and DevSecOps Architectural Decision Records (ADRs) for **`MichaelOlivier96/azure-terraform-cicd`**.

> **Baseline Infrastructure Architecture:** The underlying two-tier Azure topology (Virtual Network `10.10.0.0/16`, public Ubuntu 24.04 Nginx Web VM with SSH port `22` closed, NSG micro-segmentation, and private delegated PostgreSQL 16 Flexible Server with Private DNS) is inherited from **[MichaelOlivier96/azure-two-tier-vnet](https://github.com/MichaelOlivier96/azure-two-tier-vnet)**, where network and database ADRs live.

---

## System Architecture

```mermaid
flowchart TD
    subgraph GitHub["GitHub: MichaelOlivier96/azure-terraform-cicd (Public)"]
        PR["Pull Request Event<br/>(fmt, validate, tflint, trivy, checkov, plan)"]
        Main["Merge to main<br/>(environment: production gate)"]
        Drift["Drift Detection<br/>(cron / workflow_dispatch)"]
        Destroy["Manual Teardown<br/>(workflow_dispatch + confirm + production gate)"]
    end

    subgraph OIDC["GitHub OIDC Token Exchange (Immutable Subject Claims)"]
        PlanJWT["sub: repo:owner@id/repo@id:pull_request or ref:refs/heads/main"]
        ApplyJWT["sub: repo:owner@id/repo@id:environment:production"]
    end

    subgraph AzureBootstrap["Bootstrap RG: tfcicd-bootstrap-rg"]
        PlanUAMI["uami-tfcicd-plan<br/>(RG Reader + Blob Contributor + KV Reader / Secrets User)"]
        ApplyUAMI["uami-tfcicd-apply<br/>(RG Contributor + Blob Contributor + KV Reader / Secrets User)"]
        StateSA["Storage Account (tfstate)<br/>Entra-only + Versioning + 7-day Soft Delete"]
        KV["Azure Key Vault (RBAC)<br/>db-admin-password only"]
    end

    subgraph AzureWorkload["Pre-Created Workload RG: twotier-dev-rg (15 Resources)"]
        VNet["VNet 10.10.0.0/16 + Web & DB NSGs"]
        WebVM["Public Subnet 10.10.1.0/24<br/>Web VM (Standard_B2as_v2, No SSH)"]
        Postgres["Private Subnet 10.10.2.0/24<br/>PostgreSQL 16 Flexible Server + Private DNS"]
    end

    PR --> PlanJWT
    Drift --> PlanJWT
    Main --> ApplyJWT
    Destroy --> ApplyJWT

    PlanJWT --> PlanUAMI
    ApplyJWT --> ApplyUAMI

    PlanUAMI -->|"Read State + Lease Lock"| StateSA
    PlanUAMI -->|"Terraform Ephemeral Secret Read (OIDC)"| KV
    PlanUAMI -->|"Read-Only Plan"| AzureWorkload

    ApplyUAMI -->|"Read/Write State + Lease Lock"| StateSA
    ApplyUAMI -->|"Terraform Ephemeral Secret Read (OIDC)"| KV
    ApplyUAMI -->|"Apply / Destroy (Write-Only _wo)"| AzureWorkload
```

---

## Architectural Decision Records (ADRs)

### ADR-001 — Keyless Azure Authentication via GitHub OIDC & Immutable Subject Claims
- **Decision:** Authenticate GitHub Actions to Azure using OpenID Connect (OIDC) Workload Identity Federation (`azure/login@v2` + `ARM_USE_OIDC=true`) instead of long-lived Service Principal client secrets. Store all non-secret Azure identifiers (`AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID`, `AZURE_PLAN_CLIENT_ID`, `AZURE_APPLY_CLIENT_ID`, `TF_STATE_*`, `TF_KEY_VAULT_ID`) as **GitHub Secrets** rather than plain variables.
- **Rationale:**
  - Eliminates static credentials, manual secret rotation, and secret leakage risk in CI configuration.
  - Because this repository is public, storing even non-secret Tenant/Subscription/Client/Resource IDs as GitHub Secrets ensures Actions automatically masks them (`***`) in public workflow logs.
- **Real-World Finding — GitHub Immutable OIDC Subject Claims (`AADSTS700213`):** Newly created GitHub repositories default to `use_immutable_subject: true`, embedding GitHub's immutable numeric owner and repository IDs into the minted JWT `sub` claim (for example, `repo:MichaelOlivier96@238032971/azure-terraform-cicd@1487022256:ref:refs/heads/main`) to prevent repo-jacking or username/repo-rename squatting. [`bootstrap/setup.sh`](bootstrap/setup.sh) queries `/repos/{owner}/{repo}/actions/oidc/customization/sub` dynamically for `sub_claim_prefix` and converges drifted federated credentials in-place via `az identity federated-credential update`.

### ADR-002 — Dual Managed Identity Split & Public-Repo Fork Safety
- **Decision:** Separate read-only planning from write-capable deployment using two User-Assigned Managed Identities (UAMIs), and strictly use `on: pull_request` (never `pull_request_target` with PR code checkout):
  - **`uami-tfcicd-plan`:**
    - Federated credentials: `...:pull_request` and `...:ref:refs/heads/main`.
    - RBAC: `Reader` on `twotier-dev-rg`, `Storage Blob Data Contributor` on the `tfstate` blob container scope (required because even `terraform plan` acquires and releases an Azure Blob **lease lock**—a write/lease operation forbidden by `Storage Blob Data Reader`), plus `Key Vault Reader` (resolves `vaultUri` on the ARM control plane) and `Key Vault Secrets User` (reads secret values on the Key Vault data plane) on the bootstrap Key Vault. Zero write permissions on workload infrastructure.
  - **`uami-tfcicd-apply`:**
    - Federated credentials: **exclusively** `...:environment:production` (protected by GitHub Environment Required Reviewers). Even a compromised `pull_request` or direct branch trigger cannot exchange a JWT for `uami-tfcicd-apply` because Entra ID cryptographically rejects any non-`environment:production` `sub` claim before issuing an access token.
    - RBAC: `Contributor` on `twotier-dev-rg`, `Storage Blob Data Contributor` on the `tfstate` container scope, and `Key Vault Reader` + `Key Vault Secrets User` on the bootstrap Key Vault.
- **Public-Repo Security Invariant:** Standard `pull_request` blocks fork PRs from receiving `id-token: write` tokens or repository secrets. Workflows additionally guard OIDC login and PR commenting with `github.event.pull_request.head.repo.full_name == github.repository`.

### ADR-003 — Pre-Created Workload Resource Group for True Least-Privilege RBAC
- **Decision:** [`bootstrap/setup.sh`](bootstrap/setup.sh) pre-creates `twotier-dev-rg`, and [`modules/network/main.tf`](modules/network/main.tf) consumes it via `data "azurerm_resource_group" "this"` (15 Terraform-managed workload resources instead of 16).
- **Rationale:** An identity granted RBAC only at a Resource Group scope cannot create or delete that Resource Group itself. Pre-creating `twotier-dev-rg` in bootstrap eliminates subscription-level `Contributor` permissions on the CI/CD pipeline, cleanly separating **Landing Zone / governance** from **application workload lifecycle** in line with Microsoft Cloud Adoption Framework (CAF) principles.

### ADR-004 — Hardened Entra-Only Azure Blob Remote State & Live Migration
- **Decision:** Store Terraform state in a dedicated Azure Storage Account (`Standard_LRS`, TLS 1.2 minimum, `allow-blob-public-access false`, `allow-shared-key-access false`, blob versioning + 7-day blob/container soft delete) configured via **Partial Backend Configuration** in [`backend.tf`](backend.tf) (`use_azuread_auth = true`). Pass `ARM_USE_OIDC=true` and `-backend-config` flags from GitHub Secrets in CI/CD, while local operators pass `-backend-config=backend.local.hcl` via `az login`.
- **Rationale:** Disabling shared-key access (`--allow-shared-key-access false`) enforces pure Entra ID data-plane RBAC (`--auth-mode login` / OIDC) so even a high-privilege control-plane account cannot bypass data-plane controls by calling `listKeys`. Partial backend configuration keeps random bootstrap storage names out of the public repository while guaranteeing `terraform { backend "azurerm" {} }` evaluates before variables.
- **Live Migration Proof:** Initially applied all 15 resources using local state, verified `"administrator_password": null` in `terraform.tfstate`, and executed `terraform init -migrate-state -backend-config=backend.local.hcl` cleanly into Azure Blob Storage before deleting local `terraform.tfstate*`.

### ADR-005 — Zero-State-Secret Database Auth via Ephemeral Secrets & Write-Only Arguments (Option B)
- **Decision:** Keep non-secret `ssh_public_key` out of Key Vault in a GitHub Repository Variable (`vars.SSH_PUBLIC_KEY`). Store only `db-admin-password` in the RBAC-enabled Key Vault, read it at runtime with `ephemeral "azurerm_key_vault_secret"` (Terraform `>= 1.11`, `azurerm ~> 4.20`), and pass it through an `ephemeral = true` module variable into `azurerm_postgresql_flexible_server.administrator_password_wo` + `administrator_password_wo_version`.
- **Rationale:** `sensitive = true` alone still writes plaintext secrets into `terraform.tfstate` and plan files. Ephemeral values + write-only (`_wo`) arguments exist strictly in memory during plan/apply and leave `"administrator_password": null` in remote state while still supporting deterministic password rotation by bumping `db_admin_password_version` after updating Key Vault.

### ADR-006 — Dual IaC Security Scanners (`trivy` + `checkov`) & Sticky PR Comments
- **Decision:** Enforce `terraform fmt -check -recursive`, `terraform validate`, `tflint` (`call_module_type = "local"` with `tflint-ruleset-azurerm`), `trivy config .`, and `checkov -d .` as required PR gates before running read-only `terraform plan`, and publish all gate statuses plus collapsible plan output into a single updating sticky PR comment (`<!-- terraform-plan-comment -->`).
- **Real-World Defense-in-Depth Proof:** During Phase 4 testing on PR #1, opening inbound TCP port `22` to `*` on `azurerm_network_security_group.web` passed Trivy because Trivy maps broad `0.0.0.0/0`/`*` NSG rules under `AVD-AZU-0047` (which was suppressed for the demo HTTP `:80` rule on that NSG)—**while Checkov immediately caught `CKV_AZURE_10` (*"Ensure that SSH access is restricted from the internet"*)** and kept `main` merge-blocked. Running both scanners together caught a gap that a single scanner missed.

### ADR-007 — Full Lifecycle Governance & Two-Stage Teardown
- **Decision:** Govern day-2 operations across three workflows sharing `concurrency: { group: terraform-prod, cancel-in-progress: false }` alongside reproducible bootstrap scripts:
  1. [`.github/workflows/terraform.yml`](.github/workflows/terraform.yml): PR checks + single sticky PR comment; post-merge `apply` gated by `environment: production`.
  2. [`.github/workflows/drift-detection.yml`](.github/workflows/drift-detection.yml): Daily `cron` + `workflow_dispatch` running `terraform plan -detailed-exitcode` (`PIPESTATUS[0]` preserved with `terraform_wrapper: false`) to alert on exit code `2` drift. Disabled before final teardown so an intentionally destroyed stack does not trigger daily false positives.
  3. [`.github/workflows/terraform-destroy.yml`](.github/workflows/terraform-destroy.yml): Manual `workflow_dispatch` requiring explicit `confirm == "destroy"` input + `environment: production` approval to destroy all workload resources in CI/CD while leaving `tfcicd-bootstrap-rg` intact (Stage 1).
  4. [`bootstrap/setup.sh`](bootstrap/setup.sh) & [`bootstrap/teardown.sh`](bootstrap/teardown.sh): Use a 6-hex random suffix for Storage Account and Key Vault names to avoid Azure Key Vault soft-delete naming collisions on rebuilds. Stage 2 (`teardown.sh`) refuses to delete `twotier-dev-rg` if Stage 1 has not already removed all workload resources.

### ADR-008 — CI/CD Platform Selection: GitHub Actions vs. Azure DevOps
- **Decision:** Use **GitHub Actions** instead of Azure DevOps Pipelines.
- **Trade-Offs Evaluated:**
  - **Portfolio Visibility & Cohesion:** Code, PR checks, Rulesets, Environment approvals, and live run history reside natively on GitHub with free public-repo runner minutes and free Environment reviewers.
  - **OIDC Transparency:** Explicitly configuring `uami-tfcicd-plan`/`apply` federated credentials with `azure/login@v2` demonstrates raw Entra ID / JWT `sub`-claim trust mechanics transferable across GitHub Actions, Azure DevOps, GitLab CI, and AKS Workload Identity.
  - **When Azure DevOps Wins:** Microsoft-centric enterprises requiring private Azure Repos, Azure Boards compliance traceability, multi-stage ServiceNow change gates, or strict single-vendor Entra ID consolidation.

---

## Security & Scanner Trade-Off Matrix

Only verified, intentional baseline Project #1 lab trade-offs are suppressed with inline rationale; critical misconfigurations remain **strictly hard-blocked**.

| Scanner | Rule ID | Target | Disposition | Engineering Rationale |
| :--- | :--- | :--- | :--- | :--- |
| Trivy | `AVD-AZU-0047` | `modules/network/main.tf` | Suppressed in [`.trivyignore`](.trivyignore) | Demo Nginx VM intentionally exposes HTTP `:80` (`Allow-HTTP-Inbound`); production places ingress behind Application Gateway / Front Door with TLS termination. |
| Trivy | `AVD-AZU-0019`, `0021`, `0024` | `modules/database/main.tf` | Suppressed in [`.trivyignore`](.trivyignore) | PostgreSQL connection/checkpoint/throttling server logging parameters deferred to Project #3 (Observability & Incident Routing). |
| Trivy | `AVD-AZU-0026` | `modules/database/main.tf` | Suppressed in [`.trivyignore`](.trivyignore) | Azure PostgreSQL 16 Flexible Server enforces TLS 1.2+ (`require_secure_transport = on`) by default and sits in a private delegated subnet (`public_network_access_enabled = false`); Trivy flags the absence of an explicit configuration override block. |
| Checkov | `CKV_AZURE_136` | `modules/database/main.tf` | Suppressed in [`.checkov.yaml`](.checkov.yaml) | `geo_redundant_backup_enabled = false` is an intentional single-region lab cost trade-off. |
| Checkov | `CKV_AZURE_160` | `modules/network/main.tf` | Suppressed in [`.checkov.yaml`](.checkov.yaml) | Public HTTP `:80` access (`Allow-HTTP-Inbound`) for the demo Nginx web tier. |
| Checkov | `CKV_AZURE_50` | `modules/web/main.tf` | Suppressed in [`.checkov.yaml`](.checkov.yaml) | `allow_extension_operations` remains enabled so operators can use `az vm run-command invoke` while public SSH port `22` is completely closed. |
| Checkov | `CKV2_AZURE_57` | `modules/database/main.tf` | Suppressed in [`.checkov.yaml`](.checkov.yaml) | PostgreSQL Flexible Server uses **Delegated Subnet VNet Integration + Private DNS Zone**, which is mutually exclusive with Azure Private Endpoints on the same server. |
| Checkov | `CKV_AZURE_119` | `modules/web/main.tf` | Suppressed in [`.checkov.yaml`](.checkov.yaml) | Direct Public IP attached to the Web VM NIC instead of a production Application Gateway / Load Balancer. |
| **Hard-Blocked** | `CKV_AZURE_10` / `CKV_AZURE_9` / `CKV_AZURE_179` / `AVD-AZU-0050` / `AVD-AZU-0022` | All modules | **Enforced (Never Suppressed)** | Any PR opening public SSH (`22`), RDP (`3389`), or public database access fails CI immediately and blocks merge into `main`. |

---

## What I Would Do Differently in Production

1. **Passwordless Microsoft Entra ID Authentication for PostgreSQL (Option C):** Replace Key Vault administrator passwords entirely with `authentication { active_directory_auth_enabled = true, password_auth_enabled = false }`, Managed Identity authentication for the application tier, and Entra group-based DB access.
2. **Microsoft Entra Privileged Identity Management (PIM):** Replace standing owner/bootstrap privileges on the operator running `bootstrap/setup.sh` with time-boxed, audited Just-In-Time (JIT) PIM role activation.
3. **Multi-Subscription Azure Landing Zones (CAF Alignment):** Promote separate `dev` → `staging` → `prod` subscriptions/management groups with isolated remote state accounts, Azure Policy-as-Code guardrails (mandatory tag policies, allowed locations/SKUs), and environment-specific approver teams.
4. **Private Networking for Remote State & Key Vault:** Disable public network access on the remote state Storage Account and Key Vault using Azure Private Endpoints consumed by ephemeral self-hosted or GitHub-hosted private-networked runners.
5. **Supply-Chain Hardening:** Pin all third-party GitHub Actions (`checkout`, `setup-terraform`, `azure/login`, `trivy-action`, `checkov-action`) to immutable full commit SHAs and upload Trivy/Checkov SARIF outputs natively to the GitHub **Security → Code scanning** tab.
6. **Artifact-Backed Saved Plans (`terraform plan -out=tfplan`):** On a private enterprise repository, save the reviewed binary plan during PR/merge planning (`terraform plan -out=tfplan`), upload it as a short-lived encrypted artifact, and execute `terraform apply tfplan` so deployment applies the *exact* resource graph approved by reviewers (eliminating TOCTOU drift between review and apply). Intentionally omitted on this public repository so non-ephemeral resource metadata inside `.tfplan` files is never exposed as a downloadable workflow artifact.
