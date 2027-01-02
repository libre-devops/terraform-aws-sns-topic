# SNS topics keyed by name, with their policy and subscriptions, and with secure defaults: TLS only,
# signed with SHA256, and open to nobody outside the account. Each topic names its KMS key. The role that
# logs delivery status is made here unless one is brought. What others need is an output: the statements of
# a subscribed queue and of a KMS key, and the policies of whoever publishes and subscribes.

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

  # For the checks. A topic in kms_master_key_ids has a key of its own, whose ARN may not be known yet,
  # and no kms_master_key_id.
  unencrypted_topics = [for name, t in var.sns_topics : name if t.kms_master_key_id == ""]
  managed_key_topics = [for name, t in var.sns_topics : name if t.kms_master_key_id == null ? false : endswith(t.kms_master_key_id, "alias/aws/sns")]

  # The services that a topic's policy lets in. The statements of policy can each have another shape.
  publishing_services = {
    for name, t in var.sns_topics : name => distinct(concat(
      flatten(values(t.policy_statements)[*].services),
      flatten([for s in try(flatten([jsondecode(t.policy).Statement]), []) : s.Principal.Service if can(s.Principal.Service) && try(s.Effect, "") == "Allow"])
    ))
  }

  # The roles of each protocol that has its deliveries logged: the one that the module makes writes both
  # successes and failures, and brought ones are each for what they were given for. With the module's role no
  # rate is 0, which is what AWS answers then.
  feedback = {
    for name, t in var.sns_topics : name => {
      for protocol, l in t.delivery_status_logging : protocol => {
        success_role_arn = contains(keys(local.roles), name) ? aws_iam_role.this[name].arn : l.success_feedback_role_arn
        failure_role_arn = contains(keys(local.roles), name) ? aws_iam_role.this[name].arn : l.failure_feedback_role_arn
        sample_rate      = contains(keys(local.roles), name) ? coalesce(l.success_feedback_sample_rate, 0) : l.success_feedback_sample_rate
      }
    }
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

  application_success_feedback_role_arn    = try(local.feedback[each.key]["application"].success_role_arn, null)
  application_success_feedback_sample_rate = try(local.feedback[each.key]["application"].sample_rate, null)
  application_failure_feedback_role_arn    = try(local.feedback[each.key]["application"].failure_role_arn, null)

  firehose_success_feedback_role_arn    = try(local.feedback[each.key]["firehose"].success_role_arn, null)
  firehose_success_feedback_sample_rate = try(local.feedback[each.key]["firehose"].sample_rate, null)
  firehose_failure_feedback_role_arn    = try(local.feedback[each.key]["firehose"].failure_role_arn, null)

  http_success_feedback_role_arn    = try(local.feedback[each.key]["http"].success_role_arn, null)
  http_success_feedback_sample_rate = try(local.feedback[each.key]["http"].sample_rate, null)
  http_failure_feedback_role_arn    = try(local.feedback[each.key]["http"].failure_role_arn, null)

  lambda_success_feedback_role_arn    = try(local.feedback[each.key]["lambda"].success_role_arn, null)
  lambda_success_feedback_sample_rate = try(local.feedback[each.key]["lambda"].sample_rate, null)
  lambda_failure_feedback_role_arn    = try(local.feedback[each.key]["lambda"].failure_role_arn, null)

  sqs_success_feedback_role_arn    = try(local.feedback[each.key]["sqs"].success_role_arn, null)
  sqs_success_feedback_sample_rate = try(local.feedback[each.key]["sqs"].sample_rate, null)
  sqs_failure_feedback_role_arn    = try(local.feedback[each.key]["sqs"].failure_role_arn, null)

  # The role has its policies before the topic has the role.
  depends_on = [aws_iam_role_policy.this, aws_iam_role_policy_attachment.this]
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

# --- The role that logs delivery status -------------------------------------------------------------

# Nothing here may use aws_sns_topic.this, kms_master_key_ids or subscriptions. The log groups are made from
# names, and the topic waits for the role.
locals {
  # The name of every inline policy that the module writes itself: what logging needs, and
  # policy_statements.
  delivery_policy_name   = "delivery-status"
  statements_policy_name = "policy-statements"

  # Whether a role is made follows from two things that the caller writes, and never from an ARN.
  roles = { for name, t in var.sns_topics : name => t.role if t.role.create && length(t.delivery_status_logging) > 0 }

  # SNS chooses the names of the log groups: one for the topic, and one below it for what failed.
  # https://docs.aws.amazon.com/sns/latest/dg/topics-attrib-prereq.html
  log_group_names = {
    for name, t in var.sns_topics : name => [
      for suffix in ["", "/Failure"] : "sns/${local.region}/${local.account_id}/${local.topic_names[name]}${suffix}"
    ] if length(t.delivery_status_logging) > 0
  }

  # The log groups of a topic by ARN: its own, and everything below its name. A topic's name has no slash
  # in it, so neither is another topic's.
  log_group_arns = {
    for name, names in local.log_group_names : name => "arn:${local.partition}:logs:${local.region}:${local.account_id}:log-group:${names[0]}"
  }

  # SNS may assume the role for its own topic and no other. The page of this role shows no condition, and
  # the self-test proves that SNS still logs with this one.
  # https://docs.aws.amazon.com/sns/latest/dg/topics-attrib-prereq.html
  # https://docs.aws.amazon.com/IAM/latest/UserGuide/confused-deputy.html
  assume_role_policies = {
    for name in keys(local.roles) : name => jsonencode({
      Version = "2012-10-17"
      Statement = [{
        Sid       = "Sns"
        Effect    = "Allow"
        Action    = ["sts:AssumeRole"]
        Principal = { Service = ["sns.amazonaws.com"] }
        Condition = {
          ArnLike      = { "aws:SourceArn" = local.topic_arns[name] }
          StringEquals = { "aws:SourceAccount" = local.account_id }
        }
      }]
    })
  }

  delivery_policies = {
    for name in keys(local.roles) : name => jsonencode({
      Version = "2012-10-17"
      Statement = concat(
        [{
          Sid      = "WriteDeliveryStatus"
          Effect   = "Allow"
          Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
          Resource = ["${local.log_group_arns[name]}:*", "${local.log_group_arns[name]}/*"]
        }],
        # Left out when the groups are there already, so that one that was deleted does not come back
        # outside Terraform, with no retention.
        [
          for arn in var.sns_topics[name].delivery_status_log_groups_exist ? [] : [local.log_group_arns[name]] : {
            Sid      = "MakeLogGroups"
            Effect   = "Allow"
            Action   = ["logs:CreateLogGroup"]
            Resource = [arn, "${arn}:*", "${arn}/*"]
          }
        ]
      )
    })
  }

  # policy_statements as one policy. Conditions with the same test share its block, which is how IAM
  # has them.
  statements_policies = {
    for name, role in local.roles : name => jsonencode({
      Version = "2012-10-17"
      Statement = [
        for sid, s in role.policy_statements : merge(
          { Sid = sid, Effect = s.effect },
          { for key, values in { Action = s.actions, NotAction = s.not_actions, Resource = s.resources, NotResource = s.not_resources } : key => values if values != null },
          {
            for conditions in [s.conditions] : "Condition" => {
              for test in distinct([for c in conditions : c.test]) : test => { for c in conditions : c.variable => c.values if c.test == test }
            } if length(conditions) > 0
          }
        )
      ]
    }) if length(role.policy_statements) > 0
  }

  # What goes on the roles, keyed "<topic>/<policy>".
  inline_policies = merge([
    for name, role in local.roles : {
      for policy_name, json in merge(
        { (local.delivery_policy_name) = local.delivery_policies[name] },
        { for json in [lookup(local.statements_policies, name, null)] : local.statements_policy_name => json if contains(keys(local.statements_policies), name) },
        role.policies
      ) : "${name}/${policy_name}" => { topic = name, name = policy_name, json = json }
    }
  ]...)

  # Keyed by place in the list, because the ARN of a policy made in the same apply is not known at plan.
  managed_policies = merge([
    for name, role in local.roles : { for i, arn in role.policy_arns : "${name}/${i}" => { topic = name, arn = arn } }
  ]...)
}

# inline_policy and managed_policy_arns are left out: the two resources below hold a role's policies.
resource "aws_iam_role" "this" {
  for_each = local.roles

  name                  = each.value.name != null ? each.value.name : each.key
  path                  = each.value.path
  description           = each.value.description != null ? each.value.description : "Logs the delivery status of the topic ${each.key}."
  assume_role_policy    = local.assume_role_policies[each.key]
  max_session_duration  = each.value.max_session_duration
  permissions_boundary  = each.value.permissions_boundary
  force_detach_policies = each.value.force_detach_policies

  tags = merge(var.tags, each.value.tags)

  # The topic keeps its old role until it has the new one.
  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_iam_role_policy" "this" {
  for_each = local.inline_policies

  role   = aws_iam_role.this[each.value.topic].id
  name   = each.value.name
  policy = each.value.json

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_iam_role_policy_attachment" "this" {
  for_each = local.managed_policies

  role       = aws_iam_role.this[each.value.topic].id
  policy_arn = each.value.arn
}

# --- What whoever publishes and subscribes needs -----------------------------------------------------

locals {
  # The key of each topic in a list, which is empty without one of your own. Whoever publishes needs
  # nothing for the AWS managed key.
  topic_keys = {
    for name, t in var.sns_topics : name => [
      for key in [lookup(var.kms_master_key_ids, name, t.kms_master_key_id)] : key if key != "" && !endswith(key, "alias/aws/sns")
    ]
  }

  # An IAM policy names a key by its ARN, never by its id, and a key behind an alias by a condition.
  # https://docs.aws.amazon.com/kms/latest/developerguide/alias-authorization.html
  key_arns = {
    for name, keys in local.topic_keys : name => [
      for key in keys : startswith(key, "arn:") ? key : "arn:${local.partition}:kms:${local.region}:${local.account_id}:key/${key}" if !can(regex("(^|:)alias/", key))
    ]
  }
  key_aliases = {
    for name, keys in local.topic_keys : name => [
      for key in keys : {
        name = regex("alias/.+$", key)
        keys = startswith(key, "arn:") ? "${split("alias/", key)[0]}key/*" : "arn:${local.partition}:kms:${local.region}:${local.account_id}:key/*"
      } if can(regex("(^|:)alias/", key))
    ]
  }

  # One policy for each topic, and "*" for all of them. No topic can have that name.
  policy_topics = merge({ for name in keys(var.sns_topics) : name => [name] }, { "*" = keys(var.sns_topics) })

  # Publishing uses the key as whoever publishes, through SNS.
  # https://docs.aws.amazon.com/sns/latest/dg/sns-key-management.html
  publish_policies = {
    for policy, names in local.policy_topics : policy => jsonencode({
      Version = "2012-10-17"
      Statement = concat(
        [{
          Sid      = "PublishMessages"
          Effect   = "Allow"
          Action   = ["sns:Publish"]
          Resource = [for name in names : local.topic_arns[name]]
        }],
        [
          for arns in [distinct(flatten([for name in names : local.key_arns[name]]))] : {
            Sid       = "EncryptMessages"
            Effect    = "Allow"
            Action    = ["kms:Decrypt", "kms:GenerateDataKey*"]
            Resource  = arns
            Condition = { StringEquals = { "kms:ViaService" = "sns.${local.region}.amazonaws.com" } }
          } if length(arns) > 0
        ],
        [
          for aliases in [flatten([for name in names : local.key_aliases[name]])] : {
            Sid      = "EncryptMessagesByAlias"
            Effect   = "Allow"
            Action   = ["kms:Decrypt", "kms:GenerateDataKey*"]
            Resource = distinct(aliases[*].keys)
            Condition = {
              StringEquals               = { "kms:ViaService" = "sns.${local.region}.amazonaws.com" }
              "ForAnyValue:StringEquals" = { "kms:ResourceAliases" = distinct(aliases[*].name) }
            }
          } if length(aliases) > 0
        ]
      )
    })
  }

  subscribe_policies = {
    for name in keys(var.sns_topics) : name => jsonencode({
      Version = "2012-10-17"
      Statement = [{
        Sid      = "Subscribe"
        Effect   = "Allow"
        Action   = ["sns:Subscribe"]
        Resource = [local.topic_arns[name]]
      }]
    })
  }
}
