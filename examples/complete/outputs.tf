output "names" {
  description = "Map of topic name to the name in AWS."
  value       = module.sns_topic.names
}

output "queue_names" {
  description = "Map of queue name to the name in AWS."
  value       = module.sqs_queue.names
}
