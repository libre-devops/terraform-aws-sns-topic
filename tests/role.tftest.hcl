# Plan-time tests for the role that logs delivery status, made here or brought, and a run in which every
# reference is made in the same apply. The aws provider is mocked, so no credentials and no cloud calls are
# needed:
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

  mock_resource "aws_iam_role" {
    override_during = plan
    defaults = {
      arn = "arn:aws:iam::111122223333:role/made"
      id  = "made"
    }
  }
}

# The same answers, given after apply as AWS does.
mock_provider "aws" {
  alias = "applies"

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

  mock_resource "aws_iam_policy" {
    defaults = {
      arn = "arn:aws:iam::111122223333:policy/made"
    }
  }

  mock_resource "aws_iam_role" {
    defaults = {
      arn = "arn:aws:iam::111122223333:role/role-ldo-tst-made"
      id  = "role-ldo-tst-made"
    }
  }

  mock_resource "aws_kms_key" {
    defaults = {
      arn = "arn:aws:kms:eu-west-2:111122223333:key/1234abcd-12ab-34cd-56ef-1234567890ab"
    }
  }

  mock_resource "aws_sns_topic" {
    defaults = {
      arn = "arn:aws:sns:eu-west-2:111122223333:mocked"
    }
  }
}

run "role_by_default" {
  command = plan

  variables {
    sns_topics = {
      sns-ldo-tst = {
        kms_master_key_id       = "alias/alerts"
        delivery_status_logging = { sqs = {}, lambda = { success_feedback_sample_rate = 10 } }
      }
    }
  }

  # SNS makes the log groups, and the plan says that they never expire.
  expect_failures = [check.delivery_status_logs_expire]

  assert {
    condition     = aws_iam_role.this["sns-ldo-tst"].name == "sns-ldo-tst" && aws_iam_role.this["sns-ldo-tst"].path == "/" && aws_iam_role.this["sns-ldo-tst"].description == "Logs the delivery status of the topic sns-ldo-tst." && aws_iam_role.this["sns-ldo-tst"].max_session_duration == 3600 && aws_iam_role.this["sns-ldo-tst"].force_detach_policies
    error_message = "The role should have the topic's name and the defaults."
  }

  assert {
    condition = aws_iam_role.this["sns-ldo-tst"].assume_role_policy == jsonencode({ Version = "2012-10-17", Statement = [{
      Sid       = "Sns"
      Effect    = "Allow"
      Action    = ["sts:AssumeRole"]
      Principal = { Service = ["sns.amazonaws.com"] }
      Condition = {
        ArnLike      = { "aws:SourceArn" = "arn:aws:sns:eu-west-2:111122223333:sns-ldo-tst" }
        StringEquals = { "aws:SourceAccount" = "111122223333" }
      }
    }] })
    error_message = "SNS, and no other service, should be able to assume the role, for this topic in this account only."
  }

  assert {
    condition = aws_iam_role_policy.this["sns-ldo-tst/delivery-status"].policy == jsonencode({ Version = "2012-10-17", Statement = [
      {
        Sid      = "WriteDeliveryStatus"
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = ["arn:aws:logs:eu-west-2:111122223333:log-group:sns/eu-west-2/111122223333/sns-ldo-tst:*", "arn:aws:logs:eu-west-2:111122223333:log-group:sns/eu-west-2/111122223333/sns-ldo-tst/*"]
      },
      {
        Sid      = "MakeLogGroups"
        Effect   = "Allow"
        Action   = ["logs:CreateLogGroup"]
        Resource = ["arn:aws:logs:eu-west-2:111122223333:log-group:sns/eu-west-2/111122223333/sns-ldo-tst", "arn:aws:logs:eu-west-2:111122223333:log-group:sns/eu-west-2/111122223333/sns-ldo-tst:*", "arn:aws:logs:eu-west-2:111122223333:log-group:sns/eu-west-2/111122223333/sns-ldo-tst/*"]
      },
    ] })
    error_message = "The role should make and write the topic's own log groups, and nothing else."
  }

  assert {
    condition     = keys(aws_iam_role_policy.this) == ["sns-ldo-tst/delivery-status"] && length(aws_iam_role_policy_attachment.this) == 0
    error_message = "The role should have that one policy."
  }

  assert {
    condition = alltrue([
      for t in [aws_sns_topic.this["sns-ldo-tst"]] :
      t.sqs_success_feedback_role_arn == "arn:aws:iam::111122223333:role/made" && t.sqs_failure_feedback_role_arn == "arn:aws:iam::111122223333:role/made" && t.sqs_success_feedback_sample_rate == 0 &&
      t.lambda_success_feedback_role_arn == "arn:aws:iam::111122223333:role/made" && t.lambda_failure_feedback_role_arn == "arn:aws:iam::111122223333:role/made" && t.lambda_success_feedback_sample_rate == 10
    ])
    error_message = "Each protocol that was asked for should log with the role that was made, and no successes unless a rate is given."
  }

  assert {
    condition     = alltrue([for t in [aws_sns_topic.this["sns-ldo-tst"]] : t.http_failure_feedback_role_arn == null && t.http_success_feedback_sample_rate == null && t.firehose_failure_feedback_role_arn == null && t.application_failure_feedback_role_arn == null])
    error_message = "A protocol that was not asked for should have no role."
  }

  assert {
    condition     = output.role_arns == { sns-ldo-tst = "arn:aws:iam::111122223333:role/made" } && output.role_names == { sns-ldo-tst = "sns-ldo-tst" }
    error_message = "The outputs should have the role that was made."
  }

  assert {
    condition     = output.delivery_status_log_group_names == { sns-ldo-tst = ["sns/eu-west-2/111122223333/sns-ldo-tst", "sns/eu-west-2/111122223333/sns-ldo-tst/Failure"] }
    error_message = "The names of the log groups should be the ones that SNS uses."
  }
}

run "no_permission_to_make_log_groups_that_exist" {
  command = plan

  variables {
    sns_topics = {
      sns-ldo-tst = {
        kms_master_key_id                = "alias/alerts"
        delivery_status_logging          = { sqs = {} }
        delivery_status_log_groups_exist = true
      }
    }
  }

  assert {
    condition     = jsondecode(aws_iam_role_policy.this["sns-ldo-tst/delivery-status"].policy).Statement[*].Action == [["logs:CreateLogStream", "logs:PutLogEvents"]]
    error_message = "With the log groups there already, the role should not be able to make one."
  }
}

run "no_role_without_delivery_status_logging" {
  command = plan

  variables {
    sns_topics = { sns-ldo-tst = { kms_master_key_id = "alias/alerts" } }
  }

  assert {
    condition     = length(aws_iam_role.this) == 0 && length(aws_iam_role_policy.this) == 0 && length(output.role_arns) == 0 && length(output.role_names) == 0 && length(output.delivery_status_log_group_names) == 0
    error_message = "A topic that logs no delivery status should have no role."
  }
}

# The role takes the key of the map, and the log groups the name of the topic.
run "role_of_a_fifo_topic" {
  command = plan

  variables {
    sns_topics = {
      sns-ldo-tst = {
        kms_master_key_id                = "alias/alerts"
        fifo_topic                       = true
        delivery_status_logging          = { sqs = {} }
        delivery_status_log_groups_exist = true
      }
    }
  }

  assert {
    condition     = aws_iam_role.this["sns-ldo-tst"].name == "sns-ldo-tst" && output.delivery_status_log_group_names["sns-ldo-tst"][0] == "sns/eu-west-2/111122223333/sns-ldo-tst.fifo" && jsondecode(aws_iam_role_policy.this["sns-ldo-tst/delivery-status"].policy).Statement[0].Resource[0] == "arn:aws:logs:eu-west-2:111122223333:log-group:sns/eu-west-2/111122223333/sns-ldo-tst.fifo:*"
    error_message = "The log groups of a FIFO topic should have .fifo in their names."
  }
}

run "role_settings" {
  command = plan

  variables {
    tags = { Component = "all", Environment = "tst" }

    sns_topics = {
      main = {
        kms_master_key_id                = "alias/alerts"
        delivery_status_logging          = { sqs = {} }
        delivery_status_log_groups_exist = true
        role = {
          name                  = "role-ldo-tst-sns"
          path                  = "/service/"
          description           = "Logs deliveries."
          permissions_boundary  = "arn:aws:iam::111122223333:policy/boundary"
          max_session_duration  = 7200
          force_detach_policies = false
          policy_arns           = ["arn:aws:iam::111122223333:policy/shared", "arn:aws:iam::aws:policy/CloudWatchReadOnlyAccess"]
          policies              = { read-group = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
          policy_statements = {
            FindStreams = { actions = ["logs:DescribeLogStreams"], resources = ["arn:aws:logs:eu-west-2:111122223333:log-group:sns/eu-west-2/111122223333/sns-ldo-tst"] }
            KeepOut = {
              effect        = "Deny"
              not_actions   = ["logs:PutLogEvents"]
              not_resources = ["arn:aws:logs:eu-west-2:111122223333:log-group:sns/eu-west-2/111122223333/sns-ldo-tst/*"]
              conditions = [
                { test = "StringNotEquals", variable = "aws:PrincipalOrgID", values = ["o-example"] },
                { test = "StringNotEquals", variable = "aws:RequestedRegion", values = ["eu-west-1", "eu-west-2"] },
                { test = "Bool", variable = "aws:SecureTransport", values = ["false"] },
              ]
            }
          }
          tags = { Component = "role" }
        }
      }
    }
  }

  assert {
    condition     = aws_iam_role.this["main"].name == "role-ldo-tst-sns" && aws_iam_role.this["main"].path == "/service/" && aws_iam_role.this["main"].description == "Logs deliveries." && aws_iam_role.this["main"].permissions_boundary == "arn:aws:iam::111122223333:policy/boundary" && aws_iam_role.this["main"].max_session_duration == 7200 && !aws_iam_role.this["main"].force_detach_policies
    error_message = "The settings of the role should be the ones given."
  }

  assert {
    condition     = aws_iam_role.this["main"].tags == tomap({ Component = "role", Environment = "tst" })
    error_message = "The role's own tags should be added to the module's, and win."
  }

  assert {
    condition     = keys(aws_iam_role_policy.this) == ["main/delivery-status", "main/policy-statements", "main/read-group"] && aws_iam_role_policy.this["main/read-group"].name == "read-group" && aws_iam_role_policy.this["main/read-group"].policy == "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    error_message = "Each of policies should be an inline policy of the role, beside the module's own."
  }

  assert {
    condition     = [for key in ["main/0", "main/1"] : aws_iam_role_policy_attachment.this[key].policy_arn] == ["arn:aws:iam::111122223333:policy/shared", "arn:aws:iam::aws:policy/CloudWatchReadOnlyAccess"]
    error_message = "The managed policies should be attached."
  }

  assert {
    condition = aws_iam_role_policy.this["main/policy-statements"].policy == jsonencode({
      Version = "2012-10-17"
      Statement = [
        { Sid = "FindStreams", Effect = "Allow", Action = ["logs:DescribeLogStreams"], Resource = ["arn:aws:logs:eu-west-2:111122223333:log-group:sns/eu-west-2/111122223333/sns-ldo-tst"] },
        {
          Sid         = "KeepOut"
          Effect      = "Deny"
          NotAction   = ["logs:PutLogEvents"]
          NotResource = ["arn:aws:logs:eu-west-2:111122223333:log-group:sns/eu-west-2/111122223333/sns-ldo-tst/*"]
          Condition = {
            Bool            = { "aws:SecureTransport" = ["false"] }
            StringNotEquals = { "aws:PrincipalOrgID" = ["o-example"], "aws:RequestedRegion" = ["eu-west-1", "eu-west-2"] }
          }
        },
      ]
    })
    error_message = "policy_statements should be one policy, and conditions with the same test should share its block."
  }
}

run "role_that_is_brought" {
  command = plan

  variables {
    sns_topics = {
      main = {
        kms_master_key_id       = "alias/alerts"
        delivery_status_logging = { sqs = { failure_feedback_role_arn = "arn:aws:iam::111122223333:role/role-ldo-tst-sns" } }
        role                    = { create = false }
      }
    }
  }

  assert {
    condition     = length(aws_iam_role.this) == 0 && length(aws_iam_role_policy.this) == 0 && length(output.role_arns) == 0
    error_message = "With create = false no role should be made."
  }

  assert {
    condition     = aws_sns_topic.this["main"].sqs_failure_feedback_role_arn == "arn:aws:iam::111122223333:role/role-ldo-tst-sns" && aws_sns_topic.this["main"].sqs_success_feedback_role_arn == null && aws_sns_topic.this["main"].sqs_success_feedback_sample_rate == null
    error_message = "The topic should log with the role that was given, and what it was given for."
  }
}

run "takes_a_long_topic_name_with_a_role_name" {
  command = plan

  variables {
    sns_topics = {
      "sns-ldo-euw2-tst-of-a-team-that-writes-the-whole-of-its-long-name-in-it" = {
        kms_master_key_id                = "alias/alerts"
        delivery_status_logging          = { sqs = {} }
        delivery_status_log_groups_exist = true
        role                             = { name = "role-ldo-tst-sns" }
      }
    }
  }

  assert {
    condition     = values(aws_iam_role.this)[0].name == "role-ldo-tst-sns"
    error_message = "role.name should take the place of a topic's name that is too long for a role."
  }
}

# Whether a role is made is a literal, and no reference has to be known at plan. The log groups, the key and
# a publisher's policy are made from the module's outputs.
run "every_reference_is_made_in_the_same_run" {
  command = apply

  providers = {
    aws = aws.applies
  }

  module {
    source = "./tests/by_reference"
  }

  assert {
    condition     = output.sns_topics["makes"].sqs_failure_feedback_role_arn == "arn:aws:iam::111122223333:role/role-ldo-tst-made" && output.sns_topics["brings"].sqs_failure_feedback_role_arn == "arn:aws:iam::111122223333:role/role-ldo-tst-made"
    error_message = "A topic should be able to refer to a role made in the same run."
  }

  assert {
    condition     = output.log_group_names == tolist(["sns/eu-west-2/111122223333/makes", "sns/eu-west-2/111122223333/makes/Failure"])
    error_message = "The log groups should be made from the module's output, in the same run as the topic."
  }

  assert {
    condition     = keys(output.role_arns) == ["makes"] && output.role_names == { makes = "makes" }
    error_message = "The role outputs should have the role that was made, and no other."
  }

  assert {
    condition     = jsondecode(output.publisher_policy).Statement[1].Resource == ["arn:aws:kms:eu-west-2:111122223333:key/1234abcd-12ab-34cd-56ef-1234567890ab"]
    error_message = "The publisher's policy should name the key once its ARN is known."
  }
}

# What is refused

run "refuses_a_role_beside_the_one_that_is_made" {
  command = plan

  variables {
    sns_topics = {
      main = { kms_master_key_id = "alias/alerts", delivery_status_logging = { sqs = { failure_feedback_role_arn = "arn:aws:iam::111122223333:role/role-ldo-tst-sns" } } }
    }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_role_for_successes_beside_the_one_that_is_made" {
  command = plan

  variables {
    sns_topics = {
      main = { kms_master_key_id = "alias/alerts", delivery_status_logging = { sqs = { success_feedback_role_arn = "arn:aws:iam::111122223333:role/role-ldo-tst-sns", success_feedback_sample_rate = 10 } } }
    }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_no_role_at_all" {
  command = plan

  variables {
    sns_topics = {
      main = { kms_master_key_id = "alias/alerts", delivery_status_logging = { sqs = {} }, role = { create = false } }
    }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_protocol_with_no_role" {
  command = plan

  variables {
    sns_topics = {
      main = { kms_master_key_id = "alias/alerts", delivery_status_logging = { sqs = { failure_feedback_role_arn = "arn:aws:iam::111122223333:role/role-ldo-tst-sns" }, lambda = {} }, role = { create = false } }
    }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_sample_rate_below_0" {
  command = plan

  variables {
    sns_topics = {
      main = { kms_master_key_id = "alias/alerts", delivery_status_logging = { sqs = { success_feedback_sample_rate = -1 } }, role = {} }
    }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_settings_for_a_role_that_is_brought" {
  command = plan

  variables {
    sns_topics = {
      main = { kms_master_key_id = "alias/alerts", delivery_status_logging = { sqs = { failure_feedback_role_arn = "arn:aws:iam::111122223333:role/role-ldo-tst-sns" } }, role = { create = false, policy_arns = ["arn:aws:iam::aws:policy/CloudWatchReadOnlyAccess"] } }
    }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_name_for_a_role_that_is_brought" {
  command = plan

  variables {
    sns_topics = {
      main = { kms_master_key_id = "alias/alerts", delivery_status_logging = { sqs = { failure_feedback_role_arn = "arn:aws:iam::111122223333:role/role-ldo-tst-sns" } }, role = { create = false, name = "role-ldo-tst-sns" } }
    }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_settings_for_a_topic_that_logs_nothing" {
  command = plan

  variables {
    sns_topics = {
      main = { kms_master_key_id = "alias/alerts", role = { name = "role-ldo-tst-sns" } }
    }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_role_name_with_a_space" {
  command = plan

  variables {
    sns_topics = {
      main = { kms_master_key_id = "alias/alerts", delivery_status_logging = { sqs = {} }, role = { name = "my role" } }
    }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_path_without_a_slash" {
  command = plan

  variables {
    sns_topics = {
      main = { kms_master_key_id = "alias/alerts", delivery_status_logging = { sqs = {} }, role = { path = "service" } }
    }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_session_of_half_an_hour" {
  command = plan

  variables {
    sns_topics = {
      main = { kms_master_key_id = "alias/alerts", delivery_status_logging = { sqs = {} }, role = { max_session_duration = 1800 } }
    }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_policy_name_in_place_of_its_arn" {
  command = plan

  variables {
    sns_topics = {
      main = { kms_master_key_id = "alias/alerts", delivery_status_logging = { sqs = {} }, role = { policy_arns = ["CloudWatchReadOnlyAccess"] } }
    }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_boundary_that_is_not_a_policy" {
  command = plan

  variables {
    sns_topics = {
      main = { kms_master_key_id = "alias/alerts", delivery_status_logging = { sqs = {} }, role = { permissions_boundary = "arn:aws:iam::111122223333:role/boundary" } }
    }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_the_same_policy_twice" {
  command = plan

  variables {
    sns_topics = {
      main = { kms_master_key_id = "alias/alerts", delivery_status_logging = { sqs = {} }, role = { policy_arns = ["arn:aws:iam::aws:policy/CloudWatchReadOnlyAccess", "arn:aws:iam::aws:policy/CloudWatchReadOnlyAccess"] } }
    }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_the_name_of_the_modules_own_policy" {
  command = plan

  variables {
    sns_topics = {
      main = { kms_master_key_id = "alias/alerts", delivery_status_logging = { sqs = {} }, role = { policies = { delivery-status = "{\"Statement\":[]}" } } }
    }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_policy_for_the_role_that_is_not_json" {
  command = plan

  variables {
    sns_topics = {
      main = { kms_master_key_id = "alias/alerts", delivery_status_logging = { sqs = {} }, role = { policies = { write = "logs:PutLogEvents" } } }
    }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_sid_with_a_hyphen" {
  command = plan

  variables {
    sns_topics = {
      main = { kms_master_key_id = "alias/alerts", delivery_status_logging = { sqs = {} }, role = { policy_statements = { find-streams = { actions = ["logs:DescribeLogStreams"], resources = ["*"] } } } }
    }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_an_effect_iam_does_not_have" {
  command = plan

  variables {
    sns_topics = {
      main = { kms_master_key_id = "alias/alerts", delivery_status_logging = { sqs = {} }, role = { policy_statements = { FindStreams = { effect = "Permit", actions = ["logs:DescribeLogStreams"], resources = ["*"] } } } }
    }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_statement_without_resources" {
  command = plan

  variables {
    sns_topics = {
      main = { kms_master_key_id = "alias/alerts", delivery_status_logging = { sqs = {} }, role = { policy_statements = { FindStreams = { actions = ["logs:DescribeLogStreams"] } } } }
    }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_actions_and_not_actions" {
  command = plan

  variables {
    sns_topics = {
      main = { kms_master_key_id = "alias/alerts", delivery_status_logging = { sqs = {} }, role = { policy_statements = { FindStreams = { actions = ["logs:DescribeLogStreams"], not_actions = ["logs:PutLogEvents"], resources = ["*"] } } } }
    }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_condition_without_values" {
  command = plan

  variables {
    sns_topics = {
      main = { kms_master_key_id = "alias/alerts", delivery_status_logging = { sqs = {} }, role = { policy_statements = { FindStreams = { actions = ["logs:DescribeLogStreams"], resources = ["*"], conditions = [{ test = "StringEquals", variable = "aws:PrincipalOrgID", values = [] }] } } } }
    }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_the_same_condition_twice" {
  command = plan

  variables {
    sns_topics = {
      main = { kms_master_key_id = "alias/alerts", delivery_status_logging = { sqs = {} }, role = { policy_statements = { FindStreams = { actions = ["logs:DescribeLogStreams"], resources = ["*"], conditions = [{ test = "StringEquals", variable = "aws:PrincipalOrgID", values = ["o-a"] }, { test = "StringEquals", variable = "aws:PrincipalOrgID", values = ["o-b"] }] } } } }
    }
  }

  expect_failures = [var.sns_topics]
}

run "refuses_a_topic_whose_name_is_too_long_for_a_role" {
  command = plan

  variables {
    sns_topics = {
      "sns-ldo-euw2-tst-of-a-team-that-writes-the-whole-of-its-long-name-in-it" = { kms_master_key_id = "alias/alerts", delivery_status_logging = { sqs = {} } }
    }
  }

  expect_failures = [var.sns_topics]
}

# IAM does not tell capitals from small letters, and SNS does.
run "refuses_two_roles_of_the_same_name" {
  command = plan

  variables {
    sns_topics = {
      Main = { kms_master_key_id = "alias/alerts", delivery_status_logging = { sqs = {} }, role = {} }
      main = { kms_master_key_id = "alias/alerts", delivery_status_logging = { sqs = {} }, role = {} }
    }
  }

  expect_failures = [var.sns_topics]
}
