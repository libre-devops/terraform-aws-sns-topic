#!/usr/bin/env bash
# Live proof that a role with one of the module's publish policies publishes to what it names and to nothing
# else, that the messages arrive, and that SNS logs what became of them through the role that the module
# makes. The self-test runs it once the examples are applied, signed in as the identity that applied them.
# It needs terraform, aws and jq.
#
#   publish_live.sh <the easy example's directory> <the minimal one's> <the complete one's>
#
# As the identity that applied the examples:
#
#   1. the easy example's topic has no role, the minimal one's has the role that it brings, and the complete
#      one's first topic has the role that the module made, which only SNS may assume and which has the one
#      policy that it should.
#
# As the complete example's two publisher roles, which hold one policy of the module each:
#
#   2. the role with publish_policy_json_by_topic for the first topic publishes to it under the topic's key,
#      and the message is in the queue that is subscribed. The role is refused the other topic of the
#      example, those of the other examples, and a subscription to its own topic;
#   3. the role with publish_policy_json publishes to the FIFO topic too, and the message is in its queue. The
#      topics of the other examples refuse it.
#
# As the identity that applied the examples again:
#
#   4. a delivery to the queue is in the topic's log group as a success;
#   5. a delivery that SNS could not make is in the log group for failures. For this the script makes a queue
#      whose policy does not let SNS in, and subscribes it. It deletes both, whatever happens;
#   6. both log groups are the ones that the example made, with their retention.
#
# A new log stream can take some minutes. The script looks in each log group until PROOF_SECONDS have passed,
# which is 10 minutes unless set.
#
# Exit: 0 when all of it holds, 1 when something does not. No account id, identity or credential is printed.
# It leaves nothing behind but the log events, which go with the log groups.
set -euo pipefail

easy="$(cd "${1:?Give the directory of the easy example.}" && pwd)"
minimal="$(cd "${2:?Give the directory of the minimal example.}" && pwd)"
complete="$(cd "${3:?Give the directory of the complete example.}" && pwd)"

for tool in aws jq terraform; do
  command -v "$tool" >/dev/null || {
    echo "$tool is not installed." >&2
    exit 1
  }
done

: "${AWS_REGION:?Set AWS_REGION to the Region of the examples.}"
export AWS_PAGER=""

# How often, and how many seconds apart, it asks again for what takes a moment to be true everywhere.
tries="${PROOF_TRIES:-36}"
pause="${PROOF_PAUSE:-5}"
seconds="${PROOF_SECONDS:-600}"

failed=0
redact() { sed -E 's/[0-9]{12}/<account id>/g' | tr '\n' ' ' | cut -c1-400; }
proved() { printf 'PROVED: %s\n' "$*"; }
wrong() {
  printf 'WRONG:  %s\n' "$*" >&2
  failed=$((failed + 1))
}

account="$(aws sts get-caller-identity --query Account --output text)"
partition="$(aws sts get-caller-identity --query Arn --output text | cut -d: -f2)"
topic_arn() { printf 'arn:%s:sns:%s:%s:%s' "$partition" "$AWS_REGION" "$account" "$1"; }

# --- What the examples made -----------------------------------------------------------------------

output() { terraform -chdir="$1" output -json "$2"; }

easy_topic="$(output "$easy" names | jq -r '.[]')"
minimal_topic="$(output "$minimal" names | jq -r '.[]')"
minimal_role="$(output "$minimal" role_names | jq -r '.[]')"
names="$(output "$complete" names)"
events_topic="$(jq -r .events <<<"$names")"
orders_topic="$(jq -r .orders <<<"$names")"
status_role="$(output "$complete" role_names | jq -r '.[]')"
queues="$(output "$complete" queue_names)"
events_queue="$(jq -r .events <<<"$queues")"
orders_queue="$(jq -r .orders <<<"$queues")"
publishers="$(output "$complete" publisher_role_names)"
events_publisher="$(jq -r .events <<<"$publishers")"
every_publisher="$(jq -r .every <<<"$publishers")"
for value in "$easy_topic" "$minimal_topic" "$minimal_role" "$events_topic" "$orders_topic" "$status_role" \
  "$events_queue" "$orders_queue" "$events_publisher" "$every_publisher"; do
  [[ -n "$value" && "$value" != null ]] || {
    echo "The examples' outputs do not name everything that this proof looks at." >&2
    exit 1
  }
done

# --- The publisher roles --------------------------------------------------------------------------

# The session of a publisher role, once become has assumed it.
caller_key=""
caller_secret=""
caller_token=""
as_caller() {
  AWS_ACCESS_KEY_ID="$caller_key" AWS_SECRET_ACCESS_KEY="$caller_secret" AWS_SESSION_TOKEN="$caller_token" "$@"
}

# become <role>: assumes it, and keeps the session for as_caller.
become() {
  local session=""
  for _ in $(seq "$tries"); do
    if session="$(aws sts assume-role --role-arn "arn:${partition}:iam::${account}:role/$1" \
      --role-session-name publish-policy-proof --duration-seconds 900 --query Credentials --output json 2>/dev/null)"; then
      caller_key="$(jq -r .AccessKeyId <<<"$session")"
      caller_secret="$(jq -r .SecretAccessKey <<<"$session")"
      caller_token="$(jq -r .SessionToken <<<"$session")"
      if [[ -n "${GITHUB_ACTIONS:-}" ]]; then
        printf '::add-mask::%s\n' "$caller_key" "$caller_secret" "$caller_token"
      fi
      return 0
    fi
    sleep "$pause"
  done
  wrong "Could not assume the role $1."
  return 1
}

# Each prints what AWS answered, or the error of the call. A FIFO topic wants the group of each message.
publish() {
  local group=()
  [[ "$1" != *.fifo ]] || group=(--message-group-id proof)
  aws sns publish --topic-arn "$(topic_arn "$1")" --message "$2" "${group[@]}" --output json 2>&1 || true
}
subscribe() {
  aws sns subscribe --topic-arn "$(topic_arn "$1")" --protocol sqs \
    --notification-endpoint "arn:$partition:sqs:$AWS_REGION:$account:$events_queue" --output json 2>&1 || true
}

# expect_published <what is proved> <topic> <message> [as_caller]
# A policy can take a moment to arrive, so a call that was refused is tried again. It leaves the id of the
# message in message_id.
message_id=""
expect_published() {
  local claim="$1" topic="$2" message="$3" answer=""
  shift 3
  message_id=""
  for _ in $(seq "$tries"); do
    answer="$("$@" publish "$topic" "$message")"
    message_id="$(jq -r '.MessageId // empty' <<<"$answer" 2>/dev/null || true)"
    if [[ -n "$message_id" ]]; then
      proved "$claim."
      return 0
    fi
    sleep "$pause"
  done
  wrong "$claim: got $(redact <<<"$answer")"
}

# expect_refused <what is proved> <command that prints an error>
expect_refused() {
  local claim="$1" answer=""
  shift
  answer="$("$@")"
  if grep -q 'AuthorizationError' <<<"$answer"; then
    proved "$claim."
  else
    wrong "$claim: got $(redact <<<"$answer")"
  fi
}

# expect_message <what is proved> <queue> <proof in the message's body>
expect_message() {
  local claim="$1" url="" messages=""
  url="$(aws sqs get-queue-url --queue-name "$2" --query QueueUrl --output text)"
  for _ in $(seq "$tries"); do
    messages="$(aws sqs receive-message --queue-url "$url" --max-number-of-messages 10 --wait-time-seconds 5 --visibility-timeout 5 --output json || true)"
    if jq -e --arg proof "$3" '[.Messages[]?.Body | fromjson | select(.detail.proof == $proof)] | length > 0' <<<"$messages" >/dev/null 2>&1; then
      proved "$claim."
      return 0
    fi
  done
  wrong "$claim: no such message came."
}

# --- 1. The roles of the topics -------------------------------------------------------------------

# expect_status_role <title> <topic> <role, or none>
expect_status_role() {
  local found
  found="$(aws sns get-topic-attributes --topic-arn "$(topic_arn "$2")" --output json |
    jq -r '.Attributes.SQSFailureFeedbackRoleArn // "" | if . == "" then "none" else split("/") | last end')"
  if [[ "$found" == "$3" ]]; then
    proved "$1: the role that logs failed deliveries to a queue is $3."
  else
    wrong "$1: the role that logs failed deliveries to a queue should be $3, and is $(redact <<<"$found")"
  fi
}

expect_status_role "easy" "$easy_topic" none
expect_status_role "minimal" "$minimal_topic" "$minimal_role"
expect_status_role "complete" "$events_topic" "$status_role"

inline="$(aws iam list-role-policies --role-name "$status_role" --query 'PolicyNames' --output json | jq -r 'sort | join(",")')"
attached="$(aws iam list-attached-role-policies --role-name "$status_role" --query 'AttachedPolicies[].PolicyName' --output json | jq -r 'sort | join(",")')"
trusted="$(aws iam get-role --role-name "$status_role" --query 'Role.AssumeRolePolicyDocument' --output json | jq -r '[.Statement[].Principal | .[]] | flatten | join(",")')"
source="$(aws iam get-role --role-name "$status_role" --query 'Role.AssumeRolePolicyDocument' --output json | jq -r '[.Statement[].Condition.ArnLike["aws:SourceArn"] // empty] | flatten | join(",")')"
if [[ "$inline" == delivery-status && -z "$attached" && "$trusted" == sns.amazonaws.com && "$source" == *":$events_topic" ]]; then
  proved "complete: the role that the module made has the policy delivery-status and nothing else, and only SNS may assume it, for $events_topic only."
else
  wrong "complete: the role should have the policy delivery-status only and trust SNS only, and has ${inline:-none}, with ${attached:-nothing} attached, and trusts $(redact <<<"${trusted:-nobody}")"
fi

# --- 2. and 3. As the publisher roles -------------------------------------------------------------

# In each message, to tell this run's from another's. The queue of the first topic takes the events of AWS
# Health only, so the message looks like one.
proof="proof-$(date +%s)-$RANDOM"
message="$(jq -nc --arg proof "$proof" '{source: "aws.health", detail: {proof: $proof}}')"

# What is refused is asked only after the same role got an answer, so a refusal is not a policy that has yet
# to arrive.
delivered=""
if become "$events_publisher"; then
  expect_published "events publisher: it publishes to $events_topic, under the topic's key" "$events_topic" "$message" as_caller
  delivered="$message_id"
  expect_message "events: the message is in the queue" "$events_queue" "$proof"
  expect_refused "events publisher: the other topic of the example refuses it" as_caller publish "$orders_topic" "$message"
  expect_refused "events publisher: the easy example's topic refuses it" as_caller publish "$easy_topic" "$message"
  expect_refused "events publisher: the minimal example's topic refuses it" as_caller publish "$minimal_topic" "$message"
  expect_refused "events publisher: it cannot subscribe to its own topic" as_caller subscribe "$events_topic"
fi

if become "$every_publisher"; then
  expect_published "every publisher: it publishes to $orders_topic" "$orders_topic" "$message" as_caller
  expect_message "orders: the message is in the FIFO queue" "$orders_queue" "$proof"
  expect_refused "every publisher: the easy example's topic refuses it" as_caller publish "$easy_topic" "$message"
  expect_refused "every publisher: the minimal example's topic refuses it" as_caller publish "$minimal_topic" "$message"
fi

# --- 4. to 6. The delivery status -----------------------------------------------------------------

log_group="sns/$AWS_REGION/$account/$events_topic"

# expect_status <what is proved> <log group> <status> <id of a message>
# A delivery that came before the new role could be used everywhere may not be logged, so another message
# goes every dozen looks, and the log of any of them will do.
expect_status() {
  local claim="$1" found looks=0 answer deadline=$((SECONDS + seconds))
  local ids=("$4")
  while true; do
    found="$({ aws logs filter-log-events --log-group-name "$2" --output json 2>/dev/null || echo '{}'; } |
      jq --arg status "$3" '[.events[]?.message | (fromjson? // {}) | select(.status == $status and (.notification.messageId | IN($ARGS.positional[])))] | length' --args "${ids[@]}")"
    if [[ "$found" =~ ^[1-9] ]]; then
      proved "$claim."
      return 0
    fi
    ((SECONDS < deadline)) || break
    looks=$((looks + 1))
    if ((looks % 12 == 0)); then
      answer="$(publish "$events_topic" "$message" | jq -r '.MessageId // empty' 2>/dev/null || true)"
      [[ -z "$answer" ]] || ids+=("$answer")
    fi
    sleep "$pause"
  done
  wrong "$claim: no such event was there in time, for any of ${#ids[@]} messages."
}

# The queue that SNS may not send to, and its subscription.
refusing_url=""
refusing_subscription=""
clean_up() {
  [[ -z "$refusing_subscription" ]] || aws sns unsubscribe --subscription-arn "$refusing_subscription" || echo "The subscription of the proof's queue is still there." >&2
  [[ -z "$refusing_url" ]] || aws sqs delete-queue --queue-url "$refusing_url" || echo "The proof's queue is still there." >&2
}
trap clean_up EXIT

if [[ -n "$delivered" ]]; then
  expect_status "complete: the log group of the topic has a delivery to the queue as a success" "$log_group" SUCCESS "$delivered"
fi

# A new queue lets in its own account's identities only, and not SNS.
refusing_url="$(aws sqs create-queue --queue-name "sqs-sns-$proof" --query QueueUrl --output text)"
refusing_subscription="$(aws sns subscribe --topic-arn "$(topic_arn "$events_topic")" --protocol sqs \
  --notification-endpoint "arn:$partition:sqs:$AWS_REGION:$account:sqs-sns-$proof" --return-subscription-arn --query SubscriptionArn --output text)"
sleep "$pause"
expect_published "complete: a message goes to the topic with a queue subscribed that does not let SNS in" "$events_topic" "$message"
if [[ -n "$message_id" ]]; then
  expect_status "complete: the log group for failures has the delivery to that queue as a failure" "$log_group/Failure" FAILURE "$message_id"
fi

retentions="$(aws logs describe-log-groups --log-group-name-prefix "$log_group" --output json | jq -r '[.logGroups[] | (.retentionInDays // "never expires") | tostring] | join(",")')"
if [[ "$retentions" == "30,30" ]]; then
  proved "complete: both log groups are the ones that the example made, and keep their events for 30 days."
else
  wrong "complete: the two log groups should keep their events for 30 days, and have ${retentions:-none}."
fi

# --------------------------------------------------------------------------------------------------

if ((failed > 0)); then
  echo "$failed of the checks did not hold." >&2
  exit 1
fi
echo "All of it holds."
