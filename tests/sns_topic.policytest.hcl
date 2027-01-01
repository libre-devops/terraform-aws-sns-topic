policytest {
  targets = ["sns_topic.policy.hcl"]
}

# What the module builds when only the required inputs are given.
resource "aws_sns_topic" "module_defaults" {
  attrs = {
    kms_master_key_id = "alias/aws/sns"
    signature_version = 2
  }
}

resource "aws_sns_topic" "customer_key" {
  attrs = {
    kms_master_key_id = "arn:aws:kms:eu-west-2:111122223333:key/1234abcd-12ab-34cd-56ef-1234567890ab"
    signature_version = 2
  }
}

# The module's own way of turning encryption off.
resource "aws_sns_topic" "encryption_off" {
  expect_failure = true
  attrs = {
    kms_master_key_id = ""
    signature_version = 2
  }
}

# A hand-written topic that leaves the key out.
resource "aws_sns_topic" "key_left_out" {
  expect_failure = true
  attrs = {
    kms_master_key_id = null
    signature_version = 2
  }
}

resource "aws_sns_topic" "signs_with_sha1" {
  expect_failure = true
  attrs = {
    kms_master_key_id = "alias/aws/sns"
    signature_version = 1
  }
}

# A hand-written topic that leaves the version to SNS, which signs with SHA1.
resource "aws_sns_topic" "signature_left_out" {
  expect_failure = true
  attrs = {
    kms_master_key_id = "alias/aws/sns"
    signature_version = null
  }
}

resource "aws_sns_topic_subscription" "queue" {
  attrs = {
    protocol = "sqs"
  }
}

resource "aws_sns_topic_subscription" "https" {
  attrs = {
    protocol = "https"
  }
}

resource "aws_sns_topic_subscription" "http" {
  expect_failure = true
  attrs = {
    protocol = "http"
  }
}
