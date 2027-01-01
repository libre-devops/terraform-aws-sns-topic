# The defaults of this module's SNS topics, and https for what they deliver to. In an HCP Terraform or Terraform
# Enterprise policy set they check every aws_sns_topic and aws_sns_topic_subscription in a plan, whichever module
# or resource block it comes from.
policy {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.67.0, < 7.0.0"
    }
  }
}

resource_policy "aws_sns_topic" "encrypted" {
  enforcement_level = "advisory"

  enforce {
    # SNS uses no KMS key when the argument is left out.
    condition     = attrs.kms_master_key_id != null && attrs.kms_master_key_id != ""
    error_message = "Set kms_master_key_id to alias/aws/sns, or to a KMS key of your own when an AWS service publishes to the topic, so that messages are encrypted with a KMS key."
  }
}

resource_policy "aws_sns_topic" "signs_with_sha256" {
  enforcement_level = "advisory"

  enforce {
    # SNS signs with SHA1, which is version 1, when the argument is left out.
    condition     = attrs.signature_version == 2
    error_message = "Set signature_version to 2, so that what the topic sends is signed with SHA256 and not with SHA1."
  }
}

resource_policy "aws_sns_topic_subscription" "no_clear_text" {
  enforcement_level = "advisory"

  enforce {
    condition     = attrs.protocol != "http"
    error_message = "Set protocol to https, so that messages are not delivered over the network in clear text."
  }
}
