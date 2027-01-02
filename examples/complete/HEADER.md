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

**Billed while it exists:**

- The KMS key, [a dollar a month](https://aws.amazon.com/kms/pricing/) by the hour, and nothing while it waits 7 days to be deleted after a destroy.
- What SNS logs of its deliveries, [by the GB](https://aws.amazon.com/cloudwatch/pricing/): one short event for each delivery.
- [Messages](https://aws.amazon.com/sns/pricing/) and [queues](https://aws.amazon.com/sqs/pricing/), by the request. The first million a month of
  the standard topic are free, and so are those of the queues.

A standard topic that the EventBridge rules of this account can publish to, and a FIFO topic with content
based deduplication, both under one KMS key of your own. A queue takes the AWS Health events of the
first topic, as EventBridge wrote them, with a second queue for what could not be delivered. A FIFO queue
takes everything from the other.

The first topic logs every delivery to its queues. The module makes the role for that, and the log groups are
made first, so that their events go after 30 days. Two roles publish with nothing but a policy of this module:
one to the first topic, and one to both. Whoever applies the example can assume them.

The key's policy and the queues' policies are made from the outputs of this module, and the key and the
queues are given back in `kms_master_key_ids` and `subscriptions`. Inside `sns_topics` they would be a
cycle to Terraform.

The environment comes from the Terraform workspace (`terraform.workspace`), not a variable. Run it with
`just e2e complete`, which applies the stack then always destroys it. SQS asks for 60 seconds between deleting
a queue and making one with the same name, so a run straight after another takes that much longer.

[![Terraform Registry](https://img.shields.io/badge/registry-libre--devops-7B42BC?logo=terraform&logoColor=white)](https://registry.terraform.io/namespaces/libre-devops)
