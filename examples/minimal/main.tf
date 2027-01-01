locals {
  region = lookup(var.regions, var.loc, "eu-west-2")

  key_name   = "kms-${var.short}-${var.loc}-${terraform.workspace}-sns-min-001"
  topic_name = "sns-${var.short}-${var.loc}-${terraform.workspace}-min-001"
}

# The topic's key. Its policy is made from the topic module's output, and lets Amazon SNS use the key
# for this topic only.
module "kms" {
  source  = "libre-devops/kms-key/aws"
  version = "~> 6.0"

  kms_keys = {
    (local.key_name) = {
      policy_statements = module.sns_topic.kms_key_policy_statements[local.topic_name]
    }
  }
}

# Minimal call: one topic and its key, required inputs only. It takes messages over TLS only, from
# the identities of this account, and signs what it sends with SHA256. The environment comes from the
# Terraform workspace (terraform.workspace), not a variable.
module "sns_topic" {
  source = "../../"

  sns_topics = {
    (local.topic_name) = {}
  }

  # The key is made from this module's output, so it is given beside sns_topics.
  kms_master_key_ids = {
    (local.topic_name) = module.kms.arns[local.key_name]
  }
}
