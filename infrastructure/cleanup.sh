#!/bin/bash
# Delete only the named PIP evaluation resources.
# Default mode lists the impact and does not delete anything.
# Destructive mode requires both --apply and CONFIRM_DESTROY=delete-<prefix>.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
STATE="${ROOT}/infrastructure/.state"
MODE="plan"

for arg in "$@"; do
  case "$arg" in
    --plan) MODE="plan" ;;
    --apply) MODE="apply" ;;
    *)
      echo "Usage: $0 [--plan|--apply]" >&2
      exit 1
      ;;
  esac
done

if [[ -f "${ROOT}/infrastructure/config.env" ]]; then
  set -a
  # shellcheck disable=SC1091
  . "${ROOT}/infrastructure/config.env"
  set +a
fi

AWS_REGION="${AWS_REGION:-ap-south-2}"
PROJECT_PREFIX="${PROJECT_PREFIX:-siddesha-pip-cicd}"
TAG_KEY="${TAG_KEY:-PIPProject}"
TAG_VALUE="${TAG_VALUE:-siddesha-pip-evaluation}"
DELETE_ARTIFACTS="${DELETE_ARTIFACTS:-no}"
DELETE_CONNECTION="${DELETE_CONNECTION:-no}"
CONFIRM_DESTROY="${CONFIRM_DESTROY:-no}"
CONNECTION_ARN="${CONNECTION_ARN:-}"
export AWS_REGION AWS_DEFAULT_REGION="$AWS_REGION"

say() { printf '%s\n' "$1" >&2; }
fail() { printf 'ERROR: %s\n' "$1" >&2; exit 1; }

command -v aws >/dev/null 2>&1 || fail "aws is not installed."
command -v python3 >/dev/null 2>&1 || fail "python3 is not installed."
printf '%s' "$PROJECT_PREFIX" | grep -Eq '^[a-z][a-z0-9-]{2,40}$' || fail "Unsafe PROJECT_PREFIX."
[[ "$AWS_REGION" == "ap-south-2" ]] || fail "Refusing to clean a region other than ap-south-2."

IDENTITY="$(aws sts get-caller-identity --output json)"
AWS_ACCOUNT_ID="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["Account"])' "$IDENTITY")"
[[ "$AWS_ACCOUNT_ID" == "312892679288" ]] || fail "Caller account ${AWS_ACCOUNT_ID} is not 312892679288."
ARTIFACT_BUCKET="${PROJECT_PREFIX}-artifacts-${AWS_ACCOUNT_ID}"
case "$ARTIFACT_BUCKET" in
  "${PROJECT_PREFIX}-"*) ;;
  *) fail "Refusing to touch bucket ${ARTIFACT_BUCKET}." ;;
esac

PIPELINE_NAME="${PROJECT_PREFIX}-pipeline"
BUILD_NAME="${PROJECT_PREFIX}-build"
APP_NAME="${PROJECT_PREFIX}"
GROUP_NAME="${PROJECT_PREFIX}-ec2"
EXPECTED_DESTROY="delete-${PROJECT_PREFIX}"

say "Cleanup mode: ${MODE}"
say "Account: ${AWS_ACCOUNT_ID}"
say "Region: ${AWS_REGION}"
say "Impact if you apply this cleanup:"
say "- Stop in-progress executions and delete CodePipeline ${PIPELINE_NAME}."
say "- Delete CodeBuild project ${BUILD_NAME} and its log group."
say "- Delete EventBridge rule ${PROJECT_PREFIX}-source."
say "- Delete CodeDeploy deployment group ${GROUP_NAME} and application ${APP_NAME}."
say "- Disable termination protection and terminate the single EC2 instance tagged Name=${PROJECT_PREFIX}-web and ${TAG_KEY}=${TAG_VALUE}."
say "- Delete security group ${PROJECT_PREFIX}-web."
say "- Keep the administrator IAM roles, their trust policies, their permission policies, the EC2 instance profile, the GitHub OIDC provider, and s3://${ARTIFACT_BUCKET}."
if [[ "$DELETE_ARTIFACTS" == "yes" ]]; then
  say "- DELETE_ARTIFACTS=yes is ignored. The artifact bucket and its configuration stay in place."
fi
if [[ "${DELETE_CONNECTION:-no}" == "yes" ]]; then
  say "- Delete the GitHub connection ${CONNECTION_ARN:-<CONNECTION_ARN is empty>}."
fi
say "Unrelated resources are not selected. A match requires the project prefix or both evaluation tags."

if [[ "$MODE" != "apply" ]]; then
  say "Plan only. No resources were deleted."
  say "To delete after you approve the impact, run:"
  say "CONFIRM_DESTROY=${EXPECTED_DESTROY} bash infrastructure/cleanup.sh --apply"
  exit 0
fi

[[ "$CONFIRM_DESTROY" == "$EXPECTED_DESTROY" ]] || fail "Refusing to delete. Set CONFIRM_DESTROY=${EXPECTED_DESTROY}."

mkdir -p "$STATE"
chmod 700 "$STATE"

exists() {
  "$@" >/dev/null 2>&1
}

stop_pipeline() {
  exists aws codepipeline get-pipeline --name "$PIPELINE_NAME" || { say "Pipeline is already absent."; return 0; }
  aws codepipeline list-pipeline-executions --pipeline-name "$PIPELINE_NAME" --output json > "${STATE}/executions.json"
  python3 - "${STATE}/executions.json" "$PIPELINE_NAME" <<'PY'
import json, subprocess, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
name = sys.argv[2]
for item in data.get("pipelineExecutionSummaries", []):
    if item.get("status") == "InProgress":
        subprocess.check_call([
            "aws", "codepipeline", "stop-pipeline-execution",
            "--pipeline-name", name,
            "--pipeline-execution-id", item["pipelineExecutionId"],
            "--abandon",
            "--reason", "Approved PIP evaluation cleanup",
        ])
PY
  say "Deleting pipeline ${PIPELINE_NAME}"
  aws codepipeline delete-pipeline --name "$PIPELINE_NAME"
}

terminate_instance() {
  aws ec2 describe-instances \
    --filters "Name=tag:${TAG_KEY},Values=${TAG_VALUE}" "Name=tag:Name,Values=${PROJECT_PREFIX}-web" "Name=instance-state-name,Values=pending,running,stopping,stopped" \
    --output json > "${STATE}/instances.json"
  instance_id="$(python3 - "${STATE}/instances.json" "$PROJECT_PREFIX" "$TAG_KEY" "$TAG_VALUE" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
prefix, tag_key, tag_value = sys.argv[2], sys.argv[3], sys.argv[4]
matches = []
for reservation in data.get("Reservations", []):
    for instance in reservation.get("Instances", []):
        tags = {tag["Key"]: tag["Value"] for tag in instance.get("Tags", [])}
        if tags.get("Name") == prefix + "-web" and tags.get(tag_key) == tag_value:
            matches.append(instance["InstanceId"])
if len(matches) > 1:
    raise SystemExit("ERROR: multiple instances match the evaluation tags: {0}".format(" ".join(matches)))
print(matches[0] if matches else "")
PY
)"
  if [[ -z "$instance_id" ]]; then
    say "No matching EC2 instance is running or stopped."
    return 0
  fi
  say "Disabling termination protection and terminating ${instance_id}"
  aws ec2 modify-instance-attribute --instance-id "$instance_id" --no-disable-api-termination
  aws ec2 terminate-instances --instance-ids "$instance_id" >/dev/null
  aws ec2 wait instance-terminated --instance-ids "$instance_id"
}

delete_security_group() {
  group_id="$(aws ec2 describe-security-groups --filters "Name=group-name,Values=${PROJECT_PREFIX}-web" "Name=tag:${TAG_KEY},Values=${TAG_VALUE}" --query "SecurityGroups[0].GroupId" --output text)"
  if [[ -z "$group_id" || "$group_id" == "None" ]]; then
    say "Security group is already absent."
    return 0
  fi
  attempt=0
  while [[ "$attempt" -lt 6 ]]; do
    if aws ec2 delete-security-group --group-id "$group_id" >/dev/null 2>"${STATE}/sg-delete.err"; then
      say "Deleted security group ${group_id}"
      return 0
    fi
    attempt=$((attempt + 1))
    sleep 10
  done
  cat "${STATE}/sg-delete.err" >&2
  fail "Could not delete security group ${group_id}."
}

retain_administrator_iam() {
  say "Retained administrator roles: codepipeline-role-permission-policy, codebuild-role-permission-policy, codedeploy-role-permission-policy, ec2-role-permission-policy, events-role-permission-policy, github-oidc-role-permission-policy."
  say "Retained their trust policies, inline policies, attached managed policies, and any instance profile that contains the EC2 role."
  say "Retained the GitHub OIDC provider and s3://${ARTIFACT_BUCKET}."
}

stop_pipeline

rule_name="${PROJECT_PREFIX}-source"
if exists aws events describe-rule --name "$rule_name"; then
  say "Deleting EventBridge rule ${rule_name}"
  aws events remove-targets --rule "$rule_name" --ids StartPipeline >/dev/null 2>&1 || true
  aws events delete-rule --name "$rule_name"
fi

if exists aws codebuild batch-get-projects --names "$BUILD_NAME"; then
  found="$(aws codebuild batch-get-projects --names "$BUILD_NAME" --query "projects[0].name" --output text)"
  if [[ "$found" == "$BUILD_NAME" ]]; then
    say "Deleting CodeBuild project ${BUILD_NAME}"
    aws codebuild delete-project --name "$BUILD_NAME"
  fi
fi

if exists aws logs describe-log-groups --log-group-name-prefix "/aws/codebuild/${BUILD_NAME}"; then
  say "Deleting log group /aws/codebuild/${BUILD_NAME}"
  aws logs delete-log-group --log-group-name "/aws/codebuild/${BUILD_NAME}" >/dev/null 2>&1 || say "Log group was already absent."
fi

if exists aws deploy get-deployment-group --application-name "$APP_NAME" --deployment-group-name "$GROUP_NAME"; then
  say "Deleting deployment group ${GROUP_NAME}"
  aws deploy delete-deployment-group --application-name "$APP_NAME" --deployment-group-name "$GROUP_NAME"
fi
if exists aws deploy get-application --application-name "$APP_NAME"; then
  say "Deleting CodeDeploy application ${APP_NAME}"
  aws deploy delete-application --application-name "$APP_NAME"
fi

terminate_instance
delete_security_group
retain_administrator_iam
say "Artifact bucket retained: ${ARTIFACT_BUCKET}"

if [[ "$DELETE_CONNECTION" == "yes" ]]; then
  [[ -n "$CONNECTION_ARN" ]] || fail "DELETE_CONNECTION=yes requires CONNECTION_ARN."
  case "$CONNECTION_ARN" in
    arn:aws:codeconnections:"${AWS_REGION}":"${AWS_ACCOUNT_ID}":connection/*)
      aws codeconnections delete-connection --connection-arn "$CONNECTION_ARN"
      ;;
    arn:aws:codestar-connections:"${AWS_REGION}":"${AWS_ACCOUNT_ID}":connection/*)
      aws codestar-connections delete-connection --connection-arn "$CONNECTION_ARN"
      ;;
    *)
      fail "Refusing to delete a connection outside this account and region."
      ;;
  esac
fi

say "Cleanup apply finished."
