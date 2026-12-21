# BudgetTracker Infrastructure (Terraform)

Terraform that adds **monitoring, cost controls and CI/CD guardrails** around a live serverless app, without touching the app itself.

BudgetTracker is a personal finance app running on AWS Lambda, deployed with [SST](https://sst.dev). SST owns the application. This repo sits around it: it reads the SST-managed functions through read-only data sources and creates only new resources for alerting and governance.

## Status

| Component | Status |
|---|---|
| Remote state bootstrap (S3, versioned, encrypted, native locking) | ✅ Applied |
| Lambda monitoring module (errors, throttles, p95 duration → SNS email) | ✅ Applied 2026-11-02 (alert path tested 2026-12-21) |
| AWS Budgets module (zero-spend alert) | ✅ Applied 2026-11-02 |
| `dev` environment wiring the modules (S3 backend, native locking) | ✅ Applied 2026-11-02 |
| GitHub OIDC provider + least-privilege plan/apply roles | ✅ Applied 2026-12-21 (from `bootstrap/`) |
| GitHub Actions CI/CD (PR checks, gated apply, Dependabot) | ✅ Applied 2026-12-21 (CI and deploy verified on PR #2) |

## Architecture

```mermaid
flowchart LR
    subgraph GH["GitHub"]
        PR["Pull request<br/>fmt · validate · tflint · checkov · plan"]
        MAIN["Merge to main<br/>plan, then apply after manual approval<br/>(production environment)"]
    end

    subgraph AWS["AWS account (eu-west-1)"]
        OIDC["IAM OIDC provider<br/>plan role (read-only)<br/>apply role (environment-gated)"]
        STATE[("S3 state bucket<br/>versioned · encrypted<br/>native lockfile")]

        subgraph SST["Managed by SST (read-only here)"]
            L1["Api Lambda"]
            L2["RecurringExpenseCron Lambda"]
            L3["FxRateRefreshCron Lambda"]
        end

        subgraph TF["Created by this repo"]
            CW["CloudWatch alarms<br/>errors · throttles · p95 duration"]
            SNS["SNS alerts topic"]
            BUD["AWS Budgets<br/>zero-spend alert"]
        end
    end

    EMAIL(["Email"])

    PR -- "OIDC token, no keys" --> OIDC
    MAIN -- "OIDC token, no keys" --> OIDC
    OIDC -- "read/write state" --> STATE
    SST -. "data source lookup" .-> CW
    CW --> SNS --> EMAIL
    BUD --> EMAIL
```

## Terraform skills shown

| Skill | Where |
|---|---|
| Bootstrapping remote state (the chicken-and-egg problem) | [`bootstrap/`](bootstrap/) |
| S3 native state locking (`use_lockfile`), replacing DynamoDB locking (deprecated in Terraform 1.11) | [`bootstrap/versions.tf`](bootstrap/versions.tf) |
| Hardened S3: versioning, SSE, public access block, ACLs disabled, TLS-only bucket policy, lifecycle expiry | [`bootstrap/main.tf`](bootstrap/main.tf) |
| `prevent_destroy` on critical resources | [`bootstrap/main.tf`](bootstrap/main.tf) |
| Reusable modules with typed, validated inputs and `sensitive` variables | [`modules/lambda-monitoring/variables.tf`](modules/lambda-monitoring/variables.tf) |
| `for_each` over a map with stable keys, so renaming an upstream resource updates in place and nothing is recreated | [`modules/lambda-monitoring/alarms.tf`](modules/lambda-monitoring/alarms.tf) |
| Data sources to reference resources owned by another tool, without importing them | [`modules/lambda-monitoring/main.tf`](modules/lambda-monitoring/main.tf) |
| Derived values (alarm threshold computed from each function's own timeout) | [`modules/lambda-monitoring/alarms.tf`](modules/lambda-monitoring/alarms.tf) |
| Least-privilege resource policies with confused-deputy protection (`aws:SourceAccount`) | [`modules/lambda-monitoring/main.tf`](modules/lambda-monitoring/main.tf) |
| Policy-as-code scanning with documented, justified `checkov` skips | inline `#checkov:skip` comments |
| Version pinning: exact range in roots, minimum only in modules, committed `.terraform.lock.hcl` | `versions.tf` files |
| Partial backend configuration, so the bucket name is never committed | [`environments/dev/versions.tf`](environments/dev/versions.tf) |
| GitHub OIDC federation: no long-lived AWS keys anywhere | [`bootstrap/github-oidc.tf`](bootstrap/github-oidc.tf) |
| Trust policies pinned to exact `sub` claims (PRs, `main`, one GitHub environment), in GitHub's immutable ID-based format | [`bootstrap/github-oidc.tf`](bootstrap/github-oidc.tf) |
| Split plan/apply roles, scoped by name prefix and state key; no IAM or Lambda write access | [`bootstrap/github-oidc.tf`](bootstrap/github-oidc.tf) |
| CI pipeline: `fmt`, `validate` matrix, `tflint`, `checkov`, then plan on PRs | [`.github/workflows/ci.yml`](.github/workflows/ci.yml) |
| Gated deploy: `-detailed-exitcode` skips the approval when nothing changes; no overlapping applies | [`.github/workflows/deploy.yml`](.github/workflows/deploy.yml) |
| Supply-chain hygiene: Actions pinned to commit SHAs, `persist-credentials: false`, per-job `permissions` | [`.github/workflows/`](.github/workflows/) |
| Automated provider and Action updates | [`.github/dependabot.yml`](.github/dependabot.yml) |
| Shared lint rules with the AWS ruleset | [`.tflint.hcl`](.tflint.hcl) |

## Key decisions and trade-offs

| Decision | Why | Trade-off accepted |
|---|---|---|
| **Terraform wraps SST, never manages it** | One owner per resource. Two IaC tools managing the same resource fight each other and cause drift. | Terraform can't fix app config; it can only observe it. |
| **S3 native locking over DynamoDB** | GA since Terraform 1.11, no extra table or IAM, $0. DynamoDB locking is deprecated. | Requires Terraform ≥ 1.11. |
| **Bootstrap keeps local state** | The bucket can't hold its own state before it exists. | Losing the laptop file means re-adopting the bucket with `terraform import`. The bucket and all app state stay safe. |
| **SSE-S3 instead of a customer-managed KMS key** | Saves $1/month per key on a free-tier project. | No key-level access control or CloudTrail key-usage audit. |
| **Error count ≥ 1 instead of error rate** | A rate alarm uses two metrics, which pushes the alarm count past the 10 in the free tier. At personal-app traffic every error matters. | Would be too noisy at high traffic, where a rate is the right signal. |
| **p95 duration at 80% of timeout** | Warns before requests actually time out, and follows timeout changes automatically. | Measures tail latency only. |
| **1-of-1 evaluation, missing data = not breaching** | The cron functions run once a day, so multi-period rules would never fire. | A single slow period can alert. |
| **Unencrypted SNS topic** | CloudWatch can't publish to topics using the AWS-managed SNS key. A customer-managed key costs money. | Alert text (alarm names, states) is not sensitive. |
| **CI roles live in `bootstrap/`, applied by a human** | CI can never widen its own permissions. | Changing CI permissions needs a local apply. |
| **Separate plan and apply roles** | PRs only ever get read-only credentials. The apply role trusts only jobs in the `production` environment, which requires a reviewer. | Two roles and two secrets to manage. |
| **Trust policies match the immutable `sub` format** | This repo uses GitHub's immutable subject claims, so tokens carry `repo:<owner>@<owner-id>/<repo>@<repo-id>:...`. Matching the IDs means a renamed or re-created repo with the same name can never assume the roles. | The prefix is set in `github_sub_claim_prefix` and must be read from GitHub, not derived from `owner/repo`. |
| **Plans run with `-lock=false`** | Keeps the plan role fully read-only, not even able to write a lock file. | A PR plan can race an apply; it's informational only. |
| **Apply re-plans instead of using a saved plan artifact** | A plan file would embed the alert email and function names in a downloadable artifact on a public repo. | What is applied can differ from what the plan job showed if state moved in between. |
| **Dependabot PRs skip the AWS plan** | Dependabot runs get no Actions secrets, and giving dependency updates AWS credentials would run unreviewed code with them. | Provider bumps get no PR plan; they are planned on `main`, and any change waits for approval. |
| **Function names and account ID masked in logs** | The repo is public, so its Actions logs are too. | Logs are harder to read. |

## Repository layout

```
bootstrap/                  One-off, local state: state bucket, GitHub OIDC provider, CI roles
modules/
  lambda-monitoring/        CloudWatch alarms + SNS email alerts for existing Lambdas
  budgets/                  AWS Budgets zero-spend cost alert
environments/
  dev/                      Wires the modules together, S3 backend
.github/
  workflows/ci.yml          PR and main checks: fmt, validate, tflint, checkov, plan
  workflows/deploy.yml      On merge to main: plan, then approval-gated apply
  dependabot.yml            Weekly provider and Action updates
.tflint.hcl                 Lint config shared by every root and module
```

## How to run

Prerequisites: Terraform ≥ 1.11 and AWS credentials (this project uses an SSO profile).

```bash
# 1. One-off: create the state bucket
cd bootstrap
cp terraform.tfvars.example terraform.tfvars
terraform init
terraform plan -out=bootstrap.tfplan
terraform apply bootstrap.tfplan   # note the state_bucket_name and github_*_role_arn outputs

# 2. Environment
cd ../environments/dev
cp terraform.tfvars.example terraform.tfvars   # fill in function names and alert email
cp backend.hcl.example backend.hcl             # set bucket to state_bucket_name
terraform init -backend-config=backend.hcl
terraform plan -out=dev.tfplan
terraform apply dev.tfplan
```

After the first apply, confirm the SNS subscription from the email AWS sends. Alerts are not delivered until you do.

### CI/CD setup

1. Before applying `bootstrap/`, check the subject prefix of the repo's OIDC tokens and set `github_sub_claim_prefix` to it:

   ```bash
   gh api repos/<owner>/<repo>/actions/oidc/customization/sub --jq .sub_claim_prefix
   ```

   With immutable subject claims it looks like `repo:<owner>@<owner-id>/<repo>@<repo-id>`; otherwise it is `repo:<owner>/<repo>`. A wrong prefix makes the AWS step fail with `Not authorized to perform sts:AssumeRoleWithWebIdentity`.
2. Create a GitHub environment named `production` with yourself as a required reviewer, limited to the `main` branch.
3. Add these secrets (values come from the bootstrap outputs and your `terraform.tfvars`):

| Secret | Scope | Value |
|---|---|---|
| `AWS_PLAN_ROLE_ARN` | Repository | `github_plan_role_arn` output |
| `AWS_APPLY_ROLE_ARN` | `production` environment | `github_apply_role_arn` output |
| `TF_STATE_BUCKET` | Repository | `state_bucket_name` output |
| `ALERT_EMAIL` | Repository | Alert email address |
| `LAMBDA_FUNCTIONS` | Repository | JSON map, e.g. `{"api":"budgettracker-dev-ApiFunction-...", ...}` |

Pull requests then run the checks and a read-only plan. A merge to `main` that changes `environments/` or `modules/` plans again and, if there are changes, waits for approval before applying.

## Cost

Designed to run at **≈ $0/month**:

| Item | Free-tier allowance | Used |
|---|---|---|
| CloudWatch standard alarms | 10 alarm metrics | 9 |
| SNS email notifications | 1,000 / month | A handful |
| AWS Budgets | Budgets without actions are free | 1 |
| S3 state storage | Kilobytes | < $0.01 |
| IAM OIDC provider and roles | IAM is free | 1 provider, 2 roles |
| GitHub Actions | Free for public repos | — |

## What this project deliberately does not do

- **Manage the application.** No Lambda, API or IAM changes to SST resources, and no `terraform import` of them.
- **Dashboards, tracing or log analytics.** Alarms answer "is something wrong"; deeper observability is out of scope.
- **Multiple environments.** Only `dev` is wired up, because that's the stage the app actually uses. The module layout supports adding more.
- **Customer-managed KMS keys, cross-region replication or access logging.** Each one is a deliberate cost trade-off, documented next to the code.
- **Commit any account IDs, ARNs or emails.** Real values live in git-ignored `terraform.tfvars` and GitHub secrets.
