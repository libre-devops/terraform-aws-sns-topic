<!--
  Header for the complete example README. Edit this file, then run `just docs`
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

# Complete example

A standard topic that the EventBridge rules of this account can publish to, and a FIFO topic with content
based deduplication, both under one KMS key of your own. A queue takes the AWS Health events of the
first topic, as EventBridge wrote them, with a second queue for what could not be delivered. A FIFO queue
takes everything from the other. The environment comes from the Terraform workspace
(`terraform.workspace`), not a variable. Run it with `just e2e complete`, which applies the stack then
always destroys it.

The key's policy and the queues' policies are made from the outputs of this module, and the key and the
queues are given back in `kms_master_key_ids` and `subscriptions`. Inside `sns_topics` they would be a
cycle to Terraform.

The topics and the queues have no charge. The KMS key costs a dollar a month, billed pro rata by the
hour, and stays pending deletion for 7 days after a destroy, which costs nothing. SQS asks for 60
seconds between deleting a queue and making one with the same name, so a run straight after another
takes that much longer.

[![Terraform Registry](https://img.shields.io/badge/registry-libre--devops-7B42BC?logo=terraform&logoColor=white)](https://registry.terraform.io/namespaces/libre-devops)

<!-- BEGIN_TF_DOCS -->
## Example configuration

```hcl
locals {
  region = lookup(var.regions, var.loc, "eu-west-2")

  key_name = "kms-${var.short}-${var.loc}-${terraform.workspace}-sns-001"

  events_topic = "sns-${var.short}-${var.loc}-${terraform.workspace}-001"
  orders_topic = "sns-${var.short}-${var.loc}-${terraform.workspace}-002.fifo"

  events_queue      = "sqs-${var.short}-${var.loc}-${terraform.workspace}-sns-001"
  undelivered_queue = "sqs-${var.short}-${var.loc}-${terraform.workspace}-sns-002"
  orders_queue      = "sqs-${var.short}-${var.loc}-${terraform.workspace}-sns-003.fifo"
}

module "tags" {
  source  = "libre-devops/tags/aws"
  version = "~> 6.0"

  environment = "prd"
  cost_centre = "1888/67"
  owner       = "platform@example.com"

  deployed_branch = var.deployed_branch
  deployed_repo   = var.deployed_repo

  additional_tags = {
    Application = "terraform-aws-sns-topic"
    ManagedBy   = "Terraform"
  }
}

# The key of both topics. EventBridge cannot use the AWS managed key, and this key's policy lets it
# in. It is billed pro rata, by the hour, and not at all while it waits to be deleted: 7 days, the
# shortest AWS allows.
module "kms" {
  source  = "libre-devops/kms-key/aws"
  version = "~> 6.0"

  region = local.region
  tags   = module.tags.tags

  kms_keys = {
    (local.key_name) = {
      description             = "Messages of ${local.events_topic} and ${local.orders_topic}."
      deletion_window_in_days = 7
      policy_statements       = concat(module.sns_topic.kms_key_policy_statements[local.events_topic], module.sns_topic.kms_key_policy_statements[local.orders_topic])
    }
  }
}

# The queues. Each lets its own topic send to it and no other.
module "sqs_queue" {
  source  = "libre-devops/sqs-queue/aws"
  version = "~> 6.1"

  region = local.region
  tags   = module.tags.tags

  queues = {
    (local.events_queue) = {
      senders = module.sns_topic.queue_policy_statements[local.events_topic]
    }

    # Where the topic leaves what it could not deliver to the first queue.
    (local.undelivered_queue) = {
      is_dead_letter_queue      = true
      message_retention_seconds = 1209600
      senders                   = module.sns_topic.queue_policy_statements[local.events_topic]
    }

    (local.orders_queue) = {
      senders = module.sns_topic.queue_policy_statements[local.orders_topic]
    }
  }
}

# Complete call: a topic that EventBridge publishes to, with a queue that takes some of its messages,
# and a FIFO topic with a FIFO queue, both under a key of your own.
module "sns_topic" {
  source = "../../"

  region = local.region
  tags   = module.tags.tags

  sns_topics = {
    # The rules of this account may publish, and those of no other account.
    (local.events_topic) = {
      policy_statements = {
        EventBridge = { services = ["events.amazonaws.com"] }
      }

      tags = { Component = "Events" }
    }

    # The name makes it a FIFO topic. The same body again within 5 minutes is not delivered twice.
    (local.orders_topic) = {
      content_based_deduplication = true
    }
  }

  # The key and the queues are made from this module's outputs, so they are given apart from
  # sns_topics.
  kms_master_key_ids = {
    (local.events_topic) = module.kms.arns[local.key_name]
    (local.orders_topic) = module.kms.arns[local.key_name]
  }

  subscriptions = {
    # The queue gets the event as EventBridge wrote it, and only those of AWS Health.
    (local.events_topic) = {
      health-events = {
        protocol              = "sqs"
        endpoint              = module.sqs_queue.arns[local.events_queue]
        raw_message_delivery  = true
        filter_policy         = jsonencode({ source = ["aws.health"] })
        filter_policy_scope   = "MessageBody"
        dead_letter_queue_arn = module.sqs_queue.arns[local.undelivered_queue]
      }
    }

    (local.orders_topic) = {
      orders = {
        protocol             = "sqs"
        endpoint             = module.sqs_queue.arns[local.orders_queue]
        raw_message_delivery = true
      }
    }
  }
}
```

## Requirements

| Name | Version |
| ---- | ------- |
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.17.0, < 2.0.0 |
| <a name="requirement_aws"></a> [aws](#requirement\_aws) | >= 6.67.0, < 7.0.0 |

## Providers

No providers.

## Modules

| Name | Source | Version |
| ---- | ------ | ------- |
| <a name="module_kms"></a> [kms](#module\_kms) | libre-devops/kms-key/aws | ~> 6.0 |
| <a name="module_sns_topic"></a> [sns\_topic](#module\_sns\_topic) | ../../ | n/a |
| <a name="module_sqs_queue"></a> [sqs\_queue](#module\_sqs\_queue) | libre-devops/sqs-queue/aws | ~> 6.1 |
| <a name="module_tags"></a> [tags](#module\_tags) | libre-devops/tags/aws | ~> 6.0 |

## Resources

No resources.

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_deployed_branch"></a> [deployed\_branch](#input\_deployed\_branch) | Git branch the deployment came from. Auto-filled in CI from TF\_VAR\_deployed\_branch. | `string` | `""` | no |
| <a name="input_deployed_repo"></a> [deployed\_repo](#input\_deployed\_repo) | Repository URL the deployment came from. Auto-filled in CI from TF\_VAR\_deployed\_repo. | `string` | `""` | no |
| <a name="input_loc"></a> [loc](#input\_loc) | Outfix: short AWS region code used in resource names (for example euw2). | `string` | `"euw2"` | no |
| <a name="input_regions"></a> [regions](#input\_regions) | Map of short region codes to AWS region names. | `map(string)` | <pre>{<br/>  "eun1": "eu-north-1",<br/>  "euw1": "eu-west-1",<br/>  "euw2": "eu-west-2",<br/>  "use1": "us-east-1"<br/>}</pre> | no |
| <a name="input_short"></a> [short](#input\_short) | Infix: short product code used in resource names. | `string` | `"ldo"` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_names"></a> [names](#output\_names) | Map of topic name to the name in AWS. |
| <a name="output_queue_names"></a> [queue\_names](#output\_queue\_names) | Map of queue name to the name in AWS. |
<!-- END_TF_DOCS -->
