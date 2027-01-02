variable "kms_master_key_ids" {
  description = <<-EOT
    Map of topic name to the KMS key that encrypts its messages, for a key made in the same apply with
    this module's kms_key_policy_statements in its policy. It is not in sns_topics because the key's
    policy is worked out from sns_topics, and Terraform refuses the circle. Give a key that exists
    already here or as kms_master_key_id on the topic, not both. Every topic needs a key in one of
    the two.
  EOT
  type        = map(string)
  default     = {}
  nullable    = false

  validation {
    condition     = length(setsubtract(keys(var.kms_master_key_ids), keys(var.sns_topics))) == 0
    error_message = "Each key of kms_master_key_ids must be the name of a topic in sns_topics."
  }

  validation {
    condition = alltrue([
      for key in values(var.kms_master_key_ids) : can(regex("^((arn:aws[a-z-]*:kms:[a-z0-9-]+:[0-9]{12}:)?alias/[a-zA-Z0-9/_-]+|(arn:aws[a-z-]*:kms:[a-z0-9-]+:[0-9]{12}:key/)?[a-zA-Z0-9-]+)$", key)) && !endswith(key, "alias/aws/sns")
    ])
    error_message = "Each value of kms_master_key_ids must be the ARN, the id or the alias of a KMS key of your own (the arns output of libre-devops/kms-key/aws). The AWS managed key, alias/aws/sns, goes in kms_master_key_id of the topic."
  }

  validation {
    condition     = alltrue([for name in keys(var.kms_master_key_ids) : try(var.sns_topics[name].kms_master_key_id, null) == null])
    error_message = "A topic has its key twice: set kms_master_key_id on the topic or an entry in kms_master_key_ids, not both."
  }

  # The rule is here and not on sns_topics, which the key's policy is worked out from.
  validation {
    condition     = alltrue([for name, t in var.sns_topics : t.kms_master_key_id != null || contains(keys(var.kms_master_key_ids), name)])
    error_message = "Each topic needs a KMS key: kms_master_key_id on the topic for a key that exists already, or an entry in kms_master_key_ids for a key made in the same apply. These topics have neither: ${join(", ", [for name, t in var.sns_topics : name if t.kms_master_key_id == null && !contains(keys(var.kms_master_key_ids), name)])}."
  }
}

variable "region" {
  description = "Region to create the topics in. Unset means the provider's region."
  type        = string
  default     = null
}

variable "sns_topics" {
  description = <<-EOT
    SNS topics to create, keyed by name. A name is 1 to 256 letters, digits, hyphens and underscores.
    A name that ends in .fifo makes a FIFO topic, and the ending counts in the 256. fifo_topic = true
    makes one too, and adds the ending to a name without it. A new name makes a new topic.

    THE KEY: every topic names the KMS key that encrypts its messages, and a topic without one is
    refused. kms_master_key_id takes a key that exists already, by ARN, id or alias. A key made in
    the same apply goes in kms_master_key_ids. "alias/aws/sns" is the AWS managed key, which has no
    charge, and which no AWS service and no other account can publish under. "" uses no key, and
    leaves the disk encryption of SNS.

    Secure defaults, each of which can be changed for a topic:
    - enforce_tls = true: the topic policy denies every message that is published without TLS.
    - signature_version = 2: what the topic sends is signed with SHA256. 1 is SHA1.

    WHO MAY PUBLISH: IAM decides for the identities of this account. policy_statements is for an AWS
    service or another account, keyed by a label of letters and digits, which becomes the statement's
    Sid:
    - services: service principals, such as cloudwatch.amazonaws.com. source_arns are the resources
      they may act for (* is a wildcard), and source_accounts the accounts (this one, when unset).
      Give [] only for a service that does not send aws:SourceAccount, with source_arns.
    - aws_principals: account ids, or the ARNs of roles, users and account roots.
    - actions: ["sns:Publish"].
    - conditions: more conditions, each with test, variable and values.
    policy is a JSON document of your own, in place of policy_statements. The TLS statement goes in
    front of it.

    SUBSCRIPTIONS: subscriptions is keyed by a label of your own. One whose queue or function is made
    in the same apply from this module's outputs goes in the subscriptions variable instead. protocol
    is sqs, lambda, firehose, https, http, email, email-json, sms or application, and endpoint is the
    ARN, address or number that takes the messages. A FIFO topic delivers to sqs only.
    - raw_message_delivery (false): the message as it was published, without the SNS envelope. For
      sqs, firehose, https and http.
    - filter_policy: JSON that says which messages to deliver. filter_policy_scope is
      MessageAttributes, the default of SNS, or MessageBody.
    - dead_letter_queue_arn: the queue that takes what could not be delivered, in the same account and
      Region, and a FIFO queue for a FIFO topic.
    - subscription_role_arn: the role that SNS writes to Firehose with. firehose needs it.
    - delivery_policy: JSON with the retries of an https or http endpoint.
    - replay_policy: JSON that replays messages from the archive of a FIFO topic.
    - confirmation_timeout_in_minutes (1) and endpoint_auto_confirms (false) are for https and http.

    maximum_message_size (1024 to 1048576 bytes), display_name (up to 100 characters, for sms and
    email), tracing_config (PassThrough or Active, standard topics only) and delivery_policy (JSON)
    are left to SNS when unset. content_based_deduplication, fifo_throughput_scope (Topic or
    MessageGroup) and archive_policy (JSON) are for a FIFO topic. data_protection_policy is the JSON
    of a message data protection policy, which AWS closed to new customers.

    DELIVERY STATUS: delivery_status_logging is keyed by application, firehose, http, lambda or sqs, the
    endpoints whose deliveries to log in CloudWatch Logs. { sqs = {} } logs every delivery to a queue that
    failed. success_feedback_sample_rate (0) is the percentage of those that succeeded to log too.
    SNS chooses the names of the log groups. It makes them itself when they are not there, and then they
    are kept for ever. So make them first, from delivery_status_log_group_names, and set
    delivery_status_log_groups_exist = true (false), which takes the permission to make them off the role.

    ROLE: a topic with delivery_status_logging gets a role that writes to its log groups, and no other topic
    gets one. role changes it: name (the topic's name, which a role takes up to 64 characters of), path,
    description, permissions_boundary, max_session_duration, force_detach_policies, tags, and what it may do
    besides writing to the log groups, as policy_arns, policies (JSON, keyed by policy name) and
    policy_statements (keyed by Sid). With role = { create = false } the module makes none, and each protocol
    takes yours in success_feedback_role_arn, failure_feedback_role_arn or both.

    tags are added to the module's tags.
  EOT
  type = map(object({
    fifo_topic                  = optional(bool)
    content_based_deduplication = optional(bool, false)
    fifo_throughput_scope       = optional(string)
    archive_policy              = optional(string)

    display_name         = optional(string)
    maximum_message_size = optional(number)
    signature_version    = optional(number, 2)
    tracing_config       = optional(string)
    delivery_policy      = optional(string)

    kms_master_key_id      = optional(string)
    data_protection_policy = optional(string)

    enforce_tls = optional(bool, true)
    policy_statements = optional(map(object({
      services        = optional(list(string), [])
      aws_principals  = optional(list(string), [])
      source_arns     = optional(list(string), [])
      source_accounts = optional(list(string))
      actions         = optional(list(string), ["sns:Publish"])
      conditions = optional(list(object({
        test     = string
        variable = string
        values   = list(string)
      })), [])
    })), {})
    policy = optional(string)

    subscriptions = optional(map(object({
      protocol                        = string
      endpoint                        = string
      raw_message_delivery            = optional(bool, false)
      filter_policy                   = optional(string)
      filter_policy_scope             = optional(string)
      dead_letter_queue_arn           = optional(string)
      subscription_role_arn           = optional(string)
      delivery_policy                 = optional(string)
      replay_policy                   = optional(string)
      confirmation_timeout_in_minutes = optional(number, 1)
      endpoint_auto_confirms          = optional(bool, false)
    })), {})

    delivery_status_logging = optional(map(object({
      success_feedback_role_arn    = optional(string)
      success_feedback_sample_rate = optional(number)
      failure_feedback_role_arn    = optional(string)
    })), {})
    delivery_status_log_groups_exist = optional(bool, false)

    role = optional(object({
      create                = optional(bool, true)
      name                  = optional(string)
      path                  = optional(string, "/")
      description           = optional(string)
      permissions_boundary  = optional(string)
      max_session_duration  = optional(number, 3600)
      force_detach_policies = optional(bool, true)
      policy_arns           = optional(list(string), [])
      policies              = optional(map(string), {})
      policy_statements = optional(map(object({
        effect        = optional(string, "Allow")
        actions       = optional(list(string))
        not_actions   = optional(list(string))
        resources     = optional(list(string))
        not_resources = optional(list(string))
        conditions = optional(list(object({
          test     = string
          variable = string
          values   = list(string)
        })), [])
      })), {})
      tags = optional(map(string), {})
    }), {})

    tags = optional(map(string), {})
  }))
  default  = {}
  nullable = false

  validation {
    condition     = alltrue([for name, t in var.sns_topics : can(regex(t.fifo_topic == true ? "^[a-zA-Z0-9_-]{1,251}(\\.fifo)?$" : "^([a-zA-Z0-9_-]{1,256}|[a-zA-Z0-9_-]{1,251}\\.fifo)$", name))])
    error_message = "Each topic name must be 1 to 256 letters, digits, hyphens and underscores. The name of a FIFO topic ends in .fifo, which counts in the 256."
  }

  validation {
    condition     = alltrue([for name, t in var.sns_topics : t.fifo_topic != false || !endswith(name, ".fifo")])
    error_message = "fifo_topic = false does not match the topic's name: only a FIFO topic's name ends in .fifo. Leave fifo_topic out and it follows the name."
  }

  validation {
    condition = alltrue([
      for names in [[for name, t in var.sns_topics : t.fifo_topic == true ? "${trimsuffix(name, ".fifo")}.fifo" : name]] : length(distinct(names)) == length(names)
    ])
    error_message = "Two topics have the same name once .fifo is added for fifo_topic = true. Rename one of them."
  }

  validation {
    condition = alltrue([
      for t in values(var.sns_topics) : t.kms_master_key_id == null ? true : can(regex("^((arn:aws[a-z-]*:kms:[a-z0-9-]+:[0-9]{12}:)?alias/[a-zA-Z0-9/_-]+|(arn:aws[a-z-]*:kms:[a-z0-9-]+:[0-9]{12}:key/)?[a-zA-Z0-9-]+)?$", t.kms_master_key_id))
    ])
    error_message = "kms_master_key_id must be the ARN, the id or the alias of a KMS key (the arns output of libre-devops/kms-key/aws), or \"\" for none."
  }

  validation {
    condition     = alltrue([for t in values(var.sns_topics) : contains([1, 2], t.signature_version)])
    error_message = "signature_version must be 2 (SHA256) or 1 (SHA1)."
  }

  validation {
    condition     = alltrue([for t in values(var.sns_topics) : t.maximum_message_size == null ? true : t.maximum_message_size >= 1024 && t.maximum_message_size <= 1048576])
    error_message = "maximum_message_size must be from 1024 (1 KiB) to 1048576 (1 MiB) bytes."
  }

  validation {
    condition     = alltrue([for t in values(var.sns_topics) : t.display_name == null ? true : length(t.display_name) <= 100])
    error_message = "display_name must be 100 characters or fewer."
  }

  validation {
    condition     = alltrue([for name, t in var.sns_topics : t.fifo_topic == true || endswith(name, ".fifo") || (!t.content_based_deduplication && t.fifo_throughput_scope == null && t.archive_policy == null)])
    error_message = "content_based_deduplication, fifo_throughput_scope and archive_policy are for a FIFO topic, whose name ends in .fifo."
  }

  validation {
    condition     = alltrue([for t in values(var.sns_topics) : contains(["Topic", "MessageGroup"], coalesce(t.fifo_throughput_scope, "Topic"))])
    error_message = "fifo_throughput_scope must be Topic or MessageGroup."
  }

  validation {
    condition     = alltrue([for name, t in var.sns_topics : contains(t.fifo_topic == true || endswith(name, ".fifo") ? ["PassThrough"] : ["PassThrough", "Active"], coalesce(t.tracing_config, "PassThrough"))])
    error_message = "tracing_config must be PassThrough or Active, and Active is for standard topics only."
  }

  validation {
    condition     = alltrue([for t in values(var.sns_topics) : length(setsubtract(keys(t.delivery_status_logging), ["application", "firehose", "http", "lambda", "sqs"])) == 0])
    error_message = "Each key of delivery_status_logging must be application, firehose, http, lambda or sqs."
  }

  validation {
    condition = alltrue(flatten([
      for t in values(var.sns_topics) : [
        for l in values(t.delivery_status_logging) : [
          for arn in [l.success_feedback_role_arn, l.failure_feedback_role_arn] : arn == null ? true : can(regex("^arn:aws[a-z-]*:iam::[0-9]{12}:role/.+$", arn))
        ]
      ]
    ]))
    error_message = "The roles of delivery_status_logging must be the ARNs of IAM roles."
  }

  validation {
    condition     = alltrue([for t in values(var.sns_topics) : !(t.role.create && anytrue([for l in values(t.delivery_status_logging) : can(length(["${l.success_feedback_role_arn}/"])) || can(length(["${l.failure_feedback_role_arn}/"]))]))])
    error_message = "Topic ${join(", ", [for name, t in var.sns_topics : name if t.role.create && anytrue([for l in values(t.delivery_status_logging) : can(length(["${l.success_feedback_role_arn}/"])) || can(length(["${l.failure_feedback_role_arn}/"]))])])} has roles in delivery_status_logging, and the module also makes its role. Add role = { create = false } to the topic to keep your own roles, or take their ARNs out."
  }

  validation {
    condition     = alltrue([for t in values(var.sns_topics) : t.role.create || !anytrue([for l in values(t.delivery_status_logging) : !(can(length(["${l.success_feedback_role_arn}/"])) || can(length(["${l.failure_feedback_role_arn}/"])))])])
    error_message = "Topic ${join(", ", [for name, t in var.sns_topics : name if !t.role.create && anytrue([for l in values(t.delivery_status_logging) : !(can(length(["${l.success_feedback_role_arn}/"])) || can(length(["${l.failure_feedback_role_arn}/"])))])])} has role = { create = false } and a protocol in delivery_status_logging with no role. Give success_feedback_role_arn, failure_feedback_role_arn or both for each protocol, or take create = false out."
  }

  validation {
    condition = alltrue(flatten([
      for t in values(var.sns_topics) : [
        for l in values(t.delivery_status_logging) : l.success_feedback_sample_rate == null ? true : l.success_feedback_sample_rate >= 0 && l.success_feedback_sample_rate <= 100 && (l.success_feedback_sample_rate == 0 || t.role.create || can(length(["${l.success_feedback_role_arn}/"])))
      ]
    ]))
    error_message = "success_feedback_sample_rate is a percentage from 0 to 100, and with role = { create = false } anything over 0 needs success_feedback_role_arn beside it."
  }

  validation {
    condition = alltrue(flatten([
      for t in values(var.sns_topics) : [for json in [t.archive_policy, t.data_protection_policy, t.delivery_policy] : json == null ? true : can(keys(jsondecode(json)))]
    ]))
    error_message = "archive_policy, data_protection_policy and delivery_policy must each be a JSON object (use jsonencode)."
  }

  validation {
    condition     = alltrue([for t in values(var.sns_topics) : t.policy == null ? true : can(jsondecode(t.policy).Statement)])
    error_message = "policy must be a JSON policy document with a Statement (use jsonencode, or the json of an aws_iam_policy_document)."
  }

  validation {
    condition     = alltrue([for t in values(var.sns_topics) : length(t.policy_statements) == 0 || t.policy == null])
    error_message = "Give policy or policy_statements for a topic, not both."
  }

  validation {
    condition     = alltrue(flatten([for t in values(var.sns_topics) : [for label in keys(t.policy_statements) : can(regex("^[0-9A-Za-z]+$", label))]]))
    error_message = "Each key of policy_statements must be letters and digits only: it becomes the statement's Sid."
  }

  validation {
    condition     = alltrue(flatten([for t in values(var.sns_topics) : [for s in values(t.policy_statements) : length(s.services) + length(s.aws_principals) > 0]]))
    error_message = "Each of policy_statements needs at least one of services and aws_principals: with neither, it lets nobody in."
  }

  validation {
    condition     = alltrue(flatten([for t in values(var.sns_topics) : [for s in values(t.policy_statements) : [for service in s.services : can(regex("^[a-z0-9-]+(\\.[a-z0-9-]+)*\\.amazonaws\\.com(\\.cn)?$", service))]]]))
    error_message = "The services of a policy statement are service principals: <service>.amazonaws.com, such as cloudwatch.amazonaws.com."
  }

  validation {
    condition = alltrue(flatten([
      for t in values(var.sns_topics) : [
        for s in values(t.policy_statements) : [
          for p in s.aws_principals : can(regex("^([0-9]{12}|arn:aws[a-z-]*:iam::[0-9]{12}:(root|role/[^*]+|user/[^*]+)|arn:aws[a-z-]*:sts::[0-9]{12}:(assumed-role|federated-user)/[^*]+)$", p))
        ]
      ]
    ]))
    error_message = "Each of a statement's aws_principals must be an account id of 12 digits, or the ARN of an account root, a role, a user or a session, with no wildcard: * would let anybody publish. If anybody is really meant, write the statement yourself in policy."
  }

  validation {
    condition = alltrue(flatten([
      for t in values(var.sns_topics) : [for s in values(t.policy_statements) : length(s.services) == 0 || length(s.source_arns) > 0 || s.source_accounts == null || length(coalesce(s.source_accounts, [])) > 0]
    ]))
    error_message = "A policy statement with services needs source_arns or source_accounts: with neither, the service could publish for anybody's resource, in any AWS account."
  }

  # Without this the values would be dropped and the principals let in for more than was asked.
  validation {
    condition = alltrue(flatten([
      for t in values(var.sns_topics) : [for s in values(t.policy_statements) : length(s.services) > 0 || (length(s.source_arns) == 0 && s.source_accounts == null)]
    ]))
    error_message = "The source_arns and source_accounts of a policy statement are for services, and this statement has none."
  }

  validation {
    condition = alltrue(flatten([
      for t in values(var.sns_topics) : [
        for s in values(t.policy_statements) : concat(
          [for arn in s.source_arns : can(regex("^arn:aws[a-z-]*:[a-z0-9-]+:[^:]*:[^:]*:.+$", arn))],
          [for account in coalesce(s.source_accounts, []) : can(regex("^[0-9]{12}$", account))]
        )
      ]
    ]))
    error_message = "The source_arns of a policy statement must be ARNs, such as arn:aws:s3:::uploads, and its source_accounts account ids of 12 digits. A part of an ARN that you do not know can be *, but not the service."
  }

  # The actions that SNS takes in a topic policy. It takes no wildcard.
  validation {
    condition = alltrue(flatten([
      for t in values(var.sns_topics) : [
        for s in values(t.policy_statements) : length(s.actions) > 0 && alltrue([
          for action in s.actions : contains([
            "sns:addpermission", "sns:deletetopic", "sns:getdataprotectionpolicy", "sns:gettopicattributes", "sns:listsubscriptionsbytopic", "sns:listtagsforresource",
            "sns:publish", "sns:putdataprotectionpolicy", "sns:removepermission", "sns:settopicattributes", "sns:subscribe",
          ], lower(action))
        ])
      ]
    ]))
    error_message = "The actions of a policy statement must be ones that a topic policy takes, such as sns:Publish, sns:Subscribe or sns:GetTopicAttributes, with no wildcard."
  }

  validation {
    condition = alltrue(flatten([
      for t in values(var.sns_topics) : [for s in values(t.policy_statements) : [for c in s.conditions : length(c.test) > 0 && length(c.variable) > 0 && length(c.values) > 0]]
    ]))
    error_message = "Each condition of a policy statement needs a test, a variable and at least one value."
  }

  # IAM takes the values of one key as alternatives, so a second condition would widen the first.
  validation {
    condition = alltrue(flatten([
      for t in values(var.sns_topics) : [
        for s in values(t.policy_statements) : [
          for keys in [concat(
            length(s.source_arns) > 0 ? ["arnlike aws:sourcearn"] : [],
            length(s.services) > 0 && (s.source_accounts == null || length(coalesce(s.source_accounts, [])) > 0) ? ["stringequals aws:sourceaccount"] : [],
            [for c in s.conditions : lower("${c.test} ${c.variable}")]
          )] : length(distinct(keys)) == length(keys)
        ]
      ]
    ]))
    error_message = "A policy statement has two conditions with the same test and variable, and either would let a request in. Give the values in one, and those of aws:SourceArn and aws:SourceAccount in source_arns and source_accounts."
  }

  # SNS wants each Sid of a topic policy once.
  validation {
    condition = alltrue([
      for t in values(var.sns_topics) : alltrue([
        for sids in [concat(
          t.enforce_tls ? ["DenyInsecureTransport"] : [],
          keys(t.policy_statements),
          [for label, s in t.policy_statements : "${label}Principals" if length(s.services) > 0 && length(s.aws_principals) > 0],
          [for statement in try(flatten([jsondecode(t.policy).Statement]), []) : statement.Sid if can(statement.Sid)]
        )] : length(distinct(sids)) == length(sids)
      ])
    ])
    error_message = "Two statements of a topic policy have the same Sid. The module writes DenyInsecureTransport (with enforce_tls), the label of each of policy_statements, and <label>Principals for one with both services and aws_principals: rename the label, or the statement in policy."
  }

  validation {
    condition = alltrue([
      for t in values(var.sns_topics) : (length(t.delivery_status_logging) > 0 && t.role.create) || (
        !can(length(["${t.role.name}/"])) && !can(length(["${t.role.description}/"])) && !can(length(["${t.role.permissions_boundary}/"])) &&
        t.role.path == "/" && t.role.max_session_duration == 3600 && t.role.force_detach_policies &&
        length(t.role.policy_arns) + length(t.role.policies) + length(t.role.policy_statements) + length(t.role.tags) == 0
      )
    ])
    error_message = "The settings of role are for the role that the module makes, which it does for a topic that has delivery_status_logging and role.create = true. Take them out for a topic without it, and put them on your own role with role.create = false."
  }

  validation {
    condition     = alltrue([for name, t in var.sns_topics : length(t.delivery_status_logging) > 0 && t.role.create ? can(regex("^[\\w+=,.@-]{1,64}$", t.role.name != null ? t.role.name : name)) : true])
    error_message = "A role takes the topic's name unless role.name is set, and the name of a role is 1 to 64 letters, digits and the characters + = , . @ _ and -."
  }

  # IAM takes Main and main for the same name.
  validation {
    condition = (
      length(distinct([for name, t in var.sns_topics : lower(t.role.name != null ? t.role.name : name) if t.role.create && length(t.delivery_status_logging) > 0])) ==
      length([for t in values(var.sns_topics) : t if t.role.create && length(t.delivery_status_logging) > 0])
    )
    error_message = "Two topics would make a role of the same name. IAM does not tell capitals from small letters, so give one of them another role.name."
  }

  validation {
    condition     = alltrue([for t in values(var.sns_topics) : can(regex("^/([!-~]+/)?$", t.role.path)) && length(t.role.path) <= 512])
    error_message = "role.path must begin and end with a forward slash, have no spaces, and be 512 characters or fewer: /, or /service/network/."
  }

  validation {
    condition     = alltrue([for t in values(var.sns_topics) : t.role.max_session_duration >= 3600 && t.role.max_session_duration <= 43200 && floor(t.role.max_session_duration) == t.role.max_session_duration])
    error_message = "role.max_session_duration must be a whole number of seconds from 3600 (1 hour) to 43200 (12 hours)."
  }

  validation {
    condition     = alltrue(flatten([for t in values(var.sns_topics) : [for arn in concat(t.role.policy_arns, t.role.permissions_boundary == null ? [] : [t.role.permissions_boundary]) : can(regex("^arn:aws[a-z-]*:iam::(aws|[0-9]{12}):policy/.+$", arn))]]))
    error_message = "role.policy_arns and role.permissions_boundary take the ARNs of managed policies: arn:aws:iam::aws:policy/<name>, or arn:aws:iam::<account id>:policy/<name>."
  }

  validation {
    condition     = alltrue([for t in values(var.sns_topics) : length(distinct(t.role.policy_arns)) == length(t.role.policy_arns)])
    error_message = "role.policy_arns has the same ARN twice for one topic."
  }

  validation {
    condition     = alltrue(flatten([for t in values(var.sns_topics) : [for name in keys(t.role.policies) : can(regex("^[\\w+=,.@-]{1,128}$", name)) && !contains(["delivery-status", "policy-statements"], name)]]))
    error_message = "Each key of role.policies is the name of an inline policy: 1 to 128 letters, digits and the characters + = , . @ _ and -. delivery-status and policy-statements are the names of the module's own."
  }

  validation {
    condition     = alltrue(flatten([for t in values(var.sns_topics) : [for json in values(t.role.policies) : can(jsondecode(json).Statement)]]))
    error_message = "Each of role.policies must be a JSON policy document with a Statement: an output of another module, jsonencode, or the json of an aws_iam_policy_document."
  }

  validation {
    condition     = alltrue(flatten([for t in values(var.sns_topics) : [for sid, s in t.role.policy_statements : can(regex("^[0-9A-Za-z]+$", sid)) && contains(["Allow", "Deny"], s.effect)]]))
    error_message = "Each of role.policy_statements is keyed by its Sid, letters and digits only, and its effect is Allow or Deny."
  }

  validation {
    condition = alltrue(flatten([
      for t in values(var.sns_topics) : [
        for s in values(t.role.policy_statements) : [
          (length(coalesce(s.actions, [])) > 0) != (length(coalesce(s.not_actions, [])) > 0),
          (length(coalesce(s.resources, [])) > 0) != (length(coalesce(s.not_resources, [])) > 0),
        ]
      ]
    ]))
    error_message = "Each of role.policy_statements needs exactly one of actions and not_actions, and exactly one of resources and not_resources."
  }

  validation {
    condition = alltrue(flatten([
      for t in values(var.sns_topics) : [
        for s in values(t.role.policy_statements) : concat(
          [for c in s.conditions : c.test != "" && c.variable != "" && length(c.values) > 0],
          [length(distinct([for c in s.conditions : lower("${c.test} ${c.variable}")])) == length(s.conditions)]
        )
      ]
    ]))
    error_message = "Each condition of role.policy_statements needs a test, a variable and at least one value, and a statement takes a test and variable once: give all the values in one condition."
  }
}

variable "subscriptions" {
  description = <<-EOT
    Map of topic name to subscriptions of that topic, keyed by label, for an endpoint that is made in
    the same apply with this module's queue_policy_statements in its policy. They are not in sns_topics
    because the queue's policy is worked out from sns_topics, and Terraform refuses the circle. Each
    takes the same settings as one in sns_topics, and is made beside those.
  EOT
  type = map(map(object({
    protocol                        = string
    endpoint                        = string
    raw_message_delivery            = optional(bool, false)
    filter_policy                   = optional(string)
    filter_policy_scope             = optional(string)
    dead_letter_queue_arn           = optional(string)
    subscription_role_arn           = optional(string)
    delivery_policy                 = optional(string)
    replay_policy                   = optional(string)
    confirmation_timeout_in_minutes = optional(number, 1)
    endpoint_auto_confirms          = optional(bool, false)
  })))
  default  = {}
  nullable = false

  # These look at the subscriptions in sns_topics too. They are here and not on sns_topics, because a
  # validation there that reads this variable would bring back the circle.
  validation {
    condition     = length(setsubtract(keys(var.subscriptions), keys(var.sns_topics))) == 0
    error_message = "Each key of subscriptions must be the name of a topic in sns_topics."
  }

  validation {
    condition     = alltrue([for name, subscriptions in var.subscriptions : length(setintersection(keys(subscriptions), try(keys(var.sns_topics[name].subscriptions), []))) == 0])
    error_message = "A topic has two subscriptions with the same label, one in sns_topics and one in subscriptions. Rename one of them."
  }

  validation {
    condition = alltrue(flatten([
      for name, t in var.sns_topics : [for s in merge(t.subscriptions, lookup(var.subscriptions, name, {})) : contains(["application", "email", "email-json", "firehose", "http", "https", "lambda", "sms", "sqs"], s.protocol)]
    ]))
    error_message = "The protocol of a subscription must be sqs, lambda, firehose, https, http, email, email-json, sms or application."
  }

  validation {
    condition = alltrue(flatten([
      for name, t in var.sns_topics : [for s in merge(t.subscriptions, lookup(var.subscriptions, name, {})) : s.protocol == "sqs" || !(t.fifo_topic == true || endswith(name, ".fifo"))]
    ]))
    error_message = "A FIFO topic delivers to SQS queues only. For a Lambda function, subscribe a queue and let the function read that."
  }

  validation {
    condition = alltrue(flatten([
      for name, t in var.sns_topics : [
        for s in merge(t.subscriptions, lookup(var.subscriptions, name, {})) : can(regex(lookup({
          application = "^arn:aws[a-z-]*:sns:"
          email       = "^[^@ ]+@[^@ ]+$"
          email-json  = "^[^@ ]+@[^@ ]+$"
          firehose    = "^arn:aws[a-z-]*:firehose:"
          http        = "^http://"
          https       = "^https://"
          lambda      = "^arn:aws[a-z-]*:lambda:"
          sms         = "^\\+?[0-9-]+$"
          sqs         = "^arn:aws[a-z-]*:sqs:"
        }, s.protocol, ""), s.endpoint))
      ]
    ]))
    error_message = "The endpoint of a subscription does not fit its protocol: the ARN of the queue, function, delivery stream or platform endpoint, a URL that starts with the protocol, an email address, or a phone number."
  }

  validation {
    condition = alltrue(flatten([
      for name, t in var.sns_topics : [for s in merge(t.subscriptions, lookup(var.subscriptions, name, {})) : !s.raw_message_delivery || contains(["firehose", "http", "https", "sqs"], s.protocol)]
    ]))
    error_message = "raw_message_delivery is for the protocols sqs, firehose, https and http."
  }

  validation {
    condition = alltrue(flatten([
      for name, t in var.sns_topics : [
        for s in merge(t.subscriptions, lookup(var.subscriptions, name, {})) : [for json in [s.filter_policy, s.delivery_policy, s.replay_policy] : json == null ? true : can(keys(jsondecode(json)))]
      ]
    ]))
    error_message = "filter_policy, delivery_policy and replay_policy must each be a JSON object (use jsonencode)."
  }

  validation {
    condition = alltrue(flatten([
      for name, t in var.sns_topics : [
        for s in merge(t.subscriptions, lookup(var.subscriptions, name, {})) : s.filter_policy_scope == null ? true : s.filter_policy != null && contains(["MessageAttributes", "MessageBody"], s.filter_policy_scope)
      ]
    ]))
    error_message = "filter_policy_scope must be MessageAttributes or MessageBody, on a subscription with a filter_policy."
  }

  validation {
    condition = alltrue(flatten([
      for name, t in var.sns_topics : [
        for s in merge(t.subscriptions, lookup(var.subscriptions, name, {})) : s.dead_letter_queue_arn == null ? true : can(regex(t.fifo_topic == true || endswith(name, ".fifo") ? "^arn:aws[a-z-]*:sqs:[a-z0-9-]+:[0-9]{12}:[a-zA-Z0-9_-]+\\.fifo$" : "^arn:aws[a-z-]*:sqs:[a-z0-9-]+:[0-9]{12}:[a-zA-Z0-9_-]+$", s.dead_letter_queue_arn))
      ]
    ]))
    error_message = "dead_letter_queue_arn must be the ARN of an SQS queue of the topic's kind: a FIFO queue for a FIFO topic, and a standard queue for a standard one."
  }

  validation {
    condition = alltrue(flatten([
      for name, t in var.sns_topics : [for s in merge(t.subscriptions, lookup(var.subscriptions, name, {})) : (s.protocol == "firehose") == (s.subscription_role_arn != null)]
    ]))
    error_message = "A firehose subscription needs subscription_role_arn, the role that SNS writes to the delivery stream with. No other protocol takes it."
  }

  validation {
    condition = alltrue(flatten([
      for name, t in var.sns_topics : [for s in merge(t.subscriptions, lookup(var.subscriptions, name, {})) : s.subscription_role_arn == null ? true : can(regex("^arn:aws[a-z-]*:iam::[0-9]{12}:role/.+$", s.subscription_role_arn))]
    ]))
    error_message = "subscription_role_arn must be the ARN of an IAM role."
  }

  validation {
    condition = alltrue(flatten([
      for name, t in var.sns_topics : [for s in merge(t.subscriptions, lookup(var.subscriptions, name, {})) : s.replay_policy == null || t.fifo_topic == true || endswith(name, ".fifo")]
    ]))
    error_message = "replay_policy is for the subscriptions of a FIFO topic, which is the only kind with an archive."
  }

  validation {
    condition = alltrue(flatten([
      for name, t in var.sns_topics : [for s in merge(t.subscriptions, lookup(var.subscriptions, name, {})) : s.confirmation_timeout_in_minutes >= 1 && floor(s.confirmation_timeout_in_minutes) == s.confirmation_timeout_in_minutes]
    ]))
    error_message = "confirmation_timeout_in_minutes must be a whole number of 1 or more."
  }
}

variable "tags" {
  description = "Tags to apply to the topics and to the roles the module makes."
  type        = map(string)
  default     = {}
  nullable    = false
}
