locals {
  region = lookup(var.regions, var.loc, "eu-west-2")
}

# Minimal call: one topic, required inputs only. It is encrypted with the AWS managed key, takes
# messages over TLS only, from the identities of this account, and signs what it sends with SHA256.
# The environment comes from the Terraform workspace (terraform.workspace), not a variable.
module "sns_topic" {
  source = "../../"

  sns_topics = {
    "sns-${var.short}-${var.loc}-${terraform.workspace}-min-001" = {}
  }
}
