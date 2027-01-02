# Plan-time tests for the policies of whoever publishes and subscribes, with each kind of key that a topic can
# have. The aws provider is mocked, so no credentials and no cloud calls are needed:
#   terraform init -backend=false && terraform test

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
}

run "publish_under_a_key_of_your_own" {
  command = plan

  variables {
    sns_topics         = { alerts = {} }
    kms_master_key_ids = { alerts = "arn:aws:kms:eu-west-2:111122223333:key/1234abcd-12ab-34cd-56ef-1234567890ab" }
  }

  assert {
    condition = output.publish_policy_json == jsonencode({ Version = "2012-10-17", Statement = [
      { Sid = "PublishMessages", Effect = "Allow", Action = ["sns:Publish"], Resource = ["arn:aws:sns:eu-west-2:111122223333:alerts"] },
      {
        Sid       = "EncryptMessages"
        Effect    = "Allow"
        Action    = ["kms:Decrypt", "kms:GenerateDataKey*"]
        Resource  = ["arn:aws:kms:eu-west-2:111122223333:key/1234abcd-12ab-34cd-56ef-1234567890ab"]
        Condition = { StringEquals = { "kms:ViaService" = "sns.eu-west-2.amazonaws.com" } }
      },
    ] })
    error_message = "The policy should let its holder publish to the topic, and use its key through SNS."
  }

  assert {
    condition     = output.publish_policy_json_by_topic == { alerts = output.publish_policy_json }
    error_message = "With one topic the two policies should be the same."
  }

  assert {
    condition = output.subscribe_policy_json_by_topic["alerts"] == jsonencode({ Version = "2012-10-17", Statement = [
      { Sid = "Subscribe", Effect = "Allow", Action = ["sns:Subscribe"], Resource = ["arn:aws:sns:eu-west-2:111122223333:alerts"] },
    ] })
    error_message = "The policy should let its holder subscribe to the topic, and nothing else."
  }
}

run "publish_under_an_alias" {
  command = plan

  variables {
    sns_topics = {
      name  = { kms_master_key_id = "alias/alerts" }
      other = { kms_master_key_id = "arn:aws:kms:eu-west-2:444455556666:alias/partner/alerts" }
    }
  }

  assert {
    condition = jsondecode(output.publish_policy_json_by_topic["name"]).Statement[1] == {
      Sid      = "EncryptMessagesByAlias"
      Effect   = "Allow"
      Action   = ["kms:Decrypt", "kms:GenerateDataKey*"]
      Resource = ["arn:aws:kms:eu-west-2:111122223333:key/*"]
      Condition = {
        StringEquals               = { "kms:ViaService" = "sns.eu-west-2.amazonaws.com" }
        "ForAnyValue:StringEquals" = { "kms:ResourceAliases" = ["alias/alerts"] }
      }
    }
    error_message = "A key that is given by alias should be allowed by its alias."
  }

  assert {
    condition     = jsondecode(output.publish_policy_json).Statement[1].Resource == ["arn:aws:kms:eu-west-2:111122223333:key/*", "arn:aws:kms:eu-west-2:444455556666:key/*"] && jsondecode(output.publish_policy_json).Statement[1].Condition["ForAnyValue:StringEquals"]["kms:ResourceAliases"] == ["alias/alerts", "alias/partner/alerts"]
    error_message = "An alias in another account should be looked for in that account."
  }
}

run "publish_under_every_kind_of_key" {
  command = plan

  variables {
    sns_topics = {
      by-id       = { kms_master_key_id = "1234abcd-12ab-34cd-56ef-1234567890ab" }
      by-arn      = { kms_master_key_id = "arn:aws:kms:eu-west-2:111122223333:key/1234abcd-12ab-34cd-56ef-1234567890ab" }
      managed     = { kms_master_key_id = "alias/aws/sns" }
      unencrypted = { kms_master_key_id = "" }
      orders      = { kms_master_key_id = "", fifo_topic = true }
    }
  }

  expect_failures = [check.topics_are_encrypted, check.topics_have_a_key_of_their_own]

  assert {
    condition     = jsondecode(output.publish_policy_json).Statement[*].Sid == ["PublishMessages", "EncryptMessages"] && jsondecode(output.publish_policy_json).Statement[1].Resource == ["arn:aws:kms:eu-west-2:111122223333:key/1234abcd-12ab-34cd-56ef-1234567890ab"]
    error_message = "A key given by id should be the same one as by ARN, and named once."
  }

  assert {
    condition     = jsondecode(output.publish_policy_json).Statement[0].Resource == [for name in ["by-arn", "by-id", "managed", "orders.fifo", "unencrypted"] : "arn:aws:sns:eu-west-2:111122223333:${name}"]
    error_message = "The policy should have every topic, a FIFO one by its name in AWS."
  }

  assert {
    condition     = alltrue([for name in ["managed", "unencrypted", "orders"] : length(jsondecode(output.publish_policy_json_by_topic[name]).Statement) == 1])
    error_message = "A topic with no key of its own should need nothing more than sns:Publish."
  }
}

run "no_policy_without_topics" {
  command = plan

  variables {
    sns_topics = {}
  }

  expect_failures = [check.has_sns_topics]

  assert {
    condition     = output.publish_policy_json == null && length(output.publish_policy_json_by_topic) == 0 && length(output.subscribe_policy_json_by_topic) == 0
    error_message = "With no topics there should be no policy."
  }
}
