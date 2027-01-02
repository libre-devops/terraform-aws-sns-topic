# check blocks run after every plan and apply and emit a warning (without blocking) when an
# invariant is violated. They are the place to enforce module-wide consistency.

# The module does nothing without at least one topic.
check "has_sns_topics" {
  assert {
    condition     = length(var.sns_topics) > 0
    error_message = "No topics were supplied, so this module creates nothing."
  }
}

# Encryption with a KMS key is the baseline.
check "topics_are_encrypted" {
  assert {
    condition     = length(local.unencrypted_topics) == 0
    error_message = "These topics have kms_master_key_id = \"\", so their messages are not encrypted with a KMS key: ${join(", ", local.unencrypted_topics)}."
  }
}

# The AWS managed key encrypts, and nobody can say who may use it.
check "topics_have_a_key_of_their_own" {
  assert {
    condition     = length(local.managed_key_topics) == 0
    error_message = "These topics are encrypted with the AWS managed key, alias/aws/sns, whose policy cannot be changed, so no AWS service and no other account can publish to them: ${join(", ", local.managed_key_topics)}."
  }
}

# The topic policy is what refuses a message that is published without TLS.
check "tls_is_enforced" {
  assert {
    condition     = alltrue([for t in values(var.sns_topics) : t.enforce_tls])
    error_message = "These topics have enforce_tls = false, so their policy does not refuse messages published without TLS: ${join(", ", [for name, t in var.sns_topics : name if !t.enforce_tls])}."
  }
}

# The policy of the AWS managed key cannot be changed, so nothing can let a service use the key, and
# the topic policy alone is not enough.
check "services_can_use_the_key" {
  assert {
    condition     = alltrue([for name, services in local.publishing_services : length(services) == 0 || !contains(local.managed_key_topics, name)])
    error_message = "AWS services cannot publish to a topic that is encrypted with alias/aws/sns, because its key policy cannot let them use it. Give these topics a KMS key of your own, with kms_key_policy_statements in its policy: ${join(", ", [for name, services in local.publishing_services : "${name} (${join(", ", services)})" if length(services) > 0 && contains(local.managed_key_topics, name)])}."
  }
}

# An http endpoint gets every message in clear text, whatever the topic's encryption.
check "subscriptions_use_https" {
  assert {
    condition     = alltrue([for s in values(local.subscriptions) : s.protocol != "http"])
    error_message = "These subscriptions deliver over http, so their messages cross the network in clear text: ${join(", ", [for key, s in local.subscriptions : key if s.protocol == "http"])}. Use https."
  }
}

# Terraform cannot confirm an email subscription, and cannot delete one that nobody confirmed.
check "email_subscriptions_wait_for_a_person" {
  assert {
    condition     = alltrue([for s in values(local.subscriptions) : !startswith(s.protocol, "email")])
    error_message = "These email subscriptions deliver nothing until the person opens the message from AWS and confirms: ${join(", ", [for key, s in local.subscriptions : key if startswith(s.protocol, "email")])}. A destroy removes a subscription that was not confirmed from the state only, and AWS deletes it after 48 hours."
  }
}

# SNS makes the log groups of its delivery status when they are not there, and CloudWatch keeps them for
# ever. Whether a role of your own may make one is not known here.
check "delivery_status_logs_expire" {
  assert {
    condition     = alltrue([for t in values(var.sns_topics) : !t.role.create || length(t.delivery_status_logging) == 0 || t.delivery_status_log_groups_exist])
    error_message = "SNS makes the log groups for the delivery status of these topics by itself, with no retention, so their events are kept and charged for ever: ${join(", ", [for name, t in var.sns_topics : name if t.role.create && length(t.delivery_status_logging) > 0 && !t.delivery_status_log_groups_exist])}. Make the groups in delivery_status_log_group_names with libre-devops/cloudwatch-log-group/aws, and set delivery_status_log_groups_exist = true."
  }
}
