# GitHub Actions authenticates to AWS with short-lived OIDC tokens, so no
# long-lived access keys exist anywhere. These roles live in bootstrap (local
# state, applied by a human) so CI can never widen its own permissions.

data "aws_caller_identity" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
  oidc_host  = "token.actions.githubusercontent.com"

  # Everything CI may read or change is named with this prefix.
  managed_prefix = var.ci_managed_name_prefix

  # Subject prefix of this repo's OIDC tokens (see var.github_sub_claim_prefix).
  sub_prefix = var.github_sub_claim_prefix
  state_key  = "${var.ci_state_key_prefix}terraform.tfstate"

  managed_arns = {
    alarms    = "arn:aws:cloudwatch:${var.region}:${local.account_id}:alarm:${local.managed_prefix}-*"
    topics    = "arn:aws:sns:${var.region}:${local.account_id}:${local.managed_prefix}-*"
    budgets   = "arn:aws:budgets::${local.account_id}:budget/${local.managed_prefix}-*"
    functions = "arn:aws:lambda:${var.region}:${local.account_id}:function:${local.managed_prefix}-*"
  }
}

resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://${local.oidc_host}"
  client_id_list = ["sts.amazonaws.com"]
  # No thumbprint_list: AWS verifies GitHub's certificate against its own
  # trusted CA store for this provider.
}

# ---------------------------------------------------------------------------
# Trust policies
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "plan_trust" {
  statement {
    sid     = "GitHubPlanFromPullRequestsAndMain"
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:aud"
      values   = ["sts.amazonaws.com"]
    }

    # Exact subjects only: PRs from branches of this repo and pushes to main.
    # Fork PRs never receive an OIDC token, so they cannot assume this role.
    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:sub"
      values = [
        "${local.sub_prefix}:pull_request",
        "${local.sub_prefix}:ref:refs/heads/main",
      ]
    }
  }
}

data "aws_iam_policy_document" "apply_trust" {
  statement {
    sid     = "GitHubApplyFromProductionEnvironment"
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:aud"
      values   = ["sts.amazonaws.com"]
    }

    # Only a job running in the GitHub environment, which requires a manual
    # approval, gets a token with this subject.
    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:sub"
      values   = ["${local.sub_prefix}:environment:${var.github_environment}"]
    }
  }
}

# ---------------------------------------------------------------------------
# Permissions
# ---------------------------------------------------------------------------

# Read-only: everything `terraform plan` needs to refresh the dev resources.
# Plans run with -lock=false, so this role never writes, not even a lock file.
data "aws_iam_policy_document" "plan" {
  statement {
    sid       = "ListStateBucket"
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.state.arn]
  }

  statement {
    sid       = "ReadState"
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.state.arn}/${local.state_key}"]
  }

  statement {
    sid = "ReadManagedResources"
    actions = [
      "cloudwatch:DescribeAlarms",
      "cloudwatch:ListTagsForResource",
      "sns:GetTopicAttributes",
      "sns:GetSubscriptionAttributes",
      "sns:ListSubscriptionsByTopic",
      "sns:ListTagsForResource",
      "budgets:ViewBudget",
      "budgets:ListTagsForResource",
    ]
    resources = [
      local.managed_arns.alarms,
      local.managed_arns.topics,
      local.managed_arns.budgets,
    ]
  }

  # Data-source lookups of the SST functions. GetFunction also returns
  # environment variables, so it is limited to the dev functions.
  statement {
    sid = "ReadMonitoredFunctions"
    actions = [
      "lambda:GetFunction",
      "lambda:GetFunctionCodeSigningConfig",
      "lambda:ListVersionsByFunction",
    ]
    resources = [local.managed_arns.functions]
  }
}

# Create/update/delete of the dev monitoring resources plus state read/write
# and locking. No IAM, no Lambda writes: CI cannot touch the app itself.
data "aws_iam_policy_document" "apply" {
  source_policy_documents = [data.aws_iam_policy_document.plan.json]

  # use_lockfile writes <key>.tflock next to the state and deletes it after.
  statement {
    sid     = "WriteStateAndLock"
    actions = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = [
      "${aws_s3_bucket.state.arn}/${local.state_key}",
      "${aws_s3_bucket.state.arn}/${local.state_key}.tflock",
    ]
  }

  statement {
    sid = "ManageAlarms"
    actions = [
      "cloudwatch:PutMetricAlarm",
      "cloudwatch:DeleteAlarms",
      "cloudwatch:TagResource",
      "cloudwatch:UntagResource",
    ]
    resources = [local.managed_arns.alarms]
  }

  statement {
    sid = "ManageAlertTopic"
    actions = [
      "sns:CreateTopic",
      "sns:DeleteTopic",
      "sns:SetTopicAttributes",
      "sns:Subscribe",
      "sns:Unsubscribe",
      "sns:SetSubscriptionAttributes",
      "sns:TagResource",
      "sns:UntagResource",
    ]
    resources = [local.managed_arns.topics]
  }

  statement {
    sid = "ManageBudget"
    actions = [
      "budgets:ModifyBudget",
      "budgets:TagResource",
      "budgets:UntagResource",
    ]
    resources = [local.managed_arns.budgets]
  }
}

# ---------------------------------------------------------------------------
# Roles
# ---------------------------------------------------------------------------

resource "aws_iam_role" "plan" {
  name                 = "${var.ci_role_name_prefix}-plan"
  description          = "GitHub Actions read-only terraform plan for ${var.github_repository}"
  assume_role_policy   = data.aws_iam_policy_document.plan_trust.json
  max_session_duration = 3600
}

resource "aws_iam_role_policy" "plan" {
  name   = "terraform-plan"
  role   = aws_iam_role.plan.id
  policy = data.aws_iam_policy_document.plan.json
}

resource "aws_iam_role" "apply" {
  name                 = "${var.ci_role_name_prefix}-apply"
  description          = "GitHub Actions terraform apply for ${var.github_repository}, gated by the ${var.github_environment} environment"
  assume_role_policy   = data.aws_iam_policy_document.apply_trust.json
  max_session_duration = 3600
}

resource "aws_iam_role_policy" "apply" {
  name   = "terraform-apply"
  role   = aws_iam_role.apply.id
  policy = data.aws_iam_policy_document.apply.json
}
