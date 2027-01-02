# A caller of the module whose references are not known until apply: the key, the role and the policy are made
# in the same run, and so are the log groups and a publisher that take the module's own outputs. The provider
# is declared here so that the mocked one is passed down.
terraform {
  required_version = ">= 1.17.0, < 2.0.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.67.0, < 7.0.0"
    }
  }
}

resource "aws_kms_key" "this" {
  description         = "The key of the topics."
  enable_key_rotation = true
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      for s in flatten(values(module.sns_topic.kms_key_policy_statements)) : {
        Sid       = s.sid
        Effect    = s.effect
        Action    = s.actions
        Resource  = s.resources
        Principal = { for p in s.principals : p.type => p.identifiers }
        Condition = { for c in s.conditions : c.test => { (c.variable) = c.values } }
      }
    ]
  })
}

resource "aws_iam_role" "brought" {
  name_prefix        = "role-ldo-tst-"
  assume_role_policy = jsonencode({ Version = "2012-10-17", Statement = [] })
}

resource "aws_iam_policy" "this" {
  name_prefix = "policy-ldo-tst-"
  policy      = jsonencode({ Version = "2012-10-17", Statement = [] })
}

# The log groups of the first topic, by the names that SNS uses.
resource "aws_cloudwatch_log_group" "this" {
  for_each = toset(module.sns_topic.delivery_status_log_group_names["makes"])

  name              = each.key
  retention_in_days = 30
}

resource "aws_iam_role_policy" "publisher" {
  name   = "publish"
  role   = aws_iam_role.brought.id
  policy = module.sns_topic.publish_policy_json_by_topic["makes"]
}

module "sns_topic" {
  source = "../../"

  sns_topics = {
    makes = {
      delivery_status_logging          = { sqs = {} }
      delivery_status_log_groups_exist = true
      role                             = { policy_arns = [aws_iam_policy.this.arn] }
    }

    brings = {
      delivery_status_logging = { sqs = { failure_feedback_role_arn = aws_iam_role.brought.arn } }
      role                    = { create = false }
    }
  }

  kms_master_key_ids = {
    brings = aws_kms_key.this.arn
    makes  = aws_kms_key.this.arn
  }
}

output "log_group_names" {
  description = "The names of the log groups of the first topic."
  value       = sort([for g in aws_cloudwatch_log_group.this : g.name])
}

output "publisher_policy" {
  description = "The policy of the role that publishes to the first topic."
  value       = aws_iam_role_policy.publisher.policy
}

output "role_arns" {
  description = "The module's role_arns output."
  value       = module.sns_topic.role_arns
}

output "role_names" {
  description = "The module's role_names output."
  value       = module.sns_topic.role_names
}

output "sns_topics" {
  description = "The module's sns_topics output."
  value       = module.sns_topic.sns_topics
}
