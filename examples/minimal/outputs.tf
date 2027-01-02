output "names" {
  description = "Map of topic name to the name in AWS."
  value       = module.sns_topic.names
}

output "role_names" {
  description = "Map of role name to the name of the role that the topic brings."
  value       = module.iam_role.names
}
