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

The smallest valid call to this module: one topic and the KMS key that encrypts its messages, TLS only
and signed with SHA256. Nothing is subscribed to it, and only the identities of the account can publish.
The environment comes from the Terraform workspace (`terraform.workspace`), not a variable. Run it with
`just e2e minimal`, which applies the stack then always destroys it.

The key's policy is made from the `kms_key_policy_statements` output of this module, and the key is
given back in `kms_master_key_ids`. Inside `sns_topics` it would be a cycle to Terraform.

The topic has no charge: SNS is charged by the request, and nothing publishes to it. The KMS key costs a
dollar a month, billed pro rata by the hour, and stays pending deletion for 30 days after a destroy,
which costs nothing.

[![Terraform Registry](https://img.shields.io/badge/registry-libre--devops-7B42BC?logo=terraform&logoColor=white)](https://registry.terraform.io/namespaces/libre-devops)
