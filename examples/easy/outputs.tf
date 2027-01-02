output "names" {
  description = "Map of topic name to the name in AWS."
  value       = module.sns_topic.names
}
