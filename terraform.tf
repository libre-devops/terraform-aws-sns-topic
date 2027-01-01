terraform {
  required_version = ">= 1.17.0, < 2.0.0"

  required_providers {
    # 6.67.0 added maximum_message_size to aws_sns_topic.
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.67.0, < 7.0.0"
    }
  }
}
