# Shared by every root and module via `tflint --recursive`.
config {
  call_module_type = "local"
}

# Naming, unused declarations, missing types/descriptions, pinned versions.
plugin "terraform" {
  enabled = true
  preset  = "recommended"
}

# Invalid instance types, regions, alarm settings and other AWS-specific mistakes.
plugin "aws" {
  enabled = true
  version = "0.50.0"
  source  = "github.com/terraform-linters/tflint-ruleset-aws"
}
