<!--
  Keep the title and badges OUTSIDE the centered <div>: the Terraform Registry's markdown renderer
  does not parse markdown inside an HTML block, so a # heading or [![badge]] in the div renders as
  literal text on the registry. Only the logo (HTML) goes in the div.
-->
<div align="center">
  <a href="https://libredevops.org">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="https://libredevops.org/assets/libre-devops-white.png">
      <img alt="Libre DevOps" src="https://libredevops.org/assets/libre-devops-black.png" width="300">
    </picture>
  </a>
</div>

# Terraform AWS SNS Topic

SNS topics keyed by name, with their policy and subscriptions: encrypted with a key of your own, TLS only and signed with SHA256, with the role that logs delivery status and the policies that publishers, queues and a KMS key need.

[![CI](https://github.com/libre-devops/terraform-aws-sns-topic/actions/workflows/ci.yml/badge.svg)](https://github.com/libre-devops/terraform-aws-sns-topic/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/libre-devops/terraform-aws-sns-topic?sort=semver&label=release)](https://github.com/libre-devops/terraform-aws-sns-topic/releases/latest)
[![Terraform Registry](https://img.shields.io/badge/registry-libre--devops-7B42BC?logo=terraform&logoColor=white)](https://registry.terraform.io/namespaces/libre-devops)
[![License](https://img.shields.io/github/license/libre-devops/terraform-aws-sns-topic)](./LICENSE)

---

## Overview

A topic takes a message once and delivers it to everything subscribed to it: queues, functions, HTTPS
endpoints and people. The key of the `sns_topics` map is the topic's name. Each topic names the KMS key
that [encrypts its messages](https://docs.aws.amazon.com/sns/latest/dg/sns-server-side-encryption.html),
which SNS does only when it is asked, and a topic without one is refused at plan:

| Key | Where it goes | Good to know |
|-----|---------------|--------------|
| A key of your own, made in the same apply | `kms_master_key_ids` | [The policy it needs](#a-kms-key-of-your-own) is an output of this module. |
| A key of your own that exists already | `kms_master_key_id` of the topic | By ARN, id or alias. |
| The AWS managed key | `kms_master_key_id = "alias/aws/sns"` | No charge. Its policy [cannot be changed](https://docs.aws.amazon.com/kms/latest/developerguide/concepts.html), so no AWS service and no other account can publish under it. |
| None | `kms_master_key_id = ""` | Leaves the [disk encryption](https://docs.aws.amazon.com/sns/latest/dg/sns-data-encryption.html) of SNS. |

The rest of a topic is built with these defaults:

| Setting | Default | Why |
|---------|---------|-----|
| `enforce_tls` | true | The topic policy [denies every message published without TLS](https://docs.aws.amazon.com/sns/latest/dg/sns-security-best-practices.html#enforce-encryption-data-in-transit). |
| `signature_version` | 2 | What the topic sends is [signed with SHA256](https://docs.aws.amazon.com/sns/latest/dg/sns-verify-signature-of-message.html). SNS uses 1, which is SHA1. |
| `policy_statements` | none | Nobody outside the account can publish. IAM decides for the identities inside it. |
| `policy_statements.*.source_accounts` | this account | A service cannot publish for an alarm, bucket or rule in somebody else's account. |
| `role.create` | true | A topic with `delivery_status_logging` gets [a role to log it with](#delivery-status), which can do nothing else. A topic without it needs none and gets none. |
| `delivery_status_logging.*.success_feedback_sample_rate` | 0 | Every delivery that failed [is logged](https://docs.aws.amazon.com/sns/latest/dg/msg-status-sdk.html). Those that succeeded are logged only when asked for, because [logs are charged](https://aws.amazon.com/cloudwatch/pricing/) by the GB. |

Each default can be changed for a topic. The module warns at plan when a topic has no key or the AWS
managed key, when it does not ask for TLS, when a service is let in that cannot use the topic's key, when SNS would make
log groups that never expire, and about `http` and email subscriptions. Every other setting is left to SNS unless you give it.

The outputs are maps by topic name. `arns` is what other modules take as the topic: it is written from
the name, so it is known at plan, and it waits for the topic policy. `names`, `ids`, `policies` and
`subscription_arns` are what was made, and `sns_topics` holds all of it. `role_arns` and `role_names` are the
roles that the module made. `queue_policy_statements` and
`kms_key_policy_statements` are [what the topic needs from others](#the-queue-the-key-and-the-topic-in-one-apply), and
`publish_policy_json`, `publish_policy_json_by_topic` and `subscribe_policy_json_by_topic` are
[what others need to use it](#who-can-publish).

### Upgrading from 6.0.x

Only a topic with `delivery_status_logging` has something to change, because the module makes its role now. To
keep the roles that you bring, add one line to the topic:

```hcl
    "sns-ldo-euw2-prd-alarms" = {
      role = { create = false }
      # The rest stays as it is.
    }
```

It then plans as before. Without that line the plan stops with an error that names the topic and the line to
add. To use the module's role instead, take your roles' ARNs out. The topic changes in place to the new role.

A protocol with no role at all, such as `{ sqs = {} }`, did nothing in 6.0.x. It logs failed deliveries now.

### Who can publish

IAM decides for the roles and users of the account. An AWS service, or another account, needs a
statement in the topic policy, and `policy_statements` writes it:

| Publisher | `services` | `source_arns` | Good to know |
|-----------|------------|---------------|--------------|
| [CloudWatch alarm](https://docs.aws.amazon.com/AmazonCloudWatch/latest/monitoring/Notify_Users_Alarm_Changes.html) | `cloudwatch.amazonaws.com` | the alarm, or `alarm:*` for all of them | |
| [S3 event notification](https://docs.aws.amazon.com/AmazonS3/latest/userguide/grant-destinations-permissions-to-s3.html) | `s3.amazonaws.com` | the bucket | A [standard topic](https://docs.aws.amazon.com/AmazonS3/latest/userguide/notification-how-to-event-types-and-destinations.html) in the bucket's Region. A bucket's ARN has no account id in it, so the account condition matters here. |
| [EventBridge rule](https://docs.aws.amazon.com/eventbridge/latest/userguide/eb-use-resource-based.html#eb-sns-permissions) | `events.amazonaws.com` | leave out | The account condition is the one that EventBridge is [listed as supporting](https://docs.aws.amazon.com/sns/latest/dg/sns-access-policy-use-cases.html). |

For a role or user of the account, `publish_policy_json_by_topic["<topic>"]` is the IAM policy it needs, and
`publish_policy_json` the one for every topic of the call:

- It has `sns:Publish` on the topic, and
  [`kms:GenerateDataKey*` and `kms:Decrypt`](https://docs.aws.amazon.com/sns/latest/dg/sns-key-management.html) on a key of your own,
  which work [through SNS](https://docs.aws.amazon.com/kms/latest/developerguide/conditions-kms.html) only. The key's policy has to
  [let IAM decide](https://docs.aws.amazon.com/kms/latest/developerguide/key-policy-default.html) too, as that of
  [terraform-aws-kms-key](https://github.com/libre-devops/terraform-aws-kms-key) does.
- A key given by alias is allowed [by its alias](https://docs.aws.amazon.com/kms/latest/developerguide/alias-authorization.html). The policy
  follows the alias to another key.
- `subscribe_policy_json_by_topic["<topic>"]` is for whoever subscribes, such as the owner of a queue in
  [another account](https://docs.aws.amazon.com/sns/latest/dg/sns-send-message-to-sqs-cross-account.html). That account also needs a statement in
  `policy_statements`, with `actions = ["sns:Subscribe"]` and the account in `aws_principals`.

More about the topic policy:

- A bucket takes the ARN of its topic and the topic the ARN of the bucket, which Terraform sees as a
  cycle. Write the bucket's ARN from its name: `arn:aws:s3:::<bucket>`.
- `aws_principals` lets in another account, or a role in it, which needs an IAM policy of its own too.
- `policy` takes a whole document in place of `policy_statements`, with the TLS statement put in front.
  A topic has one policy and the module writes it, so an `aws_sns_topic_policy` of your own on the same
  topic would replace it.
- A topic policy takes [30 KB and 100 statements](https://docs.aws.amazon.com/sns/latest/dg/sns-access-policy-language-api-permissions-reference.html),
  and no wildcard in an action.

### A KMS key of your own

Several AWS services can publish to an encrypted topic only when its key's policy
[lets the service in](https://docs.aws.amazon.com/sns/latest/dg/sns-key-management.html#compatibility-with-aws-services), and the policy of
`alias/aws/sns` [cannot be changed](https://repost.aws/knowledge-center/cloudwatch-configure-alarm-sns). An
alarm then has a topic that lets it in and a key that does not. `kms_key_policy_statements` is what
the policy of your own key needs, for
[terraform-aws-kms-key](https://github.com/libre-devops/terraform-aws-kms-key):

- `kms:Decrypt` and `kms:GenerateDataKey*` for SNS itself, [for this topic only](https://docs.aws.amazon.com/sns/latest/dg/sns-enable-encryption-for-topic.html).
- The same for each service in `policy_statements`, held to the same sources. EventBridge gets a
  statement with no condition, because a key policy
  [does not support one](https://docs.aws.amazon.com/sns/latest/dg/sns-key-management.html#compatibility-with-aws-services) for it.

A role of your own that publishes needs the two actions on the key in its IAM policy, which
[`publish_policy_json`](#who-can-publish) has. Some sources, such
as EC2 Auto Scaling, AWS Config and CodePipeline, use
[a role in the key policy](https://docs.aws.amazon.com/sns/latest/dg/sns-key-management.html#compatibility-with-aws-services) and not a service
principal: write that statement yourself. Encryption covers the
[body of a message](https://docs.aws.amazon.com/sns/latest/dg/sns-server-side-encryption.html#what-does-sse-encrypt), not its attributes or the topic's name.

### The queue, the key and the topic in one apply

A queue's policy names the topic, and the topic's subscription names the queue. A key's policy names the
topic, and the topic names the key. Terraform refuses both as a cycle when they go through
`sns_topics`, so what is made from this module's outputs is given beside it:

| Made from | Given back in |
|-----------|---------------|
| `queue_policy_statements`, as `senders` of [terraform-aws-sqs-queue](https://github.com/libre-devops/terraform-aws-sqs-queue) | `subscriptions` |
| `kms_key_policy_statements`, as `policy_statements` of terraform-aws-kms-key | `kms_master_key_ids` |

Both outputs are written from names, and wait for nothing. A queue or a key that exists already can go
in `sns_topics`, as `subscriptions` and `kms_master_key_id` of the topic. The
[complete example](./examples/complete) has one of each.

### Subscriptions

- `dead_letter_queue_arn` sets aside what could not be delivered. The queue has to be in
  [the same account and Region](https://docs.aws.amazon.com/sns/latest/dg/sns-dead-letter-queues.html), and needs `queue_policy_statements`
  too. A FIFO topic takes a FIFO queue there.
- `raw_message_delivery` leaves out the SNS envelope, for
  [SQS, Firehose and HTTP or HTTPS](https://docs.aws.amazon.com/sns/latest/dg/sns-large-payload-raw-message-delivery.html) endpoints.
- `filter_policy` looks at the message attributes. `filter_policy_scope = "MessageBody"` looks at
  [the body](https://docs.aws.amazon.com/sns/latest/dg/sns-message-filtering-scope.html), which has to be JSON. A filter takes
  [five keys](https://docs.aws.amazon.com/sns/latest/dg/subscription-filter-policy-constraints.html).
- A queue under a key of your own needs `sns.amazonaws.com` in
  [that key's policy](https://docs.aws.amazon.com/sns/latest/dg/sns-enable-encryption-for-topic-sqs-queue-subscriptions.html) too. A queue with
  the default encryption needs nothing more.
- A Lambda function needs a [permission](https://docs.aws.amazon.com/lambda/latest/dg/with-sns.html) for `sns.amazonaws.com` with the topic as
  the source: `permissions` of [terraform-aws-lambda-function](https://github.com/libre-devops/terraform-aws-lambda-function).
- An email subscription delivers nothing until the person confirms it, and the same goes for an
  HTTPS endpoint that does not confirm by itself. Terraform
  [cannot delete one that is still waiting](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/sns_topic_subscription):
  a destroy takes it out of the state, and AWS
  [deletes it after 48 hours](https://docs.aws.amazon.com/sns/latest/dg/sns-delete-subscription-topic.html).

### Delivery status

`delivery_status_logging` logs in CloudWatch Logs what became of each delivery, by
[kind of endpoint](https://docs.aws.amazon.com/sns/latest/dg/sns-topic-attributes.html): `application`, `firehose`, `http`, `lambda` or `sqs`.
Email and SMS are not among them. SNS logs with a role, which the module makes and names after the topic:

```hcl
    "sns-ldo-euw2-prd-alarms" = {
      delivery_status_logging          = { sqs = {} }
      delivery_status_log_groups_exist = true
    }
```

- SNS chooses the names of the log groups: [`sns/<region>/<account id>/<topic>`](https://docs.aws.amazon.com/sns/latest/dg/topics-attrib-prereq.html),
  and the same with `/Failure` for what failed. It makes them when they are not there, and CloudWatch keeps
  their events [for ever](https://docs.aws.amazon.com/AmazonCloudWatch/latest/logs/Working-with-log-groups-and-streams.html).
- So make them first, from `delivery_status_log_group_names`, with
  [terraform-aws-cloudwatch-log-group](https://github.com/libre-devops/terraform-aws-cloudwatch-log-group), as the
  [complete example](./examples/complete) does. `delivery_status_log_groups_exist = true` then takes `logs:CreateLogGroup`
  [off the role](https://docs.aws.amazon.com/sns/latest/dg/topics-attrib-prereq.html).
- The role has one policy, `delivery-status`, for the log groups of its own topic. SNS may assume it for
  that topic in this account and no other: the trust has `aws:SourceArn` and `aws:SourceAccount`, as the
  [confused deputy page of IAM](https://docs.aws.amazon.com/IAM/latest/UserGuide/confused-deputy.html) asks of a
  role that a service assumes.
- A role's name has [up to 64 characters](https://docs.aws.amazon.com/IAM/latest/UserGuide/reference_iam-quotas.html) and a topic's
  [up to 256](https://docs.aws.amazon.com/sns/latest/api/API_CreateTopic.html), so a longer topic name needs `role.name`.
- `role` also takes a path, a permissions boundary, tags, and more policies in `policy_arns`, `policies` and
  `policy_statements`.
- To bring roles, set `role = { create = false }` and give their ARNs for each protocol, as
  `success_feedback_role_arn`, `failure_feedback_role_arn` or both. A role made in the same apply needs the names of
  the log groups written out, because `delivery_status_log_group_names` would be a cycle to Terraform. The
  [minimal example](./examples/minimal) does this.

### FIFO topics

`.fifo` at the end of the name makes a FIFO topic, and `fifo_topic = true` adds the ending for you. It
delivers to [SQS queues only](https://docs.aws.amazon.com/sns/latest/dg/fifo-message-delivery.html), of either kind: a FIFO queue keeps the order.
`archive_policy` keeps messages for [1 to 365 days](https://docs.aws.amazon.com/sns/latest/dg/message-archiving-and-replay-topic-owner.html) to
replay, at a charge, and a topic with one cannot be deleted until it is taken off.

### Limits and cost

- A message over 256 KiB, which `maximum_message_size` can allow, is delivered to
  [SQS, Lambda and Firehose only](https://docs.aws.amazon.com/sns/latest/dg/large-message-payloads.html), and by a topic with up to 100
  subscriptions.
- `data_protection_policy` is for accounts that use it already. Message data protection has been
  [closed to new customers](https://docs.aws.amazon.com/sns/latest/dg/sns-message-data-protection-availability-change.html) since 30 April 2026.
- A standard topic is charged by the request: [the first million each month are free](https://aws.amazon.com/sns/pricing/),
  every 64 KB of a message is a request, and delivery to SQS and Lambda has no charge. A FIFO topic has
  rates of its own. A key of your own is [a dollar a month](https://aws.amazon.com/kms/pricing/), for as
  many topics as use it.
- A new name makes a new topic, and [the subscriptions of the old one go with it](https://docs.aws.amazon.com/sns/latest/api/API_DeleteTopic.html).

## Azure equivalent

| Azure | AWS | Notes |
|-------|-----|-------|
| Azure Service Bus topic and its subscriptions | Amazon SNS topic and its subscriptions | A Service Bus subscription holds its messages until they are read. An SNS subscription pushes them, so subscribe an Amazon SQS queue to hold them. |
| Service Bus topic filters | Filter policy of a subscription | `filter_policy`. |
| Azure Event Grid custom topic and event subscriptions | Amazon SNS topic that delivers to queues, functions and HTTPS endpoints | |
| Azure Monitor action group | Amazon SNS topic as the action of a CloudWatch alarm | The alarm is not in this module. |
| Dead-letter queue of a Service Bus subscription | Redrive policy of a subscription | `dead_letter_queue_arn`. The queue is one of your own. |
| Customer-managed key on a Service Bus namespace | AWS KMS key on the topic | `kms_master_key_id` and `kms_master_key_ids`. |
| System-assigned managed identity | The IAM role that logs delivery status | Made here for a topic with `delivery_status_logging`. |
| User-assigned managed identity | IAM roles of your own | `role = { create = false }` and the roles' ARNs. |
| Azure Service Bus Data Sender role | IAM policy with `sns:Publish` | `publish_policy_json` and `publish_policy_json_by_topic`. |
| Event Grid delivery failure logs in a Log Analytics workspace | Delivery status in Amazon CloudWatch Logs | `delivery_status_logging`. The log groups are not in this module. |
| Service Bus queue | Amazon SQS queue | Not in this module. See [terraform-aws-sqs-queue](https://github.com/libre-devops/terraform-aws-sqs-queue). |
| None | Message data protection policy | `data_protection_policy`. |

Libre DevOps Azure modules: [terraform-azurerm-service-bus](https://github.com/libre-devops/terraform-azurerm-service-bus),
[terraform-azurerm-event-grid](https://github.com/libre-devops/terraform-azurerm-event-grid) and
[terraform-azurerm-monitor-action-group](https://github.com/libre-devops/terraform-azurerm-monitor-action-group).

## Usage

```hcl
module "sns_topic" {
  source  = "libre-devops/sns-topic/aws"
  version = "~> 6.0"

  tags = module.tags.tags

  sns_topics = {
    # The alarms of this account may publish.
    "sns-ldo-euw2-prd-alarms" = {
      policy_statements = {
        Alarms = {
          services    = ["cloudwatch.amazonaws.com"]
          source_arns = ["arn:aws:cloudwatch:eu-west-2:111122223333:alarm:*"]
        }
      }
    }
  }

  # Made from this module's outputs, so given beside sns_topics.
  kms_master_key_ids = { "sns-ldo-euw2-prd-alarms" = module.kms.arns["kms-ldo-euw2-prd-alarms"] }

  subscriptions = {
    "sns-ldo-euw2-prd-alarms" = {
      on-call = { protocol = "sqs", endpoint = module.sqs_queue.arns["sqs-ldo-euw2-prd-on-call"] }
    }
  }
}

# An alarm cannot use the AWS managed key. This one lets it in.
module "kms" {
  source  = "libre-devops/kms-key/aws"
  version = "~> 6.0"

  kms_keys = {
    "kms-ldo-euw2-prd-alarms" = {
      policy_statements = module.sns_topic.kms_key_policy_statements["sns-ldo-euw2-prd-alarms"]
    }
  }
}

module "sqs_queue" {
  source  = "libre-devops/sqs-queue/aws"
  version = "~> 6.1"

  queues = {
    "sqs-ldo-euw2-prd-on-call" = {
      senders = module.sns_topic.queue_policy_statements["sns-ldo-euw2-prd-alarms"]
    }
  }
}
```

## Examples

- [`examples/easy`](./examples/easy) - one topic with the defaults, and its key.
- [`examples/minimal`](./examples/minimal) - a topic that brings the role which logs its failed deliveries.
- [`examples/complete`](./examples/complete) - a topic that EventBridge publishes to, with a queue that
  takes some of its messages and a log of every delivery, and a FIFO topic with a FIFO queue, both under a key
  of your own. Two roles publish with the module's policies.

## Terraform policy

[`policies`](./policies) holds [Terraform policies](https://developer.hashicorp.com/terraform/policy) for
the topics and subscriptions this module manages. In an HCP Terraform or Terraform Enterprise policy set
they check every plan, whichever module or resource block a topic comes from.

| Policy | Resource | What it asks for |
|--------|----------|------------------|
| `encrypted` | `aws_sns_topic` | Set `kms_master_key_id`, so that messages are encrypted with a KMS key. |
| `signs_with_sha256` | `aws_sns_topic` | Set `signature_version` to 2, so that what the topic sends is signed with SHA256. |
| `no_clear_text` | `aws_sns_topic_subscription` | Use `https` and not `http`. |

They warn and never stop a run, and the module works the same without them. To use them, copy the
folder at a release tag into the repository behind your policy set, and raise `enforcement_level` on
the ones that should stop a run. They need Terraform 1.17 or later. `just policy` checks them with
[`tfpolicy`](https://developer.hashicorp.com/terraform/policy/install), and the
[Terraform policy standards](https://libredevops.org/docs/documents/terraform-policy-standards) say how
they are written.

## Developing

Local work needs **PowerShell 7+** and **[`just`](https://github.com/casey/just)**, because the recipes
wrap the [LibreDevOpsHelpers](https://www.powershellgallery.com/packages/LibreDevOpsHelpers)
PowerShell module (the same engine the `libre-devops/terraform-aws` action runs in CI). Install
just with `brew install just`, or `uv tool add rust-just` then `uv run just <recipe>`.

Run `just` to list recipes: `just update-ldo-pwsh` (install or force-update LibreDevOpsHelpers from
PSGallery), `just validate`, `just scan` (Trivy only), `just pwsh-analyze` (PSScriptAnalyzer only),
`just schema-coverage` (every provider argument and block exposed; needs uv), `just plan`,
`just apply`, `just destroy`, `just e2e`, `just test`, `just policy` (the Terraform policies and
their tests; needs tfpolicy), and `just docs` (the plan/apply/destroy
recipes mirror the action; `just e2e` applies an example then always destroys it, defaulting to
`easy`, so nothing is left running). Releasing is also `just`:
`just increment-release [patch|minor|major]` bumps, tags, and publishes a GitHub release, and the
Terraform Registry picks up the tag.

## Security scan exceptions

This module is scanned with [Trivy](https://github.com/aquasecurity/trivy); HIGH and CRITICAL
findings fail the build. Any waiver is a deliberate, reviewed decision, never a way to quiet a
finding that should be fixed. Waivers live in [`.trivyignore.yaml`](./.trivyignore.yaml) (the
machine-applied source of truth, passed to Trivy with `--ignorefile`) and are mirrored in the table
below so the reason is auditable.

| Trivy ID | Resource | Finding | Justification |
|----------|----------|---------|---------------|
| _None_   |          |         |               |

To add an exception: add an entry to `.trivyignore.yaml` (`id`, optional `paths` to scope it, and a
`statement` recording why), then add a matching row here. Both the file and this table are reviewed
in the pull request.

## Reference

The Requirements, Providers, Inputs, Outputs, and Resources below are generated by `terraform-docs`.

<!-- BEGIN_TF_DOCS -->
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

No modules.

## Resources

| Name | Type |
| ---- | ---- |
| [aws_iam_role.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role_policy.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy_attachment.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy_attachment) | resource |
| [aws_sns_topic.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/sns_topic) | resource |
| [aws_sns_topic_data_protection_policy.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/sns_topic_data_protection_policy) | resource |
| [aws_sns_topic_policy.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/sns_topic_policy) | resource |
| [aws_sns_topic_subscription.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/sns_topic_subscription) | resource |
| [aws_caller_identity.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/caller_identity) | data source |
| [aws_partition.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/partition) | data source |
| [aws_region.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/region) | data source |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_kms_master_key_ids"></a> [kms\_master\_key\_ids](#input\_kms\_master\_key\_ids) | Map of topic name to the KMS key that encrypts its messages, for a key made in the same apply with<br/>this module's kms\_key\_policy\_statements in its policy. It is not in sns\_topics because the key's<br/>policy is worked out from sns\_topics, and Terraform refuses the circle. Give a key that exists<br/>already here or as kms\_master\_key\_id on the topic, not both. Every topic needs a key in one of<br/>the two. | `map(string)` | `{}` | no |
| <a name="input_region"></a> [region](#input\_region) | Region to create the topics in. Unset means the provider's region. | `string` | `null` | no |
| <a name="input_sns_topics"></a> [sns\_topics](#input\_sns\_topics) | SNS topics to create, keyed by name. A name is 1 to 256 letters, digits, hyphens and underscores.<br/>A name that ends in .fifo makes a FIFO topic, and the ending counts in the 256. fifo\_topic = true<br/>makes one too, and adds the ending to a name without it. A new name makes a new topic.<br/><br/>THE KEY: every topic names the KMS key that encrypts its messages, and a topic without one is<br/>refused. kms\_master\_key\_id takes a key that exists already, by ARN, id or alias. A key made in<br/>the same apply goes in kms\_master\_key\_ids. "alias/aws/sns" is the AWS managed key, which has no<br/>charge, and which no AWS service and no other account can publish under. "" uses no key, and<br/>leaves the disk encryption of SNS.<br/><br/>Secure defaults, each of which can be changed for a topic:<br/>- enforce\_tls = true: the topic policy denies every message that is published without TLS.<br/>- signature\_version = 2: what the topic sends is signed with SHA256. 1 is SHA1.<br/><br/>WHO MAY PUBLISH: IAM decides for the identities of this account. policy\_statements is for an AWS<br/>service or another account, keyed by a label of letters and digits, which becomes the statement's<br/>Sid:<br/>- services: service principals, such as cloudwatch.amazonaws.com. source\_arns are the resources<br/>  they may act for (* is a wildcard), and source\_accounts the accounts (this one, when unset).<br/>  Give [] only for a service that does not send aws:SourceAccount, with source\_arns.<br/>- aws\_principals: account ids, or the ARNs of roles, users and account roots.<br/>- actions: ["sns:Publish"].<br/>- conditions: more conditions, each with test, variable and values.<br/>policy is a JSON document of your own, in place of policy\_statements. The TLS statement goes in<br/>front of it.<br/><br/>SUBSCRIPTIONS: subscriptions is keyed by a label of your own. One whose queue or function is made<br/>in the same apply from this module's outputs goes in the subscriptions variable instead. protocol<br/>is sqs, lambda, firehose, https, http, email, email-json, sms or application, and endpoint is the<br/>ARN, address or number that takes the messages. A FIFO topic delivers to sqs only.<br/>- raw\_message\_delivery (false): the message as it was published, without the SNS envelope. For<br/>  sqs, firehose, https and http.<br/>- filter\_policy: JSON that says which messages to deliver. filter\_policy\_scope is<br/>  MessageAttributes, the default of SNS, or MessageBody.<br/>- dead\_letter\_queue\_arn: the queue that takes what could not be delivered, in the same account and<br/>  Region, and a FIFO queue for a FIFO topic.<br/>- subscription\_role\_arn: the role that SNS writes to Firehose with. firehose needs it.<br/>- delivery\_policy: JSON with the retries of an https or http endpoint.<br/>- replay\_policy: JSON that replays messages from the archive of a FIFO topic.<br/>- confirmation\_timeout\_in\_minutes (1) and endpoint\_auto\_confirms (false) are for https and http.<br/><br/>maximum\_message\_size (1024 to 1048576 bytes), display\_name (up to 100 characters, for sms and<br/>email), tracing\_config (PassThrough or Active, standard topics only) and delivery\_policy (JSON)<br/>are left to SNS when unset. content\_based\_deduplication, fifo\_throughput\_scope (Topic or<br/>MessageGroup) and archive\_policy (JSON) are for a FIFO topic. data\_protection\_policy is the JSON<br/>of a message data protection policy, which AWS closed to new customers.<br/><br/>DELIVERY STATUS: delivery\_status\_logging is keyed by application, firehose, http, lambda or sqs, the<br/>endpoints whose deliveries to log in CloudWatch Logs. { sqs = {} } logs every delivery to a queue that<br/>failed. success\_feedback\_sample\_rate (0) is the percentage of those that succeeded to log too.<br/>SNS chooses the names of the log groups. It makes them itself when they are not there, and then they<br/>are kept for ever. So make them first, from delivery\_status\_log\_group\_names, and set<br/>delivery\_status\_log\_groups\_exist = true (false), which takes the permission to make them off the role.<br/><br/>ROLE: a topic with delivery\_status\_logging gets a role that writes to its log groups, and no other topic<br/>gets one. role changes it: name (the topic's name, which a role takes up to 64 characters of), path,<br/>description, permissions\_boundary, max\_session\_duration, force\_detach\_policies, tags, and what it may do<br/>besides writing to the log groups, as policy\_arns, policies (JSON, keyed by policy name) and<br/>policy\_statements (keyed by Sid). With role = { create = false } the module makes none, and each protocol<br/>takes yours in success\_feedback\_role\_arn, failure\_feedback\_role\_arn or both.<br/><br/>tags are added to the module's tags. | <pre>map(object({<br/>    fifo_topic                  = optional(bool)<br/>    content_based_deduplication = optional(bool, false)<br/>    fifo_throughput_scope       = optional(string)<br/>    archive_policy              = optional(string)<br/><br/>    display_name         = optional(string)<br/>    maximum_message_size = optional(number)<br/>    signature_version    = optional(number, 2)<br/>    tracing_config       = optional(string)<br/>    delivery_policy      = optional(string)<br/><br/>    kms_master_key_id      = optional(string)<br/>    data_protection_policy = optional(string)<br/><br/>    enforce_tls = optional(bool, true)<br/>    policy_statements = optional(map(object({<br/>      services        = optional(list(string), [])<br/>      aws_principals  = optional(list(string), [])<br/>      source_arns     = optional(list(string), [])<br/>      source_accounts = optional(list(string))<br/>      actions         = optional(list(string), ["sns:Publish"])<br/>      conditions = optional(list(object({<br/>        test     = string<br/>        variable = string<br/>        values   = list(string)<br/>      })), [])<br/>    })), {})<br/>    policy = optional(string)<br/><br/>    subscriptions = optional(map(object({<br/>      protocol                        = string<br/>      endpoint                        = string<br/>      raw_message_delivery            = optional(bool, false)<br/>      filter_policy                   = optional(string)<br/>      filter_policy_scope             = optional(string)<br/>      dead_letter_queue_arn           = optional(string)<br/>      subscription_role_arn           = optional(string)<br/>      delivery_policy                 = optional(string)<br/>      replay_policy                   = optional(string)<br/>      confirmation_timeout_in_minutes = optional(number, 1)<br/>      endpoint_auto_confirms          = optional(bool, false)<br/>    })), {})<br/><br/>    delivery_status_logging = optional(map(object({<br/>      success_feedback_role_arn    = optional(string)<br/>      success_feedback_sample_rate = optional(number)<br/>      failure_feedback_role_arn    = optional(string)<br/>    })), {})<br/>    delivery_status_log_groups_exist = optional(bool, false)<br/><br/>    role = optional(object({<br/>      create                = optional(bool, true)<br/>      name                  = optional(string)<br/>      path                  = optional(string, "/")<br/>      description           = optional(string)<br/>      permissions_boundary  = optional(string)<br/>      max_session_duration  = optional(number, 3600)<br/>      force_detach_policies = optional(bool, true)<br/>      policy_arns           = optional(list(string), [])<br/>      policies              = optional(map(string), {})<br/>      policy_statements = optional(map(object({<br/>        effect        = optional(string, "Allow")<br/>        actions       = optional(list(string))<br/>        not_actions   = optional(list(string))<br/>        resources     = optional(list(string))<br/>        not_resources = optional(list(string))<br/>        conditions = optional(list(object({<br/>          test     = string<br/>          variable = string<br/>          values   = list(string)<br/>        })), [])<br/>      })), {})<br/>      tags = optional(map(string), {})<br/>    }), {})<br/><br/>    tags = optional(map(string), {})<br/>  }))</pre> | `{}` | no |
| <a name="input_subscriptions"></a> [subscriptions](#input\_subscriptions) | Map of topic name to subscriptions of that topic, keyed by label, for an endpoint that is made in<br/>the same apply with this module's queue\_policy\_statements in its policy. They are not in sns\_topics<br/>because the queue's policy is worked out from sns\_topics, and Terraform refuses the circle. Each<br/>takes the same settings as one in sns\_topics, and is made beside those. | <pre>map(map(object({<br/>    protocol                        = string<br/>    endpoint                        = string<br/>    raw_message_delivery            = optional(bool, false)<br/>    filter_policy                   = optional(string)<br/>    filter_policy_scope             = optional(string)<br/>    dead_letter_queue_arn           = optional(string)<br/>    subscription_role_arn           = optional(string)<br/>    delivery_policy                 = optional(string)<br/>    replay_policy                   = optional(string)<br/>    confirmation_timeout_in_minutes = optional(number, 1)<br/>    endpoint_auto_confirms          = optional(bool, false)<br/>  })))</pre> | `{}` | no |
| <a name="input_tags"></a> [tags](#input\_tags) | Tags to apply to the topics and to the roles the module makes. | `map(string)` | `{}` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_arns"></a> [arns](#output\_arns) | Map of topic name to ARN, known at plan. This is what other modules and IAM policies take as the topic. What takes it is made once the topic and its policy are there. |
| <a name="output_delivery_status_log_group_names"></a> [delivery\_status\_log\_group\_names](#output\_delivery\_status\_log\_group\_names) | Map of topic name to the names of the two log groups that SNS logs its delivery status to, for the topics with delivery\_status\_logging: the topic's own, and the one for what failed. Written from names, so libre-devops/cloudwatch-log-group/aws can make them first, with a retention. Then set delivery\_status\_log\_groups\_exist = true on the topic. The names have the account id in them. |
| <a name="output_ids"></a> [ids](#output\_ids) | Map of topic name to id, which for a topic is its ARN as AWS returned it. |
| <a name="output_kms_key_policy_statements"></a> [kms\_key\_policy\_statements](#output\_kms\_key\_policy\_statements) | Map of topic name to the statements that the policy of a KMS key of your own needs, as policy\_statements of libre-devops/kms-key/aws takes them: for Amazon SNS, and for each service that policy\_statements lets publish. Written from names, so the key can be made in the same apply and given in kms\_master\_key\_ids. Services that are let in by policy are not in it. |
| <a name="output_names"></a> [names](#output\_names) | Map of topic name to the name of the topic in AWS, which has .fifo on the end for a FIFO topic. |
| <a name="output_policies"></a> [policies](#output\_policies) | Map of topic name to the topic policy, as JSON. |
| <a name="output_publish_policy_json"></a> [publish\_policy\_json](#output\_publish\_policy\_json) | IAM policy, as JSON, that lets its holder publish to every topic of this module and encrypt with their customer keys through SNS. It does not subscribe, and it changes nothing. Null without topics. |
| <a name="output_publish_policy_json_by_topic"></a> [publish\_policy\_json\_by\_topic](#output\_publish\_policy\_json\_by\_topic) | Map of topic name to an IAM policy, as JSON, that lets its holder publish to that topic only. |
| <a name="output_queue_policy_statements"></a> [queue\_policy\_statements](#output\_queue\_policy\_statements) | Map of topic name to what a subscribed queue, or the dead-letter queue of a subscription, needs in its policy, as senders of libre-devops/sqs-queue/aws takes it. Merge it with senders of your own. Written from names, so the queue can be made in the same apply and given in subscriptions. |
| <a name="output_role_arns"></a> [role\_arns](#output\_role\_arns) | Map of topic name to the ARN of the role that the module made for its delivery status, for the topics that have one. Roles of your own are not in it, because a topic can have two for each protocol. |
| <a name="output_role_names"></a> [role\_names](#output\_role\_names) | Map of topic name to the name of the role that the module made for its delivery status, for the topics that have one. |
| <a name="output_sns_topics"></a> [sns\_topics](#output\_sns\_topics) | Map of topic name to the whole topic resource, with the topic policy as JSON in policy and the ARN of each subscription in subscription\_arns. |
| <a name="output_subscribe_policy_json_by_topic"></a> [subscribe\_policy\_json\_by\_topic](#output\_subscribe\_policy\_json\_by\_topic) | Map of topic name to an IAM policy, as JSON, that lets its holder subscribe an endpoint to that topic only. Whoever subscribes from another account needs it in that account, and a statement with sns:Subscribe in the topic's policy\_statements. |
| <a name="output_subscription_arns"></a> [subscription\_arns](#output\_subscription\_arns) | Map of topic name to a map of subscription label to ARN. |
<!-- END_TF_DOCS -->
