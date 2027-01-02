<!--
  Header for the easy example README. Edit this file, then run `just docs`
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

# Easy example

**Billed while it exists:** the KMS key, [a dollar a month](https://aws.amazon.com/kms/pricing/) by the hour, and nothing while it waits
30 days to be deleted after a destroy. The topic has no charge: SNS is charged
[by the request](https://aws.amazon.com/sns/pricing/), and nothing publishes to it.

A topic and the KMS key that encrypts its messages, made in one apply. It takes messages over TLS only, signs
what it sends with SHA256, and takes messages from the identities of the account and nobody else. Nothing is
subscribed to it yet, and it logs no delivery status, so it needs no role.

The key's policy is the `kms_key_policy_statements` output of this module, and the key is given back in
`kms_master_key_ids`. Inside `sns_topics` it would be a cycle to Terraform.

The environment comes from the Terraform workspace (`terraform.workspace`), not a variable. Run it with
`just e2e easy`, which applies the stack then always destroys it.

[![Terraform Registry](https://img.shields.io/badge/registry-libre--devops-7B42BC?logo=terraform&logoColor=white)](https://registry.terraform.io/namespaces/libre-devops)
