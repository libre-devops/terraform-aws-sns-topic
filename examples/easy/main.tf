locals {
  region = lookup(var.regions, var.loc, "eu-west-2")

  key_name   = "kms-${var.short}-${var.loc}-${terraform.workspace}-sns-easy-001"
  topic_name = "sns-${var.short}-${var.loc}-${terraform.workspace}-easy-001"
}

module "tags" {
  source  = "libre-devops/tags/aws"
  version = "~> 6.0"

  environment = "prd"
  cost_centre = "1888/67"
  owner       = "platform@example.com"

  deployed_branch = var.deployed_branch
  deployed_repo   = var.deployed_repo

  additional_tags = {
    Application = "terraform-aws-sns-topic"
    ManagedBy   = "Terraform"
  }
}

# The topic's key. Its policy is the topic module's own statements, which let Amazon SNS use the key for this
# topic only.
module "kms" {
  source  = "libre-devops/kms-key/aws"
  version = "~> 6.0"

  region = local.region
  tags   = module.tags.tags

  kms_keys = {
    (local.key_name) = {
      policy_statements = module.sns_topic.kms_key_policy_statements[local.topic_name]
    }
  }
}

# Easy call: a name for the topic, and its key. It takes messages over TLS only, from the identities of this
# account, and signs what it sends with SHA256. The environment comes from the Terraform workspace
# (terraform.workspace), not a variable.
module "sns_topic" {
  source = "../../"

  region = local.region
  tags   = module.tags.tags

  sns_topics = {
    (local.topic_name) = {}
  }

  # The key is made from this module's output, so it is given beside sns_topics.
  kms_master_key_ids = {
    (local.topic_name) = module.kms.arns[local.key_name]
  }
}
