data "aws_caller_identity" "current" {}

locals {
  region = lookup(var.regions, var.loc, "eu-west-2")

  key_name   = "kms-${var.short}-${var.loc}-${terraform.workspace}-sns-min-001"
  topic_name = "sns-${var.short}-${var.loc}-${terraform.workspace}-min-001"
  role_name  = "role-${var.short}-${var.loc}-${terraform.workspace}-sns-min-001"

  # SNS chooses these names: a log group for the topic, and one below it for what failed.
  log_group_name = "sns/${local.region}/${data.aws_caller_identity.current.account_id}/${local.topic_name}"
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

# The log groups for the delivery status, made before SNS would make them with no retention.
module "log_groups" {
  source  = "libre-devops/cloudwatch-log-group/aws"
  version = "~> 6.0"

  log_groups = {
    (local.log_group_name)            = {}
    "${local.log_group_name}/Failure" = {}
  }
}

# The role that logs the delivery status. SNS is not documented as saying which account it acts for, so
# there is no condition on that.
module "iam_role" {
  source  = "libre-devops/iam-role/aws"
  version = "~> 6.0"

  roles = {
    (local.role_name) = {
      description = "Logs the delivery status of ${local.topic_name}."
      trust       = { services = ["sns.amazonaws.com"], source_account = false }

      inline_policies = {
        write-delivery-status = {
          statements = {
            WriteDeliveryStatus = {
              actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
              resources = [for arn in values(module.log_groups.arns) : "${arn}:*"]
            }
          }
        }
      }
    }
  }
}

# Minimal call: one topic that brings the role which logs each delivery to a queue that failed.
# role = { create = false } says that the module makes none. The environment comes from the Terraform
# workspace (terraform.workspace), not a variable.
module "sns_topic" {
  source = "../../"

  sns_topics = {
    (local.topic_name) = {
      delivery_status_logging = {
        sqs = { failure_feedback_role_arn = module.iam_role.arns[local.role_name] }
      }
      role = { create = false }
    }
  }

  # The key is made from this module's output, so it is given beside sns_topics.
  kms_master_key_ids = {
    (local.topic_name) = module.kms.arns[local.key_name]
  }
}
