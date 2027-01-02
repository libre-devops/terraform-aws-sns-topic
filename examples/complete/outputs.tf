output "names" {
  description = "Map of what each topic is for to its name in AWS."
  value = {
    events = module.sns_topic.names[local.events_topic]
    orders = module.sns_topic.names[local.orders_topic]
  }
}

output "publisher_role_names" {
  description = "Map of what each publisher role may publish to, one topic or every topic, to its name."
  value = {
    events = module.publisher_roles.names[local.events_publisher_role]
    every  = module.publisher_roles.names[local.every_publisher_role]
  }
}

output "queue_names" {
  description = "Map of what each queue takes to its name in AWS."
  value = {
    events      = module.sqs_queue.names[local.events_queue]
    orders      = module.sqs_queue.names[local.orders_queue]
    undelivered = module.sqs_queue.names[local.undelivered_queue]
  }
}

output "role_names" {
  description = "Map of topic name to the name of the role that the module made."
  value       = module.sns_topic.role_names
}
