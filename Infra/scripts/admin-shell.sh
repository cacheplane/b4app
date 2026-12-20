#!/usr/bin/env bash
# Opens an interactive shell in a freshly started hub-admin task and stops the
# task when the shell ends.
#
# usage: admin-shell.sh <test|prod> [hub|psql]      (default: psql)
#
#   psql  the postgres:17 client; PGHOST, PGUSER=b4hub_master, and PGPASSWORD
#         (from the RDS-managed secret) are already in its environment. Used
#         once per account, for Infra/sql/bootstrap-owner.sql.
#   hub   the hub image, for `b4hub seed` and `b4hub enroll`.
#
# The task runs the image the hub service runs now, never a mutable tag: it
# reads the service's current revision, takes its `hub` container's image (the
# ECR digest deploy.sh pinned), and registers a new hub-admin revision with
# that image (rendered from Infra/taskdefs/hub-admin.json.tpl, resolved the
# same way deploy.sh resolves its revisions). Before the first deploy the
# service still runs Terraform's placeholder; then the family's latest ACTIVE
# revision may run only if it also keeps both containers idle.
#
# Run it with the owner's own credentials (the Identity Center profile, for
# example AWS_PROFILE=b4hub-test); no CI role may start this task. That role
# has administrator access, so registering the revision (ecs:Register-
# TaskDefinition, iam:PassRole on the two roles the family already uses)
# needs no IAM change. It needs
# the AWS CLI and the Session Manager plugin for it. No secret is read or
# printed: the task gets its secrets from ECS, and the shell is yours.
#
# The task ARN and the command that stops it are printed before the shell
# opens, so a lost terminal can still be cleaned up by hand. A trap stops the
# task on every exit path after it starts, including a failed execute-command,
# and removes the task-definition render directory on every exit path.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
taskdefs="$here/../taskdefs"
prog=admin-shell
# shellcheck source=Infra/scripts/taskdef-lib.sh
. "$here/taskdef-lib.sh"

die() {
  echo "admin-shell: $*" >&2
  exit 2
}

work=""
task_arn=""
stopped=false
# shellcheck disable=SC2329 # invoked by the EXIT trap
stop_task() {
  [ -n "$task_arn" ] || return 0
  [ "$stopped" = true ] && return 0
  stopped=true
  echo "stopping $task_arn"
  if ! aws ecs stop-task --cluster "$cluster" --task "$task_arn" --reason "admin-shell finished" > /dev/null; then
    echo "admin-shell: could not stop the task. Stop it by hand:  $stop_command" >&2
  fi
}
# shellcheck disable=SC2329 # invoked by the EXIT trap
on_exit() {
  if [ -n "$work" ]; then rm -rf "$work"; fi
  stop_task
}
trap on_exit EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

usage="usage: admin-shell.sh <test|prod> [hub|psql]"
[ "$#" -ge 1 ] && [ "$#" -le 2 ] || die "$usage"
case "$1" in
  test) env_name='test' ;;
  prod | production) env_name=prod ;;
  *) die "environment must be test or prod, not '$1'. $usage" ;;
esac
container="${2:-psql}"
case "$container" in
  hub | psql) ;;
  *) die "container must be hub or psql, not '$container'. $usage" ;;
esac

if ! command -v session-manager-plugin > /dev/null 2>&1; then
  {
    echo "admin-shell: the Session Manager plugin for the AWS CLI is not installed (session-manager-plugin is not on PATH)."
    echo "  macOS:  brew install --cask session-manager-plugin"
    echo "  other:  https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html"
  } >&2
  exit 1
fi

export AWS_REGION="${AWS_REGION:-${AWS_DEFAULT_REGION:-us-east-2}}"
name="b4hub-$env_name"
cluster="$name"
family="$name-hub-admin"
service="$name-hub"
poll_seconds="${B4HUB_ADMIN_POLL_SECONDS:-2}"
case "$env_name" in
  test) hostname=hub.test.b4.run ;;
  prod) hostname=hub.b4.run ;;
esac

# A stale family revision may still launch a server and register it with
# the relay. Check the actual launch commands before using either definition.
require_idle_containers() {
  jq -e '
    (.taskDefinition // .).containerDefinitions | sort_by(.name) |
    map([.name, (.entryPoint // []), .command]) == [
      ["hub", ["/bin/sleep"], ["infinity"]],
      ["psql", [], ["sleep", "infinity"]]
    ]
  ' >/dev/null || die "expected a non-serving admin definition for $family; check the template and Terraform revision"
}

# The family's latest ACTIVE revision: the fallback, and the source of the
# roles and psql image Terraform gave the family.
admin_td="$(task_definition "$family")"
taskdef="$(jq -r '.taskDefinition.taskDefinitionArn // ""' <<< "$admin_td")"
case "$taskdef" in arn:aws:ecs:*) ;; *) die "no active task definition for $family (got '$taskdef')" ;; esac

# The image the service runs now (its current revision, not the family's
# latest, which a failed or rolled-back deploy may have left ahead of it).
service_td="$(aws ecs describe-services --cluster "$cluster" --services "$service" \
  --query 'services[0].taskDefinition' --output text)"
service_image=""
if [[ "$service_td" =~ $REVISION_ARN ]]; then
  service_image="$(task_definition "$service_td" |
    jq -r '.taskDefinition.containerDefinitions[]? | select(.name == "hub") | .image // ""')"
fi

if [[ "$service_image" =~ $ECR_DIGEST_REF ]]; then
  echo "registering $family with $service_image (what $service runs)"
  signin="$(signin_flag)"
  collect_signin_vars "$signin"
  exec_role="$(resolved "$family execution role" "$ARN" "$(jq -r '.taskDefinition.executionRoleArn // ""' <<< "$admin_td")")"
  task_role="$(resolved "$family task role" "$ARN" "$(jq -r '.taskDefinition.taskRoleArn // ""' <<< "$admin_td")")"
  # Terraform's admin_psql_image (postgres:17 by default), carried forward.
  psql_image="$(resolved "$family psql image" '^[^[:space:]]+$' "$(jq -r '.taskDefinition.containerDefinitions[]? | select(.name == "psql") | .image // ""' <<< "$admin_td")")"
  db="$(aws rds describe-db-instances --db-instance-identifier "$name" --output json)"
  db_host="$(resolved "database endpoint" '^[a-z0-9.-]+$' "$(jq -r '.DBInstances[0].Endpoint.Address // ""' <<< "$db")")"
  db_master_arn="$(resolved "RDS master secret" "$ARN" "$(jq -r '.DBInstances[0].MasterUserSecret.SecretArn // ""' <<< "$db")")"
  db_admin_url_arn="$(secret_arn database-admin-url)"
  db_url_arn="$(secret_arn database-url)"
  work="$(mktemp -d)"
  "$here/render-taskdef.sh" "$taskdefs/hub-admin.json.tpl" "$work/admin.json" \
    --family "$family" \
    --image "$service_image" \
    --region "$AWS_REGION" \
    --log-group "/b4hub/$env_name/admin" \
    --rp-id "${hostname#hub.}" \
    --exec-role "$exec_role" \
    --task-role "$task_role" \
    --include-signin-secrets "$signin" \
    --var "psql_image=$psql_image" \
    --var "db_host=$db_host" \
    --var "db_master_secret_arn=$db_master_arn" \
    --var "db_admin_url_secret_arn=$db_admin_url_arn" \
    --var "db_url_secret_arn=$db_url_arn" \
    ${signin_vars[@]+"${signin_vars[@]}"}
  require_idle_containers < "$work/admin.json"
  taskdef="$(register "$work/admin.json")"
  rm -rf "$work"
  work=""
else
  require_idle_containers <<< "$admin_td"
  echo "::warning::$service runs no deployed image yet (got '${service_image:-${service_td:-nothing}}'), so the admin task runs $taskdef, the placeholder image. Expected only before the first deploy."
fi
security_group="$(aws ec2 describe-security-groups \
  --filters "Name=group-name,Values=$name-admin" \
  --query 'SecurityGroups[0].GroupId' --output text)"
subnets="$(aws ec2 describe-subnets \
  --filters "Name=tag:Name,Values=$name-public-*" \
  --query 'Subnets[].SubnetId' --output text | tr -s '[:space:]' ',')"
subnets="${subnets%,}"

case "$security_group" in sg-*) ;; *) die "no security group $name-admin (got '$security_group')" ;; esac
[ -n "$subnets" ] && [ "$subnets" != None ] || die "no public subnets named $name-public-*"

echo "starting $taskdef ($container) in $cluster"
started_arn="$(aws ecs run-task \
  --cluster "$cluster" \
  --task-definition "$taskdef" \
  --launch-type FARGATE \
  --count 1 \
  --enable-execute-command \
  --started-by "admin-shell" \
  --network-configuration "awsvpcConfiguration={subnets=[$subnets],securityGroups=[$security_group],assignPublicIp=ENABLED}" \
  --query 'tasks[0].taskArn' --output text)"
case "$started_arn" in
  arn:aws:ecs:*) ;;
  *)
    echo "admin-shell: the task did not start (run-task returned '$started_arn')." >&2
    exit 1
    ;;
esac

# From here on the EXIT trap stops the task.
stop_command="aws ecs stop-task --cluster $cluster --task $started_arn"
task_arn="$started_arn"

echo "task: $task_arn"
echo "if this terminal is lost, stop it with:  $stop_command"

echo "waiting for the task to run"
aws ecs wait tasks-running --cluster "$cluster" --tasks "$task_arn"

# RUNNING is not enough: ECS Exec needs the container's agent to be up.
agent=""
for _ in $(seq 1 45); do
  agent="$(aws ecs describe-tasks --cluster "$cluster" --tasks "$task_arn" \
    --query "tasks[0].containers[?name=='$container'] | [0].managedAgents[?name=='ExecuteCommandAgent'] | [0].lastStatus" \
    --output text)"
  [ "$agent" = RUNNING ] && break
  sleep "$poll_seconds"
done
[ "$agent" = RUNNING ] || die "the ECS Exec agent in container $container did not start (last status: $agent)"

echo "opening /bin/sh in $container (exit the shell to stop the task)"
status=0
aws ecs execute-command \
  --cluster "$cluster" \
  --task "$task_arn" \
  --container "$container" \
  --interactive \
  --command /bin/sh || status=$?
exit "$status"
