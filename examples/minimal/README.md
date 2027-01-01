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

<!-- BEGIN_TF_DOCS -->
## Example configuration

```hcl
locals {
  region = lookup(var.regions, var.loc, "eu-west-2")

  key_name   = "kms-${var.short}-${var.loc}-${terraform.workspace}-sns-min-001"
  topic_name = "sns-${var.short}-${var.loc}-${terraform.workspace}-min-001"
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

# Minimal call: one topic and its key, required inputs only. It takes messages over TLS only, from
# the identities of this account, and signs what it sends with SHA256. The environment comes from the
# Terraform workspace (terraform.workspace), not a variable.
module "sns_topic" {
  source = "../../"

  sns_topics = {
    (local.topic_name) = {}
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

No providers.

## Modules

| Name | Source | Version |
| ---- | ------ | ------- |
| <a name="module_kms"></a> [kms](#module\_kms) | libre-devops/kms-key/aws | ~> 6.0 |
| <a name="module_sns_topic"></a> [sns\_topic](#module\_sns\_topic) | ../../ | n/a |

## Resources

No resources.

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
<!-- END_TF_DOCS -->
