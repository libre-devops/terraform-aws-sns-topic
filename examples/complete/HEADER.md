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
