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

<!-- BEGIN_TF_DOCS -->
## Example configuration

```hcl
locals {
  region = lookup(var.regions, var.loc, "eu-west-2")

  key_name   = "kms-${var.short}-${var.loc}-${terraform.workspace}-sns-easy-001"
  topic_name = "sns-${var.short}-${var.loc}-${terraform.workspace}-easy-001"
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

# The topic's key. Its policy is the topic module's own statements, which let Amazon SNS use the key for this
# topic only.
module "kms" {
  source  = "libre-devops/kms-key/aws"
  version = "~> 6.0"

  region = local.region
  tags   = module.tags.tags

  kms_keys = {
    (local.key_name) = {
      policy_statements = module.sns_topic.kms_key_policy_statements[local.topic_name]
    }
  }
}

# Easy call: a name for the topic, and its key. It takes messages over TLS only, from the identities of this
# account, and signs what it sends with SHA256. The environment comes from the Terraform workspace
# (terraform.workspace), not a variable.
module "sns_topic" {
  source = "../../"

  region = local.region
  tags   = module.tags.tags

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
<!-- END_TF_DOCS -->
