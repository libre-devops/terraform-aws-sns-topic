# A topic that is made in the same apply as the key, the queues and the bucket it is given, whose ARNs
# are not known at plan. The aws provider is mocked, so the apply makes nothing and calls nothing.

mock_provider "aws" {
  mock_data "aws_partition" {
    defaults = {
      partition = "aws"
    }
  }

  mock_data "aws_region" {
    defaults = {
      region = "eu-west-2"
    }
  }

  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "111122223333"
    }
  }

  mock_resource "aws_sns_topic" {
    defaults = {
      arn = "arn:aws:sns:eu-west-2:111122223333:mocked"
    }
  }

  mock_resource "aws_sns_topic_subscription" {
    defaults = {
      arn = "arn:aws:sns:eu-west-2:111122223333:mocked:1234abcd-12ab-34cd-56ef-1234567890ab"
    }
  }
}

# An apply, because the ARNs are not known at plan. It fails at its own plan if the module needs them
# before that, and as a cycle if an output that the key and the queues take waits for either.
run "arns_made_in_the_same_apply" {
  command = apply

  module {
    source = "./tests/new_arns_caller"
  }

  assert {
    condition     = output.sns_topics["sns-ldo-euw2-tst-uploads"].kms_master_key_id == "arn:aws:kms:eu-west-2:111122223333:key/1234abcd-12ab-34cd-56ef-1234567890ab"
    error_message = "The topic should have the key that was made from its own key policy statements."
  }

  assert {
    condition     = jsondecode(output.policies["sns-ldo-euw2-tst-uploads"]).Statement[1].Condition.ArnLike["aws:SourceArn"] == ["arn:aws:s3:::s3-ldo-euw2-tst-uploads"]
    error_message = "The policy should name the bucket once its ARN is known."
  }

  assert {
    condition     = jsondecode(output.policies["sns-ldo-euw2-tst-own"]).Statement[*].Sid == ["DenyInsecureTransport", "Partner"]
    error_message = "A policy that is not known at plan should be used once it is, behind the TLS statement."
  }

  assert {
    condition     = keys(output.subscription_arns["sns-ldo-euw2-tst-uploads"]) == ["function", "queue"]
    error_message = "The topic should have the subscription of sns_topics and the one of subscriptions."
  }
}
