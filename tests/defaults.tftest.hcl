# Plan-time tests for the module. The aws provider is mocked, so no credentials and no cloud calls
# are needed:
#   terraform init -backend=false && terraform test

# The values below are known at plan, so that a test can follow them to the policies and outputs.
mock_provider "aws" {
  override_during = plan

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
      id  = "arn:aws:sns:eu-west-2:111122223333:mocked"
    }
  }

  mock_resource "aws_sns_topic_subscription" {
    defaults = {
      arn = "arn:aws:sns:eu-west-2:111122223333:mocked:1234abcd-12ab-34cd-56ef-1234567890ab"
    }
  }
}

# The key is given beside the topic, as one that is made in the same apply is. A run with other topics,
# or with a key on the topic, gives kms_master_key_ids of its own.
variables {
  sns_topics = {
    "sns-ldo-euw2-tst-alerts" = {}
  }

  kms_master_key_ids = {
    "sns-ldo-euw2-tst-alerts" = "alias/alerts"
  }
}

# What the module builds from the required inputs: a name and a key.
run "secure_defaults" {
  command = plan

  assert {
    condition     = length(aws_sns_topic.this) == 1 && aws_sns_topic.this["sns-ldo-euw2-tst-alerts"].name == "sns-ldo-euw2-tst-alerts" && aws_sns_topic.this["sns-ldo-euw2-tst-alerts"].fifo_topic == false
    error_message = "The topic's name should be the map key, and the topic a standard one."
  }

  assert {
    condition     = aws_sns_topic.this["sns-ldo-euw2-tst-alerts"].kms_master_key_id == "alias/alerts"
    error_message = "A topic should be encrypted with the key it was given."
  }

  assert {
    condition     = aws_sns_topic.this["sns-ldo-euw2-tst-alerts"].signature_version == 2
    error_message = "A topic should sign with SHA256 by default."
  }

  assert {
    condition     = length(aws_sns_topic_subscription.this) == 0 && length(aws_sns_topic_data_protection_policy.this) == 0
    error_message = "A topic should have no subscription and no data protection policy by default."
  }
}

run "default_topic_policy_enforces_tls_and_nothing_else" {
  command = plan

  assert {
    condition = jsondecode(aws_sns_topic_policy.this["sns-ldo-euw2-tst-alerts"].policy) == {
      Version = "2012-10-17"
      Statement = [{
        Sid       = "DenyInsecureTransport"
        Effect    = "Deny"
        Principal = "*"
        Action    = "sns:Publish"
        Resource  = "arn:aws:sns:eu-west-2:111122223333:sns-ldo-euw2-tst-alerts"
        Condition = { Bool = { "aws:SecureTransport" = "false" } }
      }]
    }
    error_message = "The policy should deny what is published without TLS, and let nobody in."
  }
}

run "settings_pass_through" {
  command = plan

  variables {
    region             = "eu-west-1"
    kms_master_key_ids = {}
    sns_topics = {
      "sns-ldo-euw2-tst-alerts" = {
        display_name           = "Alerts"
        maximum_message_size   = 1048576
        signature_version      = 1
        tracing_config         = "Active"
        delivery_policy        = jsonencode({ http = { disableSubscriptionOverrides = true } })
        kms_master_key_id      = "arn:aws:kms:eu-west-2:111122223333:key/1234abcd-12ab-34cd-56ef-1234567890ab"
        data_protection_policy = jsonencode({ Name = "protect", Version = "2021-06-01", Statement = [] })
      }
    }
  }

  assert {
    condition = alltrue([
      for t in [aws_sns_topic.this["sns-ldo-euw2-tst-alerts"]] :
      t.display_name == "Alerts" && t.maximum_message_size == 1048576 && t.signature_version == 1 && t.tracing_config == "Active" &&
      jsondecode(t.delivery_policy).http.disableSubscriptionOverrides && t.kms_master_key_id == "arn:aws:kms:eu-west-2:111122223333:key/1234abcd-12ab-34cd-56ef-1234567890ab"
    ])
    error_message = "The settings of a topic should be the ones given."
  }

  assert {
    condition     = jsondecode(aws_sns_topic_data_protection_policy.this["sns-ldo-euw2-tst-alerts"].policy).Name == "protect"
    error_message = "The data protection policy should be the one given."
  }

  assert {
    condition     = alltrue([for r in [aws_sns_topic.this, aws_sns_topic_policy.this, aws_sns_topic_data_protection_policy.this] : r["sns-ldo-euw2-tst-alerts"].region == "eu-west-1"])
    error_message = "Every resource should be in the Region given."
  }
}

run "delivery_status_logging" {
  command = plan

  variables {
    sns_topics = {
      "sns-ldo-euw2-tst-alerts" = {
        role = { create = false }
        delivery_status_logging = {
          for family in ["application", "firehose", "http", "lambda", "sqs"] : family => {
            success_feedback_role_arn    = "arn:aws:iam::111122223333:role/${family}-success"
            success_feedback_sample_rate = length(family)
            failure_feedback_role_arn    = "arn:aws:iam::111122223333:role/${family}-failure"
          }
        }
      }
    }
  }

  assert {
    condition = alltrue([
      for t in [aws_sns_topic.this["sns-ldo-euw2-tst-alerts"]] :
      endswith(t.application_success_feedback_role_arn, "/application-success") && t.application_success_feedback_sample_rate == 11 && endswith(t.application_failure_feedback_role_arn, "/application-failure") &&
      endswith(t.firehose_success_feedback_role_arn, "/firehose-success") && t.firehose_success_feedback_sample_rate == 8 && endswith(t.firehose_failure_feedback_role_arn, "/firehose-failure") &&
      endswith(t.http_success_feedback_role_arn, "/http-success") && t.http_success_feedback_sample_rate == 4 && endswith(t.http_failure_feedback_role_arn, "/http-failure") &&
      endswith(t.lambda_success_feedback_role_arn, "/lambda-success") && t.lambda_success_feedback_sample_rate == 6 && endswith(t.lambda_failure_feedback_role_arn, "/lambda-failure") &&
      endswith(t.sqs_success_feedback_role_arn, "/sqs-success") && t.sqs_success_feedback_sample_rate == 3 && endswith(t.sqs_failure_feedback_role_arn, "/sqs-failure")
    ])
    error_message = "Each kind of endpoint should log with its own roles and its own rate."
  }
}

run "tags_are_merged" {
  command = plan

  variables {
    tags = { Environment = "tst", Owner = "platform" }
    sns_topics = {
      "sns-ldo-euw2-tst-alerts" = { tags = { Owner = "alerts" } }
    }
  }

  assert {
    condition     = aws_sns_topic.this["sns-ldo-euw2-tst-alerts"].tags == tomap({ Environment = "tst", Owner = "alerts" })
    error_message = "A topic's own tags should win over the module's."
  }
}

run "fifo_topics" {
  command = plan

  variables {
    kms_master_key_ids = { "sns-ldo-euw2-tst-orders.fifo" = "alias/orders", "sns-ldo-euw2-tst-stock" = "alias/orders" }
    sns_topics = {
      "sns-ldo-euw2-tst-orders.fifo" = {
        content_based_deduplication = true
        fifo_throughput_scope       = "MessageGroup"
        archive_policy              = jsonencode({ MessageRetentionPeriod = 30 })
      }
      "sns-ldo-euw2-tst-stock" = { fifo_topic = true }
    }
  }

  assert {
    condition     = alltrue([for t in values(aws_sns_topic.this) : t.fifo_topic]) && aws_sns_topic.this["sns-ldo-euw2-tst-orders.fifo"].name == "sns-ldo-euw2-tst-orders.fifo"
    error_message = "A name that ends in .fifo should make a FIFO topic, and so should fifo_topic = true."
  }

  assert {
    condition     = aws_sns_topic.this["sns-ldo-euw2-tst-stock"].name == "sns-ldo-euw2-tst-stock.fifo" && output.arns["sns-ldo-euw2-tst-stock"] == "arn:aws:sns:eu-west-2:111122223333:sns-ldo-euw2-tst-stock.fifo"
    error_message = "fifo_topic = true should add .fifo to the name, and to the ARN that the module writes."
  }

  assert {
    condition = alltrue([
      for t in [aws_sns_topic.this["sns-ldo-euw2-tst-orders.fifo"]] :
      t.content_based_deduplication && t.fifo_throughput_scope == "MessageGroup" && jsondecode(t.archive_policy).MessageRetentionPeriod == 30
    ])
    error_message = "The FIFO settings should be the ones given."
  }
}

run "statement_for_a_service" {
  command = plan

  variables {
    kms_master_key_ids = { "sns-ldo-euw2-tst-alerts" = "arn:aws:kms:eu-west-2:111122223333:key/1234abcd-12ab-34cd-56ef-1234567890ab" }
    sns_topics = {
      "sns-ldo-euw2-tst-alerts" = {
        policy_statements = {
          Alarms = {
            services    = ["cloudwatch.amazonaws.com"]
            source_arns = ["arn:aws:cloudwatch:eu-west-2:111122223333:alarm:*"]
          }
        }
      }
    }
  }

  assert {
    condition     = jsondecode(aws_sns_topic_policy.this["sns-ldo-euw2-tst-alerts"].policy).Statement[0].Sid == "DenyInsecureTransport"
    error_message = "The TLS statement should come first."
  }

  assert {
    condition = jsondecode(aws_sns_topic_policy.this["sns-ldo-euw2-tst-alerts"].policy).Statement[1] == {
      Sid       = "Alarms"
      Effect    = "Allow"
      Principal = { Service = ["cloudwatch.amazonaws.com"] }
      Action    = ["sns:Publish"]
      Resource  = "arn:aws:sns:eu-west-2:111122223333:sns-ldo-euw2-tst-alerts"
      Condition = {
        ArnLike      = { "aws:SourceArn" = ["arn:aws:cloudwatch:eu-west-2:111122223333:alarm:*"] }
        StringEquals = { "aws:SourceAccount" = ["111122223333"] }
      }
    }
    error_message = "The service should be held to the sources given and to this account."
  }
}

run "statement_for_a_service_and_principals_with_conditions" {
  command = plan

  variables {
    kms_master_key_ids = { "sns-ldo-euw2-tst-alerts" = "1234abcd-12ab-34cd-56ef-1234567890ab" }
    sns_topics = {
      "sns-ldo-euw2-tst-alerts" = {
        policy_statements = {
          Partner = {
            services        = ["s3.amazonaws.com"]
            aws_principals  = ["444455556666", "arn:aws:iam::444455556666:role/publisher"]
            source_accounts = ["444455556666"]
            actions         = ["sns:Publish", "sns:GetTopicAttributes"]
            conditions = [
              { test = "StringEquals", variable = "aws:SourceVpce", values = ["vpce-0123456789abcdef0"] },
              { test = "StringEquals", variable = "aws:PrincipalOrgID", values = ["o-a1b2c3d4e5"] },
            ]
          }
        }
      }
    }
  }

  assert {
    condition = jsondecode(aws_sns_topic_policy.this["sns-ldo-euw2-tst-alerts"].policy).Statement[1].Condition == {
      StringEquals = {
        "aws:PrincipalOrgID" = ["o-a1b2c3d4e5"]
        "aws:SourceAccount"  = ["444455556666"]
        "aws:SourceVpce"     = ["vpce-0123456789abcdef0"]
      }
    }
    error_message = "Conditions with one test should be together, and all of them kept."
  }

  assert {
    condition = jsondecode(aws_sns_topic_policy.this["sns-ldo-euw2-tst-alerts"].policy).Statement[2] == {
      Sid       = "PartnerPrincipals"
      Effect    = "Allow"
      Principal = { AWS = ["arn:aws:iam::444455556666:root", "arn:aws:iam::444455556666:role/publisher"] }
      Action    = ["sns:Publish", "sns:GetTopicAttributes"]
      Resource  = "arn:aws:sns:eu-west-2:111122223333:sns-ldo-euw2-tst-alerts"
      Condition = {
        StringEquals = {
          "aws:PrincipalOrgID" = ["o-a1b2c3d4e5"]
          "aws:SourceVpce"     = ["vpce-0123456789abcdef0"]
        }
      }
    }
    error_message = "The principals should have a statement of their own, without the source conditions, which they do not send."
  }
}

run "a_source_account_can_be_left_out" {
  command = plan

  variables {
    kms_master_key_ids = { "sns-ldo-euw2-tst-alerts" = "alias/alerts" }
    sns_topics = {
      "sns-ldo-euw2-tst-alerts" = {
        policy_statements = {
          Uploads = {
            services        = ["s3.amazonaws.com"]
            source_arns     = ["arn:aws:s3:::uploads"]
            source_accounts = []
          }
        }
      }
    }
  }

  assert {
    condition     = jsondecode(aws_sns_topic_policy.this["sns-ldo-euw2-tst-alerts"].policy).Statement[1].Condition == { ArnLike = { "aws:SourceArn" = ["arn:aws:s3:::uploads"] } }
    error_message = "source_accounts = [] should leave the account condition out."
  }
}

run "own_policy_is_behind_the_tls_statement" {
  command = plan

  variables {
    sns_topics = {
      "sns-ldo-euw2-tst-alerts" = {
        policy = jsonencode({
          Version   = "2012-10-17"
          Id        = "own"
          Statement = { Sid = "Partner", Effect = "Allow", Principal = { AWS = "arn:aws:iam::444455556666:root" }, Action = "sns:Publish", Resource = "arn:aws:sns:eu-west-2:111122223333:sns-ldo-euw2-tst-alerts" }
        })
      }
    }
  }

  assert {
    condition     = jsondecode(aws_sns_topic_policy.this["sns-ldo-euw2-tst-alerts"].policy).Id == "own" && jsondecode(aws_sns_topic_policy.this["sns-ldo-euw2-tst-alerts"].policy).Statement[*].Sid == ["DenyInsecureTransport", "Partner"]
    error_message = "A policy of your own should be kept, with the TLS statement in front."
  }
}

run "warns_without_tls" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { enforce_tls = false } }
  }

  assert {
    condition = alltrue([
      for s in jsondecode(aws_sns_topic_policy.this["sns-ldo-euw2-tst-alerts"].policy).Statement :
      s.Sid == "OwnerAccount" && s.Effect == "Allow" && s.Principal == { AWS = "arn:aws:iam::111122223333:root" } && length(s.Action) == 8
    ])
    error_message = "With nothing else to say, the policy should leave the topic to the IAM policies of its account."
  }

  expect_failures = [check.tls_is_enforced]
}

run "warns_without_encryption" {
  command = plan

  variables {
    kms_master_key_ids = {}
    sns_topics         = { "sns-ldo-euw2-tst-alerts" = { kms_master_key_id = "" } }
  }

  expect_failures = [check.topics_are_encrypted]
}

run "warns_without_topics" {
  command = plan

  variables {
    kms_master_key_ids = {}
    sns_topics         = {}
  }

  assert {
    condition     = length(output.arns) == 0 && length(output.sns_topics) == 0 && length(output.subscription_arns) == 0
    error_message = "With no topics there should be no outputs, and no error."
  }

  expect_failures = [check.has_sns_topics]
}

run "refuses_a_topic_without_a_key" {
  command = plan

  variables {
    kms_master_key_ids = {}
  }

  expect_failures = [var.kms_master_key_ids]
}

# A key on the topic is enough, and the managed key can be asked for by name.
run "warns_about_the_managed_key" {
  command = plan

  variables {
    kms_master_key_ids = {}
    sns_topics         = { "sns-ldo-euw2-tst-alerts" = { kms_master_key_id = "alias/aws/sns" } }
  }

  assert {
    condition     = aws_sns_topic.this["sns-ldo-euw2-tst-alerts"].kms_master_key_id == "alias/aws/sns"
    error_message = "A topic should have the AWS managed key when it is asked for."
  }

  expect_failures = [check.topics_have_a_key_of_their_own]
}

# No expect_failures: a key of your own, on the topic or beside it, gets no warning.
run "no_warning_for_a_key_of_your_own" {
  command = plan

  variables {
    kms_master_key_ids = { "sns-ldo-euw2-tst-alerts" = "alias/alerts" }
    sns_topics = {
      "sns-ldo-euw2-tst-alerts" = {}
      "sns-ldo-euw2-tst-orders" = { kms_master_key_id = "1234abcd-12ab-34cd-56ef-1234567890ab" }
    }
  }

  assert {
    condition     = aws_sns_topic.this["sns-ldo-euw2-tst-alerts"].kms_master_key_id == "alias/alerts" && aws_sns_topic.this["sns-ldo-euw2-tst-orders"].kms_master_key_id == "1234abcd-12ab-34cd-56ef-1234567890ab"
    error_message = "Each topic should have its key, from the topic or from kms_master_key_ids."
  }
}

run "warns_when_a_service_cannot_use_the_managed_key" {
  command = plan

  variables {
    kms_master_key_ids = {}
    sns_topics = {
      "sns-ldo-euw2-tst-alerts" = {
        kms_master_key_id = "alias/aws/sns"
        policy_statements = { Alarms = { services = ["cloudwatch.amazonaws.com"] } }
      }
    }
  }

  expect_failures = [check.services_can_use_the_key, check.topics_have_a_key_of_their_own]
}

# The statements are of four shapes, which a check that puts them in one list could not hold.
run "warns_when_a_service_in_a_policy_of_mixed_shapes_cannot_use_the_managed_key" {
  command = plan

  variables {
    kms_master_key_ids = {}
    sns_topics = {
      "sns-ldo-euw2-tst-alerts" = {
        kms_master_key_id = "arn:aws:kms:eu-west-2:111122223333:alias/aws/sns"
        policy = jsonencode({
          Version = "2012-10-17"
          Statement = [
            { Effect = "Deny", Principal = "*", Action = ["sns:Publish"], Resource = "*", Condition = { Bool = { "aws:MultiFactorAuthPresent" = "false" } } },
            { Sid = "Partner", Effect = "Allow", Principal = { AWS = ["444455556666"] }, Action = "sns:Publish", Resource = "*" },
            { Effect = "Allow", Principal = { Service = ["events.amazonaws.com", "s3.amazonaws.com"] }, Action = "sns:Publish", Resource = "*" },
            { Effect = "Allow", Principal = { Service = "cloudwatch.amazonaws.com" }, Action = "sns:Publish", Resource = "*", Condition = {} },
          ]
        })
      }
    }
  }

  assert {
    condition     = local.publishing_services["sns-ldo-euw2-tst-alerts"] == tolist(["events.amazonaws.com", "s3.amazonaws.com", "cloudwatch.amazonaws.com"])
    error_message = "Every service that the policy lets in should be found, whatever the shape of its statement."
  }

  expect_failures = [check.services_can_use_the_key, check.topics_have_a_key_of_their_own]
}

# Only the warning about the key is expected: one about a service would fail the run.
run "no_warning_for_a_policy_of_mixed_shapes_without_a_service" {
  command = plan

  variables {
    kms_master_key_ids = {}
    sns_topics = {
      "sns-ldo-euw2-tst-alerts" = {
        kms_master_key_id = "alias/aws/sns"
        policy = jsonencode({
          Version = "2012-10-17"
          Statement = [
            { Effect = "Deny", Principal = { Service = "events.amazonaws.com" }, Action = ["sns:Publish"], Resource = "*" },
            { Sid = "Partner", Effect = "Allow", Principal = { AWS = ["444455556666"] }, Action = "sns:Publish", Resource = "*", Condition = {} },
          ]
        })
      }
    }
  }

  expect_failures = [check.topics_have_a_key_of_their_own]
}

run "warns_about_http" {
  command = plan

  variables {
    sns_topics = {
      "sns-ldo-euw2-tst-alerts" = {
        subscriptions = { hook = { protocol = "http", endpoint = "http://example.com/sns" } }
      }
    }
  }

  expect_failures = [check.subscriptions_use_https]
}

run "warns_about_email" {
  command = plan

  variables {
    sns_topics = {
      "sns-ldo-euw2-tst-alerts" = {
        subscriptions = {
          person  = { protocol = "email", endpoint = "alerts@example.com" }
          mailbox = { protocol = "email-json", endpoint = "alerts@example.com" }
        }
      }
    }
  }

  expect_failures = [check.email_subscriptions_wait_for_a_person]
}

run "subscriptions_from_both_inputs" {
  command = plan

  variables {
    kms_master_key_ids = { "sns-ldo-euw2-tst-alerts" = "alias/alerts", "sns-ldo-euw2-tst-orders.fifo" = "alias/alerts" }
    sns_topics = {
      "sns-ldo-euw2-tst-alerts" = {
        subscriptions = {
          function = { protocol = "lambda", endpoint = "arn:aws:lambda:eu-west-2:111122223333:function:alerts" }
          hook = {
            protocol                        = "https"
            endpoint                        = "https://example.com/sns"
            delivery_policy                 = jsonencode({ healthyRetryPolicy = { numRetries = 5 } })
            confirmation_timeout_in_minutes = 5
            endpoint_auto_confirms          = true
          }
          stream = {
            protocol              = "firehose"
            endpoint              = "arn:aws:firehose:eu-west-2:111122223333:deliverystream/alerts"
            subscription_role_arn = "arn:aws:iam::111122223333:role/alerts"
          }
        }
      }
      "sns-ldo-euw2-tst-orders.fifo" = {}
    }
    subscriptions = {
      "sns-ldo-euw2-tst-alerts" = {
        queue = {
          protocol              = "sqs"
          endpoint              = "arn:aws:sqs:eu-west-2:111122223333:alerts"
          raw_message_delivery  = true
          filter_policy         = jsonencode({ source = ["aws.health"] })
          filter_policy_scope   = "MessageBody"
          dead_letter_queue_arn = "arn:aws:sqs:eu-west-2:111122223333:undelivered"
        }
      }
      "sns-ldo-euw2-tst-orders.fifo" = {
        queue = {
          protocol              = "sqs"
          endpoint              = "arn:aws:sqs:eu-west-2:111122223333:orders.fifo"
          replay_policy         = jsonencode({ PointType = "Timestamp", StartingPoint = "2027-01-01T00:00:00.000Z" })
          dead_letter_queue_arn = "arn:aws:sqs:eu-west-2:111122223333:undelivered.fifo"
        }
      }
    }
  }

  assert {
    condition = keys(aws_sns_topic_subscription.this) == [
      "sns-ldo-euw2-tst-alerts/function", "sns-ldo-euw2-tst-alerts/hook", "sns-ldo-euw2-tst-alerts/queue", "sns-ldo-euw2-tst-alerts/stream", "sns-ldo-euw2-tst-orders.fifo/queue",
    ]
    error_message = "The subscriptions of both inputs should be made, one for each topic and label."
  }

  assert {
    condition = alltrue([
      for s in [aws_sns_topic_subscription.this["sns-ldo-euw2-tst-alerts/queue"]] :
      s.protocol == "sqs" && s.endpoint == "arn:aws:sqs:eu-west-2:111122223333:alerts" && s.raw_message_delivery && jsondecode(s.filter_policy) == { source = ["aws.health"] } &&
      s.filter_policy_scope == "MessageBody" && jsondecode(s.redrive_policy) == { deadLetterTargetArn = "arn:aws:sqs:eu-west-2:111122223333:undelivered" }
    ])
    error_message = "The queue's subscription should have the settings given, and its dead-letter queue as the redrive policy."
  }

  assert {
    condition = alltrue([
      for s in [aws_sns_topic_subscription.this["sns-ldo-euw2-tst-alerts/hook"]] :
      jsondecode(s.delivery_policy).healthyRetryPolicy.numRetries == 5 && s.confirmation_timeout_in_minutes == 5 && s.endpoint_auto_confirms && !s.raw_message_delivery && s.redrive_policy == null
    ])
    error_message = "The endpoint's subscription should have the settings given, and no redrive policy."
  }

  assert {
    condition     = aws_sns_topic_subscription.this["sns-ldo-euw2-tst-alerts/stream"].subscription_role_arn == "arn:aws:iam::111122223333:role/alerts"
    error_message = "The delivery stream's subscription should have its role."
  }

  assert {
    condition     = jsondecode(aws_sns_topic_subscription.this["sns-ldo-euw2-tst-orders.fifo/queue"].replay_policy).PointType == "Timestamp"
    error_message = "The FIFO topic's subscription should have its replay policy."
  }

  assert {
    condition     = keys(output.subscription_arns["sns-ldo-euw2-tst-alerts"]) == ["function", "hook", "queue", "stream"] && keys(output.subscription_arns["sns-ldo-euw2-tst-orders.fifo"]) == ["queue"]
    error_message = "subscription_arns should be by topic, then by label."
  }

  assert {
    condition     = output.sns_topics["sns-ldo-euw2-tst-orders.fifo"].subscription_arns == output.subscription_arns["sns-ldo-euw2-tst-orders.fifo"]
    error_message = "sns_topics should hold the ARNs of a topic's own subscriptions."
  }
}

run "outputs" {
  command = plan

  assert {
    condition     = output.arns == { "sns-ldo-euw2-tst-alerts" = "arn:aws:sns:eu-west-2:111122223333:sns-ldo-euw2-tst-alerts" }
    error_message = "arns should be written from the names, and so known at plan."
  }

  assert {
    condition     = output.names["sns-ldo-euw2-tst-alerts"] == "sns-ldo-euw2-tst-alerts" && output.ids["sns-ldo-euw2-tst-alerts"] == "arn:aws:sns:eu-west-2:111122223333:mocked"
    error_message = "names and ids should be what AWS returned."
  }

  assert {
    condition     = output.policies["sns-ldo-euw2-tst-alerts"] == aws_sns_topic_policy.this["sns-ldo-euw2-tst-alerts"].policy && output.sns_topics["sns-ldo-euw2-tst-alerts"].policy == output.policies["sns-ldo-euw2-tst-alerts"]
    error_message = "policies, and policy in sns_topics, should be the policy that the module set."
  }
}

run "statement_for_a_queue" {
  command = plan

  assert {
    condition = output.queue_policy_statements["sns-ldo-euw2-tst-alerts"] == {
      "SnsTopic${substr(sha256("sns-ldo-euw2-tst-alerts"), 0, 8)}" = {
        services        = ["sns.amazonaws.com"]
        source_arns     = ["arn:aws:sns:eu-west-2:111122223333:sns-ldo-euw2-tst-alerts"]
        source_accounts = []
        actions         = ["sqs:SendMessage"]
      }
    }
    error_message = "The queue should let SNS send for this topic and no other."
  }
}

run "statements_for_a_key" {
  command = plan

  variables {
    kms_master_key_ids = { "sns-ldo-euw2-tst-alerts" = "alias/alerts" }
    sns_topics = {
      "sns-ldo-euw2-tst-alerts" = {
        policy_statements = {
          Alarms  = { services = ["cloudwatch.amazonaws.com"], source_arns = ["arn:aws:cloudwatch:eu-west-2:111122223333:alarm:*"] }
          Mixed   = { services = ["events.amazonaws.com", "s3.amazonaws.com"] }
          Partner = { aws_principals = ["444455556666"] }
          Rules   = { services = ["events.amazonaws.com"], source_arns = ["arn:aws:events:eu-west-2:111122223333:rule/*"] }
        }
      }
    }
  }

  assert {
    condition = jsonencode([for s in output.kms_key_policy_statements["sns-ldo-euw2-tst-alerts"] : s.principals]) == jsonencode([
      for service in ["sns.amazonaws.com", "cloudwatch.amazonaws.com", "s3.amazonaws.com", "events.amazonaws.com"] : [{ type = "Service", identifiers = [service] }]
    ])
    error_message = "There should be a statement for SNS, one for the services of each entry, and a single one for EventBridge."
  }

  assert {
    condition     = alltrue([for s in output.kms_key_policy_statements["sns-ldo-euw2-tst-alerts"] : s.effect == "Allow" && jsonencode([s.actions, s.resources]) == jsonencode([["kms:Decrypt", "kms:GenerateDataKey*"], ["*"]])])
    error_message = "Each statement should let its service encrypt and decrypt with the key."
  }

  assert {
    condition     = jsonencode(output.kms_key_policy_statements["sns-ldo-euw2-tst-alerts"][0].conditions) == jsonencode([{ test = "StringEquals", variable = "kms:EncryptionContext:aws:sns:topicArn", values = ["arn:aws:sns:eu-west-2:111122223333:sns-ldo-euw2-tst-alerts"] }])
    error_message = "SNS should use the key for this topic only."
  }

  assert {
    condition     = jsonencode(output.kms_key_policy_statements["sns-ldo-euw2-tst-alerts"][1].conditions[*].variable) == jsonencode(["aws:SourceArn", "aws:SourceAccount"])
    error_message = "A service should be held to the sources that its topic statement names."
  }

  assert {
    condition     = length(output.kms_key_policy_statements["sns-ldo-euw2-tst-alerts"][3].conditions) == 0
    error_message = "The statement for EventBridge should have no condition, because a key policy takes none for it."
  }

  assert {
    condition     = alltrue([for sids in [output.kms_key_policy_statements["sns-ldo-euw2-tst-alerts"][*].sid] : length(distinct(sids)) == 4 && alltrue([for sid in sids : can(regex("^[0-9A-Za-z]+$", sid))])])
    error_message = "Each Sid should be there once, in letters and digits."
  }
}

# Labels that are the words the module uses in Sids of its own.
run "statements_for_a_key_have_sids_of_their_own" {
  command = plan

  variables {
    kms_master_key_ids = { "sns-ldo-euw2-tst-alerts" = "alias/alerts" }
    sns_topics = {
      "sns-ldo-euw2-tst-alerts" = {
        policy_statements = {
          EventBridge = { services = ["events.amazonaws.com", "s3.amazonaws.com"] }
          Topic       = { services = ["cloudwatch.amazonaws.com"] }
        }
      }
    }
  }

  assert {
    condition     = alltrue([for sids in [output.kms_key_policy_statements["sns-ldo-euw2-tst-alerts"][*].sid] : length(sids) == 4 && length(distinct(sids)) == 4])
    error_message = "No label should give a statement the Sid of another."
  }
}

run "takes_the_longest_names" {
  command = plan

  variables {
    kms_master_key_ids = {}
    sns_topics = {
      (join("", [for i in range(256) : "a"]))                    = { kms_master_key_id = "alias/alerts" }
      (join("", concat([for i in range(251) : "b"], [".fifo"]))) = { kms_master_key_id = "alias/alerts" }
      (join("", [for i in range(251) : "c"]))                    = { kms_master_key_id = "alias/alerts", fifo_topic = true }
    }
  }

  assert {
    condition     = length(aws_sns_topic.this) == 3
    error_message = "A name should be taken up to 256 characters, with .fifo in them."
  }
}

run "refuses_a_name_that_is_too_long" {
  command = plan

  variables {
    kms_master_key_ids = {}
    sns_topics         = { (join("", [for i in range(257) : "a"])) = { kms_master_key_id = "alias/alerts" } }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_fifo_name_that_is_too_long" {
  command = plan

  variables {
    kms_master_key_ids = {}
    sns_topics         = { (join("", concat([for i in range(252) : "a"], [".fifo"]))) = { kms_master_key_id = "alias/alerts" } }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_name_that_is_too_long_once_fifo_is_added" {
  command = plan

  variables {
    kms_master_key_ids = {}
    sns_topics         = { (join("", [for i in range(252) : "a"])) = { kms_master_key_id = "alias/alerts", fifo_topic = true } }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_characters_sns_does_not_take" {
  command = plan

  variables {
    kms_master_key_ids = {}
    sns_topics         = { "sns.ldo.alerts" = { kms_master_key_id = "alias/alerts" } }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_standard_topic_with_the_fifo_ending" {
  command = plan

  variables {
    kms_master_key_ids = {}
    sns_topics         = { "sns-ldo-euw2-tst-alerts.fifo" = { kms_master_key_id = "alias/alerts", fifo_topic = false } }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_two_topics_with_one_name_once_fifo_is_added" {
  command = plan

  variables {
    kms_master_key_ids = {}
    sns_topics         = { "sns-ldo-euw2-tst-alerts" = { kms_master_key_id = "alias/alerts", fifo_topic = true }, "sns-ldo-euw2-tst-alerts.fifo" = { kms_master_key_id = "alias/alerts" } }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_key_that_is_not_a_key" {
  command = plan

  variables {
    kms_master_key_ids = {}
    sns_topics         = { "sns-ldo-euw2-tst-alerts" = { kms_master_key_id = "arn:aws:s3:::alerts" } }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_signature_version_sns_does_not_have" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { signature_version = 3 } }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_message_size_that_is_too_small" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { maximum_message_size = 1023 } }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_message_size_that_is_too_large" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { maximum_message_size = 1048577 } }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_display_name_that_is_too_long" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { display_name = join("", [for i in range(101) : "a"]) } }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_content_based_deduplication_on_a_standard_topic" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { content_based_deduplication = true } }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_throughput_scope_on_a_standard_topic" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { fifo_throughput_scope = "Topic" } }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_an_archive_on_a_standard_topic" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { archive_policy = jsonencode({ MessageRetentionPeriod = 1 }) } }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_throughput_scope_sns_does_not_have" {
  command = plan

  variables {
    kms_master_key_ids = {}
    sns_topics         = { "sns-ldo-euw2-tst-alerts.fifo" = { kms_master_key_id = "alias/alerts", fifo_throughput_scope = "Queue" } }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_tracing_mode_sns_does_not_have" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { tracing_config = "On" } }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_active_tracing_on_a_fifo_topic" {
  command = plan

  variables {
    kms_master_key_ids = {}
    sns_topics         = { "sns-ldo-euw2-tst-alerts.fifo" = { kms_master_key_id = "alias/alerts", tracing_config = "Active" } }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_logging_for_a_kind_sns_does_not_log" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { role = { create = false }, delivery_status_logging = { email = { failure_feedback_role_arn = "arn:aws:iam::111122223333:role/logs" } } } }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_logging_role_that_is_not_a_role" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { role = { create = false }, delivery_status_logging = { sqs = { failure_feedback_role_arn = "arn:aws:s3:::logs" } } } }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_sample_rate_above_100" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { role = { create = false }, delivery_status_logging = { sqs = { success_feedback_role_arn = "arn:aws:iam::111122223333:role/logs", success_feedback_sample_rate = 101 } } } }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_sample_rate_without_a_role_for_successes" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { role = { create = false }, delivery_status_logging = { sqs = { failure_feedback_role_arn = "arn:aws:iam::111122223333:role/logs", success_feedback_sample_rate = 50 } } } }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_an_archive_policy_that_is_not_json" {
  command = plan

  variables {
    kms_master_key_ids = {}
    sns_topics         = { "sns-ldo-euw2-tst-alerts.fifo" = { kms_master_key_id = "alias/alerts", archive_policy = "30 days" } }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_data_protection_policy_that_is_not_json" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { data_protection_policy = "no cards" } }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_topic_delivery_policy_that_is_not_json" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { delivery_policy = "retry" } }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_policy_that_is_not_a_document" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { policy = jsonencode({ Version = "2012-10-17" }) } }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_policy_and_statements" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { policy = jsonencode({ Statement = [] }), policy_statements = { Alarms = { services = ["cloudwatch.amazonaws.com"] } } } }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_statement_label_that_is_not_a_sid" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { policy_statements = { "my-alarms" = { aws_principals = ["444455556666"] } } } }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_statement_for_nobody" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { policy_statements = { Alarms = {} } } }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_service_that_is_not_a_principal" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { policy_statements = { Alarms = { services = ["cloudwatch"] } } } }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_principal_that_is_everybody" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { policy_statements = { Alarms = { aws_principals = ["*"] } } } }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_principal_with_a_wildcard" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { policy_statements = { Alarms = { aws_principals = ["arn:aws:iam::444455556666:role/*"] } } } }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_service_that_can_publish_for_anybody" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { policy_statements = { Alarms = { services = ["cloudwatch.amazonaws.com"], source_accounts = [] } } } }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_sources_without_a_service" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { policy_statements = { Alarms = { aws_principals = ["444455556666"], source_arns = ["arn:aws:s3:::uploads"] } } } }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_source_that_is_not_an_arn" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { policy_statements = { Alarms = { services = ["s3.amazonaws.com"], source_arns = ["uploads"] } } } }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_source_account_that_is_not_an_id" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { policy_statements = { Alarms = { services = ["s3.amazonaws.com"], source_accounts = ["partner"] } } } }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_an_action_of_another_service" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { policy_statements = { Alarms = { services = ["s3.amazonaws.com"], actions = ["sqs:SendMessage"] } } } }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_wildcard_action" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { policy_statements = { Alarms = { services = ["s3.amazonaws.com"], actions = ["sns:*"] } } } }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_statement_with_no_actions" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { policy_statements = { Alarms = { services = ["s3.amazonaws.com"], actions = [] } } } }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_condition_without_a_value" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { policy_statements = { Alarms = { services = ["s3.amazonaws.com"], conditions = [{ test = "StringEquals", variable = "aws:SourceVpce", values = [] }] } } } }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_condition_that_is_there_twice" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { policy_statements = { Alarms = { aws_principals = ["444455556666"], conditions = [{ test = "StringEquals", variable = "aws:SourceVpce", values = ["vpce-1"] }, { test = "StringEquals", variable = "aws:sourcevpce", values = ["vpce-2"] }] } } } }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_condition_that_widens_the_source_account" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { policy_statements = { Alarms = { services = ["s3.amazonaws.com"], conditions = [{ test = "StringEquals", variable = "aws:SourceAccount", values = ["444455556666"] }] } } } }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_statement_with_the_sid_of_the_tls_statement" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { policy_statements = { DenyInsecureTransport = { aws_principals = ["444455556666"] } } } }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_policy_with_the_sid_of_the_tls_statement" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { policy = jsonencode({ Statement = { Sid = "DenyInsecureTransport", Effect = "Allow" } }) } }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_key_for_a_topic_that_is_not_there" {
  command = plan

  variables {
    kms_master_key_ids = { "sns-ldo-euw2-tst-alerts" = "alias/alerts", "sns-ldo-euw2-tst-other" = "alias/alerts" }
  }

  expect_failures = [var.kms_master_key_ids]
}

run "refuses_the_managed_key_in_kms_master_key_ids" {
  command = plan

  variables {
    kms_master_key_ids = { "sns-ldo-euw2-tst-alerts" = "alias/aws/sns" }
  }

  expect_failures = [var.kms_master_key_ids]
}

run "refuses_an_empty_key_in_kms_master_key_ids" {
  command = plan

  variables {
    kms_master_key_ids = { "sns-ldo-euw2-tst-alerts" = "" }
  }

  expect_failures = [var.kms_master_key_ids]
}

run "refuses_a_key_that_is_given_twice" {
  command = plan

  variables {
    kms_master_key_ids = { "sns-ldo-euw2-tst-alerts" = "alias/alerts" }
    sns_topics         = { "sns-ldo-euw2-tst-alerts" = { kms_master_key_id = "alias/other" } }
  }

  expect_failures = [var.kms_master_key_ids]
}

run "refuses_a_subscription_to_a_topic_that_is_not_there" {
  command = plan

  variables {
    subscriptions = { "sns-ldo-euw2-tst-other" = { one = { protocol = "sqs", endpoint = "arn:aws:sqs:eu-west-2:111122223333:alerts" } } }
  }

  expect_failures = [var.subscriptions]
}

run "refuses_a_subscription_label_that_is_given_twice" {
  command = plan

  variables {
    subscriptions = { "sns-ldo-euw2-tst-alerts" = { one = { protocol = "sqs", endpoint = "arn:aws:sqs:eu-west-2:111122223333:alerts" } } }
    sns_topics    = { "sns-ldo-euw2-tst-alerts" = { subscriptions = { one = { protocol = "sqs", endpoint = "arn:aws:sqs:eu-west-2:111122223333:alerts" } } } }
  }

  expect_failures = [var.subscriptions]
}

run "refuses_a_protocol_sns_does_not_have" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { subscriptions = { one = { protocol = "kafka", endpoint = "arn:aws:kafka:eu-west-2:111122223333:cluster/alerts" } } } }
  }

  expect_failures = [var.subscriptions]
}

run "refuses_a_function_on_a_fifo_topic" {
  command = plan

  variables {
    kms_master_key_ids = {}
    sns_topics         = { "sns-ldo-euw2-tst-alerts.fifo" = { kms_master_key_id = "alias/alerts", subscriptions = { one = { protocol = "lambda", endpoint = "arn:aws:lambda:eu-west-2:111122223333:function:alerts" } } } }
  }

  expect_failures = [var.subscriptions]
}

run "refuses_an_endpoint_of_another_protocol" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { subscriptions = { one = { protocol = "lambda", endpoint = "arn:aws:sqs:eu-west-2:111122223333:alerts" } } } }
  }

  expect_failures = [var.subscriptions]
}

run "refuses_an_http_address_for_https" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { subscriptions = { one = { protocol = "https", endpoint = "http://example.com/sns" } } } }
  }

  expect_failures = [var.subscriptions]
}

run "refuses_raw_delivery_to_a_function" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { subscriptions = { one = { protocol = "lambda", endpoint = "arn:aws:lambda:eu-west-2:111122223333:function:alerts", raw_message_delivery = true } } } }
  }

  expect_failures = [var.subscriptions]
}

run "refuses_a_filter_policy_that_is_not_json" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { subscriptions = { one = { protocol = "sqs", endpoint = "arn:aws:sqs:eu-west-2:111122223333:alerts", filter_policy = "health" } } } }
  }

  expect_failures = [var.subscriptions]
}

run "refuses_a_replay_policy_that_is_not_json" {
  command = plan

  variables {
    kms_master_key_ids = {}
    sns_topics         = { "sns-ldo-euw2-tst-alerts.fifo" = { kms_master_key_id = "alias/alerts", subscriptions = { one = { protocol = "sqs", endpoint = "arn:aws:sqs:eu-west-2:111122223333:alerts", replay_policy = "yesterday" } } } }
  }

  expect_failures = [var.subscriptions]
}

run "refuses_a_delivery_policy_that_is_not_json" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { subscriptions = { one = { protocol = "https", endpoint = "https://example.com/sns", delivery_policy = "retry" } } } }
  }

  expect_failures = [var.subscriptions]
}

run "refuses_a_filter_scope_without_a_filter" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { subscriptions = { one = { protocol = "sqs", endpoint = "arn:aws:sqs:eu-west-2:111122223333:alerts", filter_policy_scope = "MessageBody" } } } }
  }

  expect_failures = [var.subscriptions]
}

run "refuses_a_filter_scope_sns_does_not_have" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { subscriptions = { one = { protocol = "sqs", endpoint = "arn:aws:sqs:eu-west-2:111122223333:alerts", filter_policy = jsonencode({ a = ["b"] }), filter_policy_scope = "Body" } } } }
  }

  expect_failures = [var.subscriptions]
}

run "refuses_a_fifo_dead_letter_queue_for_a_standard_topic" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { subscriptions = { one = { protocol = "sqs", endpoint = "arn:aws:sqs:eu-west-2:111122223333:alerts", dead_letter_queue_arn = "arn:aws:sqs:eu-west-2:111122223333:undelivered.fifo" } } } }
  }

  expect_failures = [var.subscriptions]
}

run "refuses_a_standard_dead_letter_queue_for_a_fifo_topic" {
  command = plan

  variables {
    kms_master_key_ids = {}
    sns_topics         = { "sns-ldo-euw2-tst-alerts.fifo" = { kms_master_key_id = "alias/alerts", subscriptions = { one = { protocol = "sqs", endpoint = "arn:aws:sqs:eu-west-2:111122223333:alerts", dead_letter_queue_arn = "arn:aws:sqs:eu-west-2:111122223333:undelivered" } } } }
  }

  expect_failures = [var.subscriptions]
}

run "refuses_a_delivery_stream_without_a_role" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { subscriptions = { one = { protocol = "firehose", endpoint = "arn:aws:firehose:eu-west-2:111122223333:deliverystream/alerts" } } } }
  }

  expect_failures = [var.subscriptions]
}

run "refuses_a_role_for_a_queue" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { subscriptions = { one = { protocol = "sqs", endpoint = "arn:aws:sqs:eu-west-2:111122223333:alerts", subscription_role_arn = "arn:aws:iam::111122223333:role/alerts" } } } }
  }

  expect_failures = [var.subscriptions]
}

run "refuses_a_subscription_role_that_is_not_a_role" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { subscriptions = { one = { protocol = "firehose", endpoint = "arn:aws:firehose:eu-west-2:111122223333:deliverystream/alerts", subscription_role_arn = "arn:aws:s3:::alerts" } } } }
  }

  expect_failures = [var.subscriptions]
}

run "refuses_a_replay_on_a_standard_topic" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { subscriptions = { one = { protocol = "sqs", endpoint = "arn:aws:sqs:eu-west-2:111122223333:alerts", replay_policy = jsonencode({ PointType = "Timestamp" }) } } } }
  }

  expect_failures = [var.subscriptions]
}

run "refuses_a_confirmation_timeout_of_none" {
  command = plan

  variables {
    sns_topics = { "sns-ldo-euw2-tst-alerts" = { subscriptions = { one = { protocol = "https", endpoint = "https://example.com/sns", confirmation_timeout_in_minutes = 0 } } } }
  }

  expect_failures = [var.subscriptions]
}

run "refuses_a_bad_subscription_in_the_subscriptions_variable" {
  command = plan

  variables {
    subscriptions = { "sns-ldo-euw2-tst-alerts" = { one = { protocol = "kafka", endpoint = "alerts" } } }
  }

  expect_failures = [var.subscriptions]
}
