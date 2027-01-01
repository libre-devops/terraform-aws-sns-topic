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

SNS topics keyed by name, with their policy and subscriptions: encrypted with a key of your own, TLS only and signed with SHA256, with the statements that a queue and a KMS key need.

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

Each default can be changed for a topic. The module warns at plan when a topic has no key or the AWS
managed key, when it does not ask for TLS, when a service is let in that cannot use the topic's key, and
about `http` and email subscriptions. Every other setting is left to SNS unless you give it.

The outputs are maps by topic name. `arns` is what other modules take as the topic: it is written from
the name, so it is known at plan, and it waits for the topic policy. `names`, `ids`, `policies` and
`subscription_arns` are what was made, and `sns_topics` holds all of it. `queue_policy_statements` and
`kms_key_policy_statements` are [what the topic needs from others](#the-queue-the-key-and-the-topic-in-one-apply).

### Who can publish

IAM decides for the roles and users of the account. An AWS service, or another account, needs a
statement in the topic policy, and `policy_statements` writes it:

| Publisher | `services` | `source_arns` | Good to know |
|-----------|------------|---------------|--------------|
| [CloudWatch alarm](https://docs.aws.amazon.com/AmazonCloudWatch/latest/monitoring/Notify_Users_Alarm_Changes.html) | `cloudwatch.amazonaws.com` | the alarm, or `alarm:*` for all of them | |
| [S3 event notification](https://docs.aws.amazon.com/AmazonS3/latest/userguide/grant-destinations-permissions-to-s3.html) | `s3.amazonaws.com` | the bucket | A [standard topic](https://docs.aws.amazon.com/AmazonS3/latest/userguide/notification-how-to-event-types-and-destinations.html) in the bucket's Region. A bucket's ARN has no account id in it, so the account condition matters here. |
| [EventBridge rule](https://docs.aws.amazon.com/eventbridge/latest/userguide/eb-use-resource-based.html#eb-sns-permissions) | `events.amazonaws.com` | leave out | The account condition is the one that EventBridge is [listed as supporting](https://docs.aws.amazon.com/sns/latest/dg/sns-access-policy-use-cases.html). |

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

A role of your own that publishes needs the two actions on the key in its IAM policy. Some sources, such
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

- [`examples/minimal`](./examples/minimal) - one topic with the defaults, and its key.
- [`examples/complete`](./examples/complete) - a topic that EventBridge publishes to, with a queue that
  takes some of its messages, and a FIFO topic with a FIFO queue, both under a key of your own.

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
`minimal`, so nothing is left running). Releasing is also `just`:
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
