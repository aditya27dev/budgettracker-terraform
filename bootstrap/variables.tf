variable "region" {
  description = "AWS region for the state bucket. Keep it in the same region as the infrastructure it describes."
  type        = string
  default     = "eu-west-1"
}

variable "bucket_prefix" {
  description = "Prefix for the state bucket name. A random suffix is appended for global uniqueness."
  type        = string
  default     = "budgettracker-tfstate"

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9-]{2,45}$", var.bucket_prefix))
    error_message = "bucket_prefix must be 3-46 chars of lowercase letters, digits and hyphens (S3 naming rules, leaving room for the suffix)."
  }
}

variable "noncurrent_version_retention_days" {
  description = "Days to keep previous state versions before S3 deletes them."
  type        = number
  default     = 90

  validation {
    condition     = var.noncurrent_version_retention_days >= 1
    error_message = "Retention must be at least 1 day."
  }
}

variable "github_repository" {
  description = "GitHub owner/repo allowed to assume the CI roles. Must match exactly."
  type        = string
  default     = "aditya27dev/budgettracker-terraform"

  validation {
    condition     = can(regex("^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$", var.github_repository))
    error_message = "github_repository must be in owner/repo form."
  }
}

variable "github_sub_claim_prefix" {
  description = "Prefix of the sub claim in this repo's GitHub OIDC tokens. The repo uses immutable subject claims, which embed the owner and repo IDs. Read it with: gh api repos/OWNER/REPO/actions/oidc/customization/sub"
  type        = string
  default     = "repo:aditya27dev@25629063/budgettracker-terraform@1422183023"

  validation {
    condition     = can(regex("^repo:[^:]+$", var.github_sub_claim_prefix))
    error_message = "github_sub_claim_prefix must look like repo:<owner>[@id]/<repo>[@id], with no trailing colon."
  }
}

variable "github_environment" {
  description = "GitHub environment (with required reviewers) whose jobs may assume the apply role."
  type        = string
  default     = "production"
}

variable "ci_role_name_prefix" {
  description = "Prefix for the CI IAM role names."
  type        = string
  default     = "budgettracker-github-actions"
}

variable "ci_managed_name_prefix" {
  description = "Name prefix of the resources CI may read and manage (the dev environment's name_prefix)."
  type        = string
  default     = "budgettracker-dev"
}

variable "ci_state_key_prefix" {
  description = "State key prefix of the environment CI manages, matching its backend key."
  type        = string
  default     = "dev/"
}
