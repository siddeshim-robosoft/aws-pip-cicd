#!/bin/bash
# Show whether the named PIP resources exist. This script only reads AWS.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
STRICT=0
if [[ "${1:-}" == "--strict" ]]; then
  STRICT=1
elif [[ -n "${1:-}" ]]; then
  echo "Usage: $0 [--strict]" >&2
  exit 1
fi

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
export AWS_REGION AWS_DEFAULT_REGION="$AWS_REGION"

command -v aws >/dev/null 2>&1 || { echo "ERROR: aws is not installed." >&2; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "ERROR: python3 is not installed." >&2; exit 1; }
[[ "$AWS_REGION" == "ap-south-2" ]] || { echo "ERROR: region must be ap-south-2." >&2; exit 1; }

IDENTITY="$(aws sts get-caller-identity --output json)"
AWS_ACCOUNT_ID="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["Account"])' "$IDENTITY")"
[[ "$AWS_ACCOUNT_ID" == "312892679288" ]] || { echo "ERROR: caller account ${AWS_ACCOUNT_ID} is not 312892679288." >&2; exit 1; }
ARTIFACT_BUCKET="${PROJECT_PREFIX}-artifacts-${AWS_ACCOUNT_ID}"

echo "Account: ${AWS_ACCOUNT_ID}"
echo "Region: ${AWS_REGION}"
echo "Read-only check. No resources are changed."

MISSING=0
note() {
  printf '%-14s %s\n' "$1" "$2"
  if [[ "$1" == "MISSING" ]]; then
    MISSING=$((MISSING + 1))
  fi
}

S3_TMP="$(mktemp -d)"
trap 'rm -rf "$S3_TMP"' EXIT

run_s3_read() {
  local stdout_file="$1"
  local stderr_file="$2"
  shift 2
  set +e
  "$@" >"$stdout_file" 2>"$stderr_file"
  local rc=$?
  set -e
  if [[ "$rc" -eq 0 ]]; then
    printf 'OK'
  else
    python3 infrastructure/s3_read_status.py classify < "$stderr_file"
  fi
}

report_s3_setting() {
  local label="$1"
  local mode="$2"
  shift 2
  local stdout_file="${S3_TMP}/out"
  local stderr_file="${S3_TMP}/err"
  local status
  status="$(run_s3_read "$stdout_file" "$stderr_file" "$@")"
  if [[ "$status" == "OK" ]]; then
    note "$(python3 infrastructure/s3_read_status.py "$mode" < "$stdout_file")" "$label"
  else
    note "$status" "$label"
  fi
}

bucket_stdout="${S3_TMP}/bucket-out"
bucket_stderr="${S3_TMP}/bucket-err"
bucket_status="$(run_s3_read "$bucket_stdout" "$bucket_stderr" aws s3api head-bucket --bucket "$ARTIFACT_BUCKET" --region "$AWS_REGION")"
if [[ "$bucket_status" == "OK" ]]; then
  note FOUND "S3 bucket ${ARTIFACT_BUCKET}"
else
  note "$bucket_status" "S3 bucket ${ARTIFACT_BUCKET}"
fi

report_s3_setting "S3 versioning" versioning \
  aws s3api get-bucket-versioning --bucket "$ARTIFACT_BUCKET" --region "$AWS_REGION" --query "Status" --output text
report_s3_setting "S3 encryption" encryption \
  aws s3api get-bucket-encryption --bucket "$ARTIFACT_BUCKET" --region "$AWS_REGION" --query "ServerSideEncryptionConfiguration.Rules[0].ApplyServerSideEncryptionByDefault.SSEAlgorithm" --output text
report_s3_setting "S3 Block Public Access" public-access \
  aws s3api get-public-access-block --bucket "$ARTIFACT_BUCKET" --region "$AWS_REGION" --output json
report_s3_setting "S3 EventBridge notifications" eventbridge \
  aws s3api get-bucket-notification-configuration --bucket "$ARTIFACT_BUCKET" --region "$AWS_REGION" --output json

for role in codepipeline-role-permission-policy codebuild-role-permission-policy codedeploy-role-permission-policy ec2-role-permission-policy events-role-permission-policy github-oidc-role-permission-policy; do
  if aws iam get-role --role-name "$role" >/dev/null 2>&1; then
    note FOUND "IAM role ${role}"
  else
    note MISSING "IAM role ${role}"
  fi
done

oidc_arn="arn:aws:iam::${AWS_ACCOUNT_ID}:oidc-provider/token.actions.githubusercontent.com"
if aws iam get-open-id-connect-provider --open-id-connect-provider-arn "$oidc_arn" >/dev/null 2>&1; then
  note FOUND "GitHub OIDC provider"
else
  note MISSING "GitHub OIDC provider ${oidc_arn}"
fi

profiles="$(aws iam list-instance-profiles-for-role --role-name ec2-role-permission-policy --query "InstanceProfiles[].InstanceProfileName" --output text 2>/dev/null || true)"
if [[ -n "$profiles" && "$profiles" != "None" ]]; then
  note FOUND "EC2 instance profile ${profiles}"
else
  note MISSING "EC2 instance profile for ec2-role-permission-policy"
fi

if aws codebuild batch-get-projects --names "${PROJECT_PREFIX}-build" --query "projects[0].name" --output text | grep -qx "${PROJECT_PREFIX}-build"; then
  note FOUND "CodeBuild ${PROJECT_PREFIX}-build"
else
  note MISSING "CodeBuild ${PROJECT_PREFIX}-build"
fi

if aws deploy get-deployment-group --application-name "$PROJECT_PREFIX" --deployment-group-name "${PROJECT_PREFIX}-ec2" >/dev/null 2>&1; then
  note FOUND "CodeDeploy ${PROJECT_PREFIX}/${PROJECT_PREFIX}-ec2"
  aws deploy get-deployment-group \
    --application-name "$PROJECT_PREFIX" \
    --deployment-group-name "${PROJECT_PREFIX}-ec2" \
    --query "deploymentGroupInfo.autoRollbackConfiguration" \
    --output json
else
  note MISSING "CodeDeploy ${PROJECT_PREFIX}/${PROJECT_PREFIX}-ec2"
fi

if aws codepipeline get-pipeline-state --name "${PROJECT_PREFIX}-pipeline" >/dev/null 2>&1; then
  note FOUND "CodePipeline ${PROJECT_PREFIX}-pipeline"
  aws codepipeline get-pipeline-state --name "${PROJECT_PREFIX}-pipeline" \
    --query "stageStates[].{stage:stageName,status:latestExecution.status}" --output table
else
  note MISSING "CodePipeline ${PROJECT_PREFIX}-pipeline"
fi

if aws events describe-rule --name "${PROJECT_PREFIX}-source" >/dev/null 2>&1; then
  note FOUND "EventBridge rule ${PROJECT_PREFIX}-source"
else
  note MISSING "EventBridge rule ${PROJECT_PREFIX}-source"
fi

if aws s3api head-object --bucket "$ARTIFACT_BUCKET" --key source/github-source.zip >/dev/null 2>&1; then
  note FOUND "S3 object source/github-source.zip"
else
  echo "PENDING source/github-source.zip appears after the first GitHub Actions publish."
fi

INSTANCE_IDS="$(aws ec2 describe-instances \
  --filters "Name=tag:${TAG_KEY},Values=${TAG_VALUE}" "Name=tag:Name,Values=${PROJECT_PREFIX}-web" "Name=instance-state-name,Values=pending,running,stopping,stopped" \
  --query "Reservations[].Instances[].InstanceId" --output text)"
if [[ -z "$INSTANCE_IDS" || "$INSTANCE_IDS" == "None" ]]; then
  note MISSING "EC2 ${PROJECT_PREFIX}-web"
else
  note FOUND "EC2 ${INSTANCE_IDS}"
  aws ec2 describe-instances --instance-ids $INSTANCE_IDS \
    --query "Reservations[].Instances[].{id:InstanceId,state:State.Name,ip:PublicIpAddress}" --output table
  echo "Session Manager command:"
  echo "aws ssm start-session --target ${INSTANCE_IDS} --region ${AWS_REGION}"
fi

echo "Missing count: ${MISSING}"
if [[ "$STRICT" -eq 1 && "$MISSING" -gt 0 ]]; then
  exit 1
fi
