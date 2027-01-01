# The ARNs are written by the module, so they are known at plan. depends_on is what makes a caller
# wait for the topic and its policy: S3 tests a topic when a notification is set, and refuses one
# that it cannot publish to.
output "arns" {
  description = "Map of topic name to ARN, known at plan. This is what other modules and IAM policies take as the topic. What takes it is made once the topic and its policy are there."
  value       = local.topic_arns
  depends_on  = [aws_sns_topic.this, aws_sns_topic_policy.this]
}

output "ids" {
  description = "Map of topic name to id, which for a topic is its ARN as AWS returned it."
  value       = { for name, t in aws_sns_topic.this : name => t.id }
}

output "kms_key_policy_statements" {
  description = "Map of topic name to the statements that the policy of a KMS key of your own needs, as policy_statements of libre-devops/kms-key/aws takes them: for Amazon SNS, and for each service that policy_statements lets publish. Written from names, so the key can be made in the same apply and given in kms_master_key_ids. Services that are let in by policy are not in it."
  value       = local.kms_key_policy_statements
}

output "names" {
  description = "Map of topic name to the name of the topic in AWS, which has .fifo on the end for a FIFO topic."
  value       = { for name, t in aws_sns_topic.this : name => t.name }
}

output "policies" {
  description = "Map of topic name to the topic policy, as JSON."
  value       = { for name, p in aws_sns_topic_policy.this : name => p.policy }
}

output "queue_policy_statements" {
  description = "Map of topic name to what a subscribed queue, or the dead-letter queue of a subscription, needs in its policy, as senders of libre-devops/sqs-queue/aws takes it. Merge it with senders of your own. Written from names, so the queue can be made in the same apply and given in subscriptions."
  value       = local.queue_policy_statements
}

output "sns_topics" {
  description = "Map of topic name to the whole topic resource, with the topic policy as JSON in policy and the ARN of each subscription in subscription_arns."
  value = {
    for name, t in aws_sns_topic.this : name => merge(t, {
      policy            = aws_sns_topic_policy.this[name].policy
      subscription_arns = { for s in values(local.subscriptions) : s.label => aws_sns_topic_subscription.this["${name}/${s.label}"].arn if s.topic == name }
    })
  }
}

output "subscription_arns" {
  description = "Map of topic name to a map of subscription label to ARN."
  value = {
    for name in keys(var.sns_topics) : name => { for s in values(local.subscriptions) : s.label => aws_sns_topic_subscription.this["${name}/${s.label}"].arn if s.topic == name }
  }
}
