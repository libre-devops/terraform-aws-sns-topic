data "aws_caller_identity" "current" {}

# The role or user Terraform is running as, without the session's name: who may assume the two publisher
# roles below.
data "aws_iam_session_context" "current" {
  arn = data.aws_caller_identity.current.arn
}

locals {
  region = lookup(var.regions, var.loc, "eu-west-2")

  key_name = "kms-${var.short}-${var.loc}-${terraform.workspace}-sns-001"

  events_topic = "sns-${var.short}-${var.loc}-${terraform.workspace}-001"
  orders_topic = "sns-${var.short}-${var.loc}-${terraform.workspace}-002.fifo"

  events_queue      = "sqs-${var.short}-${var.loc}-${terraform.workspace}-sns-001"
  undelivered_queue = "sqs-${var.short}-${var.loc}-${terraform.workspace}-sns-002"
  orders_queue      = "sqs-${var.short}-${var.loc}-${terraform.workspace}-sns-003.fifo"

  status_role           = "role-${var.short}-${var.loc}-${terraform.workspace}-sns-status"
  events_publisher_role = "role-${var.short}-${var.loc}-${terraform.workspace}-sns-events-publisher"
  every_publisher_role  = "role-${var.short}-${var.loc}-${terraform.workspace}-sns-every-publisher"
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

# The key of both topics. EventBridge cannot use the AWS managed key, and this key's policy lets it
# in. It is billed pro rata, by the hour, and not at all while it waits to be deleted: 7 days, the
# shortest AWS allows.
module "kms" {
  source  = "libre-devops/kms-key/aws"
  version = "~> 6.0"

  region = local.region
  tags   = module.tags.tags

  kms_keys = {
    (local.key_name) = {
      description             = "Messages of ${local.events_topic} and ${local.orders_topic}."
      deletion_window_in_days = 7
      policy_statements       = concat(module.sns_topic.kms_key_policy_statements[local.events_topic], module.sns_topic.kms_key_policy_statements[local.orders_topic])
    }
  }
}

# The queues. Each lets its own topic send to it and no other.
module "sqs_queue" {
  source  = "libre-devops/sqs-queue/aws"
  version = "~> 6.1"

  region = local.region
  tags   = module.tags.tags

  queues = {
    (local.events_queue) = {
      senders = module.sns_topic.queue_policy_statements[local.events_topic]
    }

    # Where the topic leaves what it could not deliver to the first queue.
    (local.undelivered_queue) = {
      is_dead_letter_queue      = true
      message_retention_seconds = 1209600
      senders                   = module.sns_topic.queue_policy_statements[local.events_topic]
    }

    (local.orders_queue) = {
      senders = module.sns_topic.queue_policy_statements[local.orders_topic]
    }
  }
}

# The log groups for the delivery status of the first topic, by the names that SNS uses. SNS would make them
# itself, and keep the events for ever.
module "log_groups" {
  source  = "libre-devops/cloudwatch-log-group/aws"
  version = "~> 6.0"

  region = local.region
  tags   = module.tags.tags

  log_groups = {
    for name in module.sns_topic.delivery_status_log_group_names[local.events_topic] : name => { retention_in_days = 30 }
  }
}

# Complete call: a topic that EventBridge publishes to, with a queue that takes some of its messages,
# and a FIFO topic with a FIFO queue, both under a key of your own. The module makes the role that logs the
# first topic's deliveries.
module "sns_topic" {
  source = "../../"

  region = local.region
  tags   = module.tags.tags

  sns_topics = {
    # The rules of this account may publish, and those of no other account.
    (local.events_topic) = {
      policy_statements = {
        EventBridge = { services = ["events.amazonaws.com"] }
      }

      # Every delivery to a queue that failed is logged, and here every one that succeeded too.
      delivery_status_logging          = { sqs = { success_feedback_sample_rate = 100 } }
      delivery_status_log_groups_exist = true
      role = {
        name = local.status_role
        tags = { Component = "Delivery status" }
      }

      tags = { Component = "Events" }
    }

    # The name makes it a FIFO topic. The same body again within 5 minutes is not delivered twice.
    (local.orders_topic) = {
      content_based_deduplication = true
    }
  }

  # The key and the queues are made from this module's outputs, so they are given apart from
  # sns_topics.
  kms_master_key_ids = {
    (local.events_topic) = module.kms.arns[local.key_name]
    (local.orders_topic) = module.kms.arns[local.key_name]
  }

  subscriptions = {
    # The queue gets the event as EventBridge wrote it, and only those of AWS Health.
    (local.events_topic) = {
      health-events = {
        protocol              = "sqs"
        endpoint              = module.sqs_queue.arns[local.events_queue]
        raw_message_delivery  = true
        filter_policy         = jsonencode({ source = ["aws.health"] })
        filter_policy_scope   = "MessageBody"
        dead_letter_queue_arn = module.sqs_queue.arns[local.undelivered_queue]
      }
    }

    (local.orders_topic) = {
      orders = {
        protocol             = "sqs"
        endpoint             = module.sqs_queue.arns[local.orders_queue]
        raw_message_delivery = true
      }
    }
  }
}

# Who publishes. Each role holds one of the module's policies for publishers and nothing else, and whoever
# runs this apply may assume it. The self-test does, to show that each policy is enough and lets through
# nothing else.
module "publisher_roles" {
  source  = "libre-devops/iam-role/aws"
  version = "~> 6.0"

  tags = module.tags.tags

  roles = {
    (local.events_publisher_role) = {
      description     = "Publishes to ${local.events_topic}, and to no other topic."
      trust           = { aws_principals = [data.aws_iam_session_context.current.issuer_arn] }
      inline_policies = { publish = { json = module.sns_topic.publish_policy_json_by_topic[local.events_topic] } }
    }

    (local.every_publisher_role) = {
      description     = "Publishes to ${local.events_topic} and ${local.orders_topic}."
      trust           = { aws_principals = [data.aws_iam_session_context.current.issuer_arn] }
      inline_policies = { publish = { json = module.sns_topic.publish_policy_json } }
    }
  }
}
