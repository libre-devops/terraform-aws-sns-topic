# SNS topics keyed by name, with their policy and subscriptions, and with secure defaults: encrypted,
# TLS only, signed with SHA256, and open to nobody outside the account. The module also writes what a
# topic needs from others, as outputs: the statements of a subscribed queue and of a KMS key.

# The partition and the Region are in the provider already. The account id is asked of AWS.
data "aws_partition" "current" {}

data "aws_region" "current" {
  region = var.region
}

data "aws_caller_identity" "current" {}

# Nothing in this block may use aws_sns_topic.this, kms_master_key_ids or subscriptions. The queue and
# the key that are made from these statements have to exist before the subscription and the topic do.
locals {
  partition  = data.aws_partition.current.partition
  region     = data.aws_region.current.region
  account_id = data.aws_caller_identity.current.account_id

  # A FIFO topic's name ends in .fifo. The ending makes a topic FIFO, and fifo_topic adds it.
  fifo_topics = { for name, t in var.sns_topics : name => t.fifo_topic == true || endswith(name, ".fifo") }
  topic_names = { for name, fifo in local.fifo_topics : name => fifo && !endswith(name, ".fifo") ? "${name}.fifo" : name }
  topic_arns  = { for name, topic_name in local.topic_names : name => "arn:${local.partition}:sns:${local.region}:${local.account_id}:${topic_name}" }

  # Goes in each Sid, so that the statements of several topics fit in one policy. In front of a label it
  # also keeps that Sid apart from the module's own, because it has no capital letters.
  sid_hashes = { for name, topic_name in local.topic_names : name => substr(sha256(topic_name), 0, 8) }

  # What holds a service to the resources and the accounts it may act for.
  source_conditions = {
    for name, t in var.sns_topics : name => {
      for label, s in t.policy_statements : label => concat(
        [for arns in [s.source_arns] : { test = "ArnLike", variable = "aws:SourceArn", values = arns } if length(arns) > 0],
        [for accounts in [s.source_accounts == null ? [local.account_id] : s.source_accounts] : { test = "StringEquals", variable = "aws:SourceAccount", values = accounts } if length(accounts) > 0]
      )
    }
  }

  # A statement for the services of an entry and one for its AWS principals, because an identity does
  # not send the keys that say which resource a service acts for. AWS turns an account id into the
  # ARN of the account's root, so the ARN is written here.
  caller_statements = {
    for name, t in var.sns_topics : name => concat(
      [
        for label, s in t.policy_statements : {
          sid        = label
          actions    = s.actions
          principal  = { Service = s.services }
          conditions = concat(local.source_conditions[name][label], s.conditions)
        } if length(s.services) > 0
      ],
      [
        for label, s in t.policy_statements : {
          sid        = length(s.services) > 0 ? "${label}Principals" : label
          actions    = s.actions
          principal  = { AWS = [for p in s.aws_principals : can(regex("^[0-9]{12}$", p)) ? "arn:${local.partition}:iam::${p}:root" : p] }
          conditions = s.conditions
        } if length(s.aws_principals) > 0
      ]
    )
  }

  statements = {
    for name, t in var.sns_topics : name => concat(
      # sns:Publish is the action of the documented statement. A topic policy takes no sns:*.
      [
        for arn in t.enforce_tls ? [local.topic_arns[name]] : [] : {
          Sid       = "DenyInsecureTransport"
          Effect    = "Deny"
          Principal = "*"
          Action    = "sns:Publish"
          Resource  = arn
          Condition = { Bool = { "aws:SecureTransport" = "false" } }
        }
      ],
      [
        for s in local.caller_statements[name] : merge(
          {
            Sid       = s.sid
            Effect    = "Allow"
            Principal = s.principal
            Action    = s.actions
            Resource  = local.topic_arns[name]
          },
          length(s.conditions) == 0 ? {} : {
            Condition = {
              for test in distinct(s.conditions[*].test) : test => {
                for variable, values in { for c in s.conditions : c.variable => c.values... if c.test == test } : variable => flatten(values)
              }
            }
          }
        )
      ],
      # A policy needs a statement. With nothing else to say, this leaves the topic to the IAM policies
      # of the account, as the policy that AWS gives a new topic does.
      [
        for arn in !t.enforce_tls && length(t.policy_statements) == 0 && t.policy == null ? [local.topic_arns[name]] : [] : {
          Sid       = "OwnerAccount"
          Effect    = "Allow"
          Principal = { AWS = "arn:${local.partition}:iam::${local.account_id}:root" }
          Action = [
            "sns:AddPermission", "sns:DeleteTopic", "sns:GetTopicAttributes", "sns:ListSubscriptionsByTopic",
            "sns:Publish", "sns:RemovePermission", "sns:SetTopicAttributes", "sns:Subscribe",
          ]
          Resource = arn
        }
      ]
    )
  }

  # The TLS statement comes first, then policy_statements, or the statements of policy.
  policies = {
    for name, t in var.sns_topics : name => (
      t.policy == null
      ? jsonencode({ Version = "2012-10-17", Statement = local.statements[name] })
      : jsonencode(merge(jsondecode(t.policy), { Statement = concat(local.statements[name], flatten([jsondecode(t.policy).Statement])) }))
    )
  }

  # The documented statement for a queue names the topic alone, and the account is in the topic's ARN.
  queue_policy_statements = {
    for name, arn in local.topic_arns : name => {
      "SnsTopic${local.sid_hashes[name]}" = {
        services        = ["sns.amazonaws.com"]
        source_arns     = [arn]
        source_accounts = []
        actions         = ["sqs:SendMessage"]
      }
    }
  }

  # In a key policy the resource * is the key itself. SNS uses the key for this topic only, and a
  # service for what it may publish for. EventBridge is apart: the key policy of a topic it publishes
  # to takes no source condition.
  kms_key_policy_statements = {
    for name, t in var.sns_topics : name => concat(
      [{
        sid        = "SnsTopic${local.sid_hashes[name]}"
        effect     = "Allow"
        actions    = ["kms:Decrypt", "kms:GenerateDataKey*"]
        resources  = ["*"]
        principals = [{ type = "Service", identifiers = ["sns.amazonaws.com"] }]
        conditions = [{ test = "StringEquals", variable = "kms:EncryptionContext:aws:sns:topicArn", values = [local.topic_arns[name]] }]
      }],
      [
        for label, s in t.policy_statements : {
          sid        = "Sns${local.sid_hashes[name]}${label}"
          effect     = "Allow"
          actions    = ["kms:Decrypt", "kms:GenerateDataKey*"]
          resources  = ["*"]
          principals = [{ type = "Service", identifiers = [for service in s.services : service if service != "events.amazonaws.com"] }]
          conditions = local.source_conditions[name][label]
        } if length(setsubtract(s.services, ["events.amazonaws.com"])) > 0
      ],
      [
        for service in distinct(flatten(values(t.policy_statements)[*].services)) : {
          sid        = "SnsEventBridge${local.sid_hashes[name]}"
          effect     = "Allow"
          actions    = ["kms:Decrypt", "kms:GenerateDataKey*"]
          resources  = ["*"]
          principals = [{ type = "Service", identifiers = [service] }]
          conditions = []
        } if service == "events.amazonaws.com"
      ]
    )
  }
}

locals {
  # Every subscription, from both inputs, keyed "<topic>/<label>".
  subscriptions = merge([
    for name, t in var.sns_topics : {
      for label, s in merge(t.subscriptions, lookup(var.subscriptions, name, {})) : "${name}/${label}" => merge(s, { topic = name, label = label })
    }
  ]...)

  # For the checks. A topic in kms_master_key_ids has a key of its own, whose ARN may not be known yet.
  unencrypted_topics = [for name, t in var.sns_topics : name if !contains(keys(var.kms_master_key_ids), name) && t.kms_master_key_id == ""]
  managed_key_topics = [for name, t in var.sns_topics : name if !contains(keys(var.kms_master_key_ids), name) && endswith(t.kms_master_key_id, "alias/aws/sns")]

  # The services that a topic's policy lets in. The statements of policy can each have another shape.
  publishing_services = {
    for name, t in var.sns_topics : name => distinct(concat(
      flatten(values(t.policy_statements)[*].services),
      flatten([for s in try(flatten([jsondecode(t.policy).Statement]), []) : s.Principal.Service if can(s.Principal.Service) && try(s.Effect, "") == "Allow"])
    ))
  }
}

# policy is left out: aws_sns_topic_policy sets it. So is name_prefix, because the map key is the name.
resource "aws_sns_topic" "this" {
  for_each = var.sns_topics

  region = var.region
  tags   = merge(var.tags, each.value.tags)

  name                 = local.topic_names[each.key]
  display_name         = each.value.display_name
  maximum_message_size = each.value.maximum_message_size
  signature_version    = each.value.signature_version
  tracing_config       = each.value.tracing_config
  delivery_policy      = each.value.delivery_policy

  fifo_topic                  = local.fifo_topics[each.key]
  content_based_deduplication = each.value.content_based_deduplication
  fifo_throughput_scope       = each.value.fifo_throughput_scope
  archive_policy              = each.value.archive_policy

  kms_master_key_id = lookup(var.kms_master_key_ids, each.key, each.value.kms_master_key_id)

  application_success_feedback_role_arn    = try(each.value.delivery_status_logging["application"].success_feedback_role_arn, null)
  application_success_feedback_sample_rate = try(each.value.delivery_status_logging["application"].success_feedback_sample_rate, null)
  application_failure_feedback_role_arn    = try(each.value.delivery_status_logging["application"].failure_feedback_role_arn, null)

  firehose_success_feedback_role_arn    = try(each.value.delivery_status_logging["firehose"].success_feedback_role_arn, null)
  firehose_success_feedback_sample_rate = try(each.value.delivery_status_logging["firehose"].success_feedback_sample_rate, null)
  firehose_failure_feedback_role_arn    = try(each.value.delivery_status_logging["firehose"].failure_feedback_role_arn, null)

  http_success_feedback_role_arn    = try(each.value.delivery_status_logging["http"].success_feedback_role_arn, null)
  http_success_feedback_sample_rate = try(each.value.delivery_status_logging["http"].success_feedback_sample_rate, null)
  http_failure_feedback_role_arn    = try(each.value.delivery_status_logging["http"].failure_feedback_role_arn, null)

  lambda_success_feedback_role_arn    = try(each.value.delivery_status_logging["lambda"].success_feedback_role_arn, null)
  lambda_success_feedback_sample_rate = try(each.value.delivery_status_logging["lambda"].success_feedback_sample_rate, null)
  lambda_failure_feedback_role_arn    = try(each.value.delivery_status_logging["lambda"].failure_feedback_role_arn, null)

  sqs_success_feedback_role_arn    = try(each.value.delivery_status_logging["sqs"].success_feedback_role_arn, null)
  sqs_success_feedback_sample_rate = try(each.value.delivery_status_logging["sqs"].success_feedback_sample_rate, null)
  sqs_failure_feedback_role_arn    = try(each.value.delivery_status_logging["sqs"].failure_feedback_role_arn, null)
}

# Every topic has one, so that a policy whose text is not known at plan never decides what is made.
resource "aws_sns_topic_policy" "this" {
  for_each = var.sns_topics

  region = var.region
  arn    = aws_sns_topic.this[each.key].arn
  policy = local.policies[each.key]
}

# jsonencode is never null, even when a value in it is not known until apply.
resource "aws_sns_topic_data_protection_policy" "this" {
  for_each = { for name, t in var.sns_topics : name => t if t.data_protection_policy != null }

  region = var.region
  arn    = aws_sns_topic.this[each.key].arn
  policy = each.value.data_protection_policy
}

resource "aws_sns_topic_subscription" "this" {
  for_each = local.subscriptions

  region = var.region

  topic_arn             = aws_sns_topic.this[each.value.topic].arn
  protocol              = each.value.protocol
  endpoint              = each.value.endpoint
  subscription_role_arn = each.value.subscription_role_arn

  raw_message_delivery = each.value.raw_message_delivery
  filter_policy        = each.value.filter_policy
  filter_policy_scope  = each.value.filter_policy_scope
  delivery_policy      = each.value.delivery_policy
  replay_policy        = each.value.replay_policy
  redrive_policy       = each.value.dead_letter_queue_arn == null ? null : jsonencode({ deadLetterTargetArn = each.value.dead_letter_queue_arn })

  confirmation_timeout_in_minutes = each.value.confirmation_timeout_in_minutes
  endpoint_auto_confirms          = each.value.endpoint_auto_confirms
}
