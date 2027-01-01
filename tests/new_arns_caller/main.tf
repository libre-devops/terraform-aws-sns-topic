# Test helper, not part of the module: a caller that makes a key, a queue, a function and a bucket in
# the same apply as the topics. The key and the queue are made from this module's outputs, and given
# back to it. terraform_data stands in for them, because its output is not known until apply. Used by
# tests/new_arns.tftest.hcl.

terraform {
  required_version = ">= 1.17.0, < 2.0.0"

  # Declared here so that the test's mocked provider is the one used. Without it Terraform starts
  # the real provider, which looks for credentials.
  required_providers {
    aws = {
      source = "hashicorp/aws"
    }
  }
}

resource "terraform_data" "bucket" {
  input = "arn:aws:s3:::s3-ldo-euw2-tst-uploads"
}

resource "terraform_data" "function" {
  input = "arn:aws:lambda:eu-west-2:111122223333:function:lambda-ldo-euw2-tst-uploads"
}

resource "terraform_data" "key" {
  input            = "arn:aws:kms:eu-west-2:111122223333:key/1234abcd-12ab-34cd-56ef-1234567890ab"
  triggers_replace = module.sns_topic.kms_key_policy_statements
}

resource "terraform_data" "policy" {
  input = jsonencode({
    Version   = "2012-10-17"
    Statement = { Sid = "Partner", Effect = "Allow", Principal = { AWS = "arn:aws:iam::444455556666:root" }, Action = "sns:Publish", Resource = "arn:aws:sns:eu-west-2:111122223333:sns-ldo-euw2-tst-own" }
  })
}

resource "terraform_data" "queue" {
  input            = "arn:aws:sqs:eu-west-2:111122223333:sqs-ldo-euw2-tst-uploads"
  triggers_replace = module.sns_topic.queue_policy_statements
}

module "sns_topic" {
  source = "../../"

  sns_topics = {
    "sns-ldo-euw2-tst-uploads" = {
      policy_statements = {
        Uploads = {
          services    = ["s3.amazonaws.com"]
          source_arns = [terraform_data.bucket.output]
        }
      }

      # A value in it is not known at plan. The JSON itself is known to be there.
      data_protection_policy = jsonencode({
        Name      = "protect-uploads"
        Version   = "2021-06-01"
        Statement = [{ Sid = terraform_data.bucket.output }]
      })

      subscriptions = {
        function = { protocol = "lambda", endpoint = terraform_data.function.output }
      }
    }

    # The whole policy is not known at plan, as that of an aws_iam_policy_document may not be.
    "sns-ldo-euw2-tst-own" = {
      policy = terraform_data.policy.output
    }
  }

  kms_master_key_ids = {
    "sns-ldo-euw2-tst-own"     = terraform_data.key.output
    "sns-ldo-euw2-tst-uploads" = terraform_data.key.output
  }

  subscriptions = {
    "sns-ldo-euw2-tst-uploads" = {
      queue = {
        protocol              = "sqs"
        endpoint              = terraform_data.queue.output
        dead_letter_queue_arn = terraform_data.queue.output
      }
    }
  }
}

output "policies" {
  value = module.sns_topic.policies
}

output "sns_topics" {
  value = module.sns_topic.sns_topics
}

output "subscription_arns" {
  value = module.sns_topic.subscription_arns
}
