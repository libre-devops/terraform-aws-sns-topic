<!--
  Header for the minimal example README. Edit this file, then run `just docs`
  (or ./Sort-LdoTerraform.ps1 -IncludeExamples) to regenerate the section between the markers.
  The example's main.tf is embedded into the README automatically (see .terraform-docs.yml).
-->
<div align="center">
  <a href="https://libredevops.org">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="https://libredevops.org/assets/libre-devops-white.png">
      <img alt="Libre DevOps" src="https://libredevops.org/assets/libre-devops-black.png" width="200">
    </picture>
  </a>
</div>

# Minimal example

**Billed while it exists:** the KMS key, [a dollar a month](https://aws.amazon.com/kms/pricing/) by the hour, and nothing while it waits
30 days to be deleted after a destroy. The topic, the role and two empty log groups have no charge.

The smallest call that brings its own role: a topic that logs each delivery to an SQS queue that failed, with
`role = { create = false }`. The role is made by the
[iam-role](https://github.com/libre-devops/terraform-aws-iam-role) module, and may write to the topic's two log groups and do nothing
else. Nothing is subscribed to the topic yet.

The plan warns about `source_account = false` on the role. The
[page of this role](https://docs.aws.amazon.com/sns/latest/dg/topics-attrib-prereq.html) shows no condition on the account.

The environment comes from the Terraform workspace (`terraform.workspace`), not a variable. Run it with
`just e2e minimal`, which applies the stack then always destroys it.

[![Terraform Registry](https://img.shields.io/badge/registry-libre--devops-7B42BC?logo=terraform&logoColor=white)](https://registry.terraform.io/namespaces/libre-devops)

<!-- BEGIN_TF_DOCS -->
## Example configuration

```hcl
data "aws_caller_identity" "current" {}

locals {
  region = lookup(var.regions, var.loc, "eu-west-2")

  key_name   = "kms-${var.short}-${var.loc}-${terraform.workspace}-sns-min-001"
  topic_name = "sns-${var.short}-${var.loc}-${terraform.workspace}-min-001"
  role_name  = "role-${var.short}-${var.loc}-${terraform.workspace}-sns-min-001"

  # SNS chooses these names: a log group for the topic, and one below it for what failed.
  log_group_name = "sns/${local.region}/${data.aws_caller_identity.current.account_id}/${local.topic_name}"
}

# The topic's key. Its policy is made from the topic module's output, and lets Amazon SNS use the key
# for this topic only.
module "kms" {
  source  = "libre-devops/kms-key/aws"
  version = "~> 6.0"

  kms_keys = {
    (local.key_name) = {
      policy_statements = module.sns_topic.kms_key_policy_statements[local.topic_name]
    }
  }
}

# The log groups for the delivery status, made before SNS would make them with no retention.
module "log_groups" {
  source  = "libre-devops/cloudwatch-log-group/aws"
  version = "~> 6.0"

  log_groups = {
    (local.log_group_name)            = {}
    "${local.log_group_name}/Failure" = {}
  }
}

# The role that logs the delivery status. SNS is not documented as saying which account it acts for, so
# there is no condition on that.
module "iam_role" {
  source  = "libre-devops/iam-role/aws"
  version = "~> 6.0"

  roles = {
    (local.role_name) = {
      description = "Logs the delivery status of ${local.topic_name}."
      trust       = { services = ["sns.amazonaws.com"], source_account = false }

      inline_policies = {
        write-delivery-status = {
          statements = {
            WriteDeliveryStatus = {
              actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
              resources = [for arn in values(module.log_groups.arns) : "${arn}:*"]
            }
          }
        }
      }
    }
  }
}

# Minimal call: one topic that brings the role which logs each delivery to a queue that failed.
# role = { create = false } says that the module makes none. The environment comes from the Terraform
# workspace (terraform.workspace), not a variable.
module "sns_topic" {
  source = "../../"

  sns_topics = {
    (local.topic_name) = {
      delivery_status_logging = {
        sqs = { failure_feedback_role_arn = module.iam_role.arns[local.role_name] }
      }
      role = { create = false }
    }
  }

  # The key is made from this module's output, so it is given beside sns_topics.
  kms_master_key_ids = {
    (local.topic_name) = module.kms.arns[local.key_name]
  }
}
```

## Requirements

| Name | Version |
| ---- | ------- |
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.17.0, < 2.0.0 |
| <a name="requirement_aws"></a> [aws](#requirement\_aws) | >= 6.67.0, < 7.0.0 |

## Providers

| Name | Version |
| ---- | ------- |
| <a name="provider_aws"></a> [aws](#provider\_aws) | >= 6.67.0, < 7.0.0 |

## Modules

| Name | Source | Version |
| ---- | ------ | ------- |
| <a name="module_iam_role"></a> [iam\_role](#module\_iam\_role) | libre-devops/iam-role/aws | ~> 6.0 |
| <a name="module_kms"></a> [kms](#module\_kms) | libre-devops/kms-key/aws | ~> 6.0 |
| <a name="module_log_groups"></a> [log\_groups](#module\_log\_groups) | libre-devops/cloudwatch-log-group/aws | ~> 6.0 |
| <a name="module_sns_topic"></a> [sns\_topic](#module\_sns\_topic) | ../../ | n/a |

## Resources

| Name | Type |
| ---- | ---- |
| [aws_caller_identity.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/caller_identity) | data source |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_loc"></a> [loc](#input\_loc) | Outfix: short AWS region code used in resource names (for example euw2). | `string` | `"euw2"` | no |
| <a name="input_regions"></a> [regions](#input\_regions) | Map of short region codes to AWS region names. | `map(string)` | <pre>{<br/>  "eun1": "eu-north-1",<br/>  "euw1": "eu-west-1",<br/>  "euw2": "eu-west-2",<br/>  "use1": "us-east-1"<br/>}</pre> | no |
| <a name="input_short"></a> [short](#input\_short) | Infix: short product code used in resource names. | `string` | `"ldo"` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_names"></a> [names](#output\_names) | Map of topic name to the name in AWS. |
| <a name="output_role_names"></a> [role\_names](#output\_role\_names) | Map of role name to the name of the role that the topic brings. |
<!-- END_TF_DOCS -->
