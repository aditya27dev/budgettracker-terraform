output "state_bucket_name" {
  description = "Name of the remote state bucket. Use it as `bucket` in environments/*/backend config."
  value       = aws_s3_bucket.state.bucket
}

output "region" {
  description = "Region the state bucket lives in."
  value       = var.region
}

output "github_plan_role_arn" {
  description = "Role for read-only plans. Store as the AWS_PLAN_ROLE_ARN repository secret."
  value       = aws_iam_role.plan.arn
}

output "github_apply_role_arn" {
  description = "Role for applies. Store as the AWS_APPLY_ROLE_ARN secret of the production environment."
  value       = aws_iam_role.apply.arn
}
