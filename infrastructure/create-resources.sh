#!/bin/bash
# Create or update the PIP evaluation resources.
# Default mode prints the plan and does not change AWS.
# Pass --apply only after reviewing the plan, with CONFIRM_CREATE=yes.
# This script never deletes a pipeline, instance, bucket, or role.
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
GITHUB_BRANCH="${GITHUB_BRANCH:-main}"
INSTANCE_TYPE="${INSTANCE_TYPE:-t3.micro}"
CREATE_EC2="${CREATE_EC2:-no}"
CREATE_CONNECTION="${CREATE_CONNECTION:-no}"
ALLOW_PUBLIC_HTTP="${ALLOW_PUBLIC_HTTP:-no}"
CONFIRM_CREATE="${CONFIRM_CREATE:-no}"
CONNECTION_ARN="${CONNECTION_ARN:-}"
GITHUB_OWNER="${GITHUB_OWNER:-}"
GITHUB_REPO="${GITHUB_REPO:-}"
HTTP_CIDR="${HTTP_CIDR:-}"
ARTIFACT_BUCKET="${ARTIFACT_BUCKET:-}"

export AWS_REGION AWS_DEFAULT_REGION="$AWS_REGION"
export PROJECT_PREFIX TAG_KEY TAG_VALUE GITHUB_BRANCH

say() {
  printf '%s\n' "$1" >&2
}

fail() {
  printf 'ERROR: %s\n' "$1" >&2
  exit 1
}

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || fail "$1 is not installed"
}

valid_name() {
  printf '%s' "$1" | grep -Eq '^[a-z][a-z0-9-]{2,40}$'
}

say "Mode: ${MODE}"
say "This script does not delete resources."

require_cmd aws
require_cmd python3
valid_name "$PROJECT_PREFIX" || fail "PROJECT_PREFIX must be a short lowercase name"
[[ "$AWS_REGION" == "ap-south-2" ]] || fail "This project is pinned to ap-south-2. Refusing region ${AWS_REGION}."
[[ "$TAG_KEY" == "PIPProject" ]] || fail "TAG_KEY must be PIPProject for the CodeDeploy filter."
[[ "$TAG_VALUE" == "siddesha-pip-evaluation" ]] || fail "TAG_VALUE must be siddesha-pip-evaluation."
if [[ -n "$CONNECTION_ARN" || "$CREATE_CONNECTION" == "yes" ]]; then
  fail "CodeConnections is not available in ap-south-2. Leave CONNECTION_ARN empty and CREATE_CONNECTION=no."
fi
if [[ "$GITHUB_BRANCH" != "main" ]]; then
  fail "GITHUB_BRANCH must be main. The workflow and OIDC subject are pinned to refs/heads/main."
fi
case "${GITHUB_OWNER}${GITHUB_REPO}${GITHUB_BRANCH}" in
  *'*'*|*'?'*) fail "GitHub owner, repository, and branch must not contain a wildcard." ;;
esac

if ! IDENTITY="$(aws sts get-caller-identity --output json)"; then
  fail "Could not call sts get-caller-identity. No resources were changed."
fi

AWS_ACCOUNT_ID="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["Account"])' "$IDENTITY")"
CALLER_ARN="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["Arn"])' "$IDENTITY")"
[[ "$AWS_ACCOUNT_ID" =~ ^[0-9]{12}$ ]] || fail "Unexpected account id from STS."
EXPECTED_AWS_ACCOUNT_ID="312892679288"
[[ "$AWS_ACCOUNT_ID" == "$EXPECTED_AWS_ACCOUNT_ID" ]] || fail "Caller account ${AWS_ACCOUNT_ID} is not ${EXPECTED_AWS_ACCOUNT_ID}. No resources were changed."
export AWS_ACCOUNT_ID

ARTIFACT_BUCKET="${PROJECT_PREFIX}-artifacts-${EXPECTED_AWS_ACCOUNT_ID}"
export ARTIFACT_BUCKET
printf '%s' "$ARTIFACT_BUCKET" | grep -Eq '^[a-z0-9][a-z0-9.-]{2,62}$' || fail "ARTIFACT_BUCKET is not a valid bucket name."
case "$ARTIFACT_BUCKET" in
  "${PROJECT_PREFIX}-"*) ;;
  *) fail "ARTIFACT_BUCKET must start with ${PROJECT_PREFIX}-." ;;
esac

PIPELINE_NAME="${PROJECT_PREFIX}-pipeline"
BUILD_NAME="${PROJECT_PREFIX}-build"
APP_NAME="${PROJECT_PREFIX}"
GROUP_NAME="${PROJECT_PREFIX}-ec2"
PIPELINE_ROLE="codepipeline-role-permission-policy"
BUILD_ROLE="codebuild-role-permission-policy"
DEPLOY_ROLE="codedeploy-role-permission-policy"
EC2_ROLE="ec2-role-permission-policy"
EVENTS_ROLE="events-role-permission-policy"
GITHUB_ROLE="github-oidc-role-permission-policy"
INSTANCE_PROFILE=""
SG_NAME="${PROJECT_PREFIX}-web"
CONNECTION_NAME="${PROJECT_PREFIX}-github"

PIPELINE_ROLE_ARN="arn:aws:iam::${AWS_ACCOUNT_ID}:role/${PIPELINE_ROLE}"
BUILD_ROLE_ARN="arn:aws:iam::${AWS_ACCOUNT_ID}:role/${BUILD_ROLE}"
DEPLOY_ROLE_ARN="arn:aws:iam::${AWS_ACCOUNT_ID}:role/${DEPLOY_ROLE}"
EVENTS_ROLE_ARN="arn:aws:iam::${AWS_ACCOUNT_ID}:role/${EVENTS_ROLE}"
GITHUB_ROLE_ARN="arn:aws:iam::${AWS_ACCOUNT_ID}:role/${GITHUB_ROLE}"
export CODEPIPELINE_ROLE_ARN="$PIPELINE_ROLE_ARN"
export CODEBUILD_ROLE_ARN="$BUILD_ROLE_ARN"

say "Account: ${AWS_ACCOUNT_ID}"
say "Caller: ${CALLER_ARN}"
say "Region: ${AWS_REGION}"
say "Artifact bucket: ${ARTIFACT_BUCKET}"
say "Pipeline: ${PIPELINE_NAME}"
say "CodeBuild: ${BUILD_NAME}"
say "CodeDeploy application: ${APP_NAME}"
say "Deployment group: ${GROUP_NAME}"
say "EC2 Name tag: ${PROJECT_PREFIX}-web"
say "CodeDeploy tag: ${TAG_KEY}=${TAG_VALUE}"
say "Source: GitHub Actions uploads source/github-source.zip. EventBridge starts the pipeline."
say "CodeConnections is not available in ap-south-2, so this pipeline does not create one."
say "Deployment config: CodeDeployDefault.OneAtATime"
say "Automatic rollback setting requested by this script: DEPLOYMENT_FAILURE"
say "Rollback has not been tested from this workstation until a live deployment fails."
say "IAM: reuse the six administrator roles. CreateRole, trust updates, and permission updates are skipped."

if [[ "$CREATE_EC2" == "yes" ]]; then
  [[ -n "$HTTP_CIDR" ]] || fail "CREATE_EC2=yes requires HTTP_CIDR."
  python3 - "$HTTP_CIDR" "$ALLOW_PUBLIC_HTTP" <<'PY'
import sys
cidr, allow_public = sys.argv[1], sys.argv[2]
if cidr == "0.0.0.0/0" and allow_public != "yes":
    raise SystemExit("ERROR: HTTP_CIDR 0.0.0.0/0 is rejected. Set an approved CIDR, or set ALLOW_PUBLIC_HTTP=yes if that exposure is intentional.")
try:
    address, prefix = cidr.split("/")
    octets = [int(part) for part in address.split(".")]
except ValueError:
    raise SystemExit("ERROR: HTTP_CIDR must look like 203.0.113.10/32")
if len(octets) != 4 or any(part < 0 or part > 255 for part in octets):
    raise SystemExit("ERROR: HTTP_CIDR address is invalid")
if not prefix.isdigit() or not (0 <= int(prefix) <= 32):
    raise SystemExit("ERROR: HTTP_CIDR prefix is invalid")
PY
  say "EC2: create or reuse one ${INSTANCE_TYPE} instance. HTTP 80 from ${HTTP_CIDR}. SSH is not opened."
else
  say "EC2: skipped unless CREATE_EC2=yes."
fi

mkdir -p "$STATE/iam" "$STATE/live"
chmod 700 "$STATE"
export AWS_ACCOUNT_ID AWS_REGION ARTIFACT_BUCKET PROJECT_PREFIX
export GITHUB_OWNER GITHUB_REPO GITHUB_BRANCH
python3 infrastructure/render_policies.py "${STATE}/iam"

note_missing() {
  say "MISSING $1"
  PREREQ_MISSING=1
}

save_live_permissions() {
  role_name="$1"
  python3 - "$role_name" "${STATE}/live/${role_name}-permissions.json" <<'PY'
import json
import subprocess
import sys

role_name, destination = sys.argv[1], sys.argv[2]
statements = []
names = json.loads(subprocess.check_output([
    "aws", "iam", "list-role-policies", "--role-name", role_name, "--output", "json"
], text=True))["PolicyNames"]
for name in names:
    document = json.loads(subprocess.check_output([
        "aws", "iam", "get-role-policy",
        "--role-name", role_name,
        "--policy-name", name,
        "--output", "json",
    ], text=True))["PolicyDocument"]
    value = document.get("Statement", [])
    statements.extend(value if isinstance(value, list) else [value])
attached = json.loads(subprocess.check_output([
    "aws", "iam", "list-attached-role-policies", "--role-name", role_name, "--output", "json"
], text=True))["AttachedPolicies"]
for item in attached:
    policy_arn = item["PolicyArn"]
    metadata = json.loads(subprocess.check_output([
        "aws", "iam", "get-policy", "--policy-arn", policy_arn, "--output", "json"
    ], text=True))["Policy"]
    version = json.loads(subprocess.check_output([
        "aws", "iam", "get-policy-version",
        "--policy-arn", policy_arn,
        "--version-id", metadata["DefaultVersionId"],
        "--output", "json",
    ], text=True))["PolicyVersion"]["Document"]
    value = version.get("Statement", [])
    statements.extend(value if isinstance(value, list) else [value])
with open(destination, "w", encoding="utf-8") as handle:
    json.dump({"Statement": statements}, handle)
PY
}

report_prerequisites() {
  PREREQ_MISSING=0
  say "Reused IAM roles. Trust policies and permission policies are not modified:"
  say "  ${PIPELINE_ROLE_ARN}"
  say "  ${BUILD_ROLE_ARN}"
  say "  ${DEPLOY_ROLE_ARN}"
  say "  arn:aws:iam::${AWS_ACCOUNT_ID}:role/${EC2_ROLE}"
  say "  ${EVENTS_ROLE_ARN}"
  say "  ${GITHUB_ROLE_ARN}"

  pairs=(
    "${PIPELINE_ROLE} codepipeline-policy.json codepipeline-trust-policy.json"
    "${BUILD_ROLE} codebuild-policy.json codebuild-trust-policy.json"
    "${DEPLOY_ROLE} codedeploy-policy.json codedeploy-trust-policy.json"
    "${EC2_ROLE} ec2-instance-policy.json ec2-trust-policy.json"
    "${EVENTS_ROLE} events-policy.json events-trust-policy.json"
    "${GITHUB_ROLE} github-oidc-policy.json github-oidc-trust-policy.json"
  )
  for pair in "${pairs[@]}"; do
    read -r role_name policy_name trust_name <<<"$pair"
    if [[ ! -f "${STATE}/iam/${policy_name}" || ! -f "${STATE}/iam/${trust_name}" ]]; then
      note_missing "rendered baseline ${policy_name}. Set GITHUB_OWNER, GITHUB_REPO, and GITHUB_BRANCH."
      continue
    fi
    if ! aws iam get-role --role-name "$role_name" --query "Role.AssumeRolePolicyDocument" --output json > "${STATE}/live/${role_name}-trust.json" 2>"${STATE}/live/${role_name}.err"; then
      note_missing "IAM role ${role_name}. This script will not create it."
      continue
    fi
    save_live_permissions "$role_name"
    if python3 infrastructure/check_role_permissions.py \
      "${STATE}/iam/${policy_name}" \
      "${STATE}/live/${role_name}-permissions.json" \
      "${STATE}/iam/${trust_name}" \
      "${STATE}/live/${role_name}-trust.json" > "${STATE}/live/${role_name}-gap.txt"; then
      say "PERMISSIONS PRESENT ${role_name}. No permissions will be added."
    else
      say "PERMISSION GAPS ${role_name}. These are not added automatically:"
      while IFS= read -r line; do
        note_missing "${role_name}: ${line#MISSING }"
      done < "${STATE}/live/${role_name}-gap.txt"
    fi
  done

  ssm_count="$(aws iam list-attached-role-policies --role-name "$EC2_ROLE" --query "length(AttachedPolicies[?PolicyArn=='arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore'])" --output text 2>/dev/null || echo "ERROR")"
  if [[ "$ssm_count" == "1" ]]; then
    say "PERMISSIONS PRESENT ${EC2_ROLE} managed policy AmazonSSMManagedInstanceCore."
  else
    note_missing "managed policy AmazonSSMManagedInstanceCore on ${EC2_ROLE}. Session Manager needs it. This script will not attach it."
  fi

  INSTANCE_PROFILE="$(aws iam list-instance-profiles-for-role --role-name "$EC2_ROLE" --query "InstanceProfiles[0].InstanceProfileName" --output text 2>/dev/null || true)"
  if [[ -z "$INSTANCE_PROFILE" || "$INSTANCE_PROFILE" == "None" ]]; then
    INSTANCE_PROFILE=""
    note_missing "EC2 instance profile containing ${EC2_ROLE}. This script will not create a profile or add the role to one."
  else
    say "REUSE instance profile ${INSTANCE_PROFILE} for ${EC2_ROLE}."
  fi

  oidc_arn="arn:aws:iam::${AWS_ACCOUNT_ID}:oidc-provider/token.actions.githubusercontent.com"
  if aws iam get-open-id-connect-provider --open-id-connect-provider-arn "$oidc_arn" >/dev/null 2>&1; then
    say "REUSE GitHub OIDC provider ${oidc_arn}."
  else
    note_missing "GitHub OIDC provider ${oidc_arn}. This script will not create it."
  fi

  say "S3 bucket ${ARTIFACT_BUCKET} is reused. This script does not create it and does not change its configuration."
  if aws s3api head-bucket --bucket "$ARTIFACT_BUCKET" >/dev/null 2>"${STATE}/head-bucket.err"; then
    say "BUCKET READABLE ${ARTIFACT_BUCKET}."
  elif grep -Eq '404|NoSuchBucket|Not Found' "${STATE}/head-bucket.err"; then
    note_missing "S3 bucket ${ARTIFACT_BUCKET}. This script will not create it."
  else
    say "BUCKET UNVERIFIED ${ARTIFACT_BUCKET}. This caller cannot read the bucket configuration. No bucket settings will be changed."
  fi

  if [[ "$PREREQ_MISSING" != "0" ]]; then
    say "Administrator actions, not performed by this script:"
    say "  aws iam create-open-id-connect-provider --url https://token.actions.githubusercontent.com --client-id-list sts.amazonaws.com --thumbprint-list 6938fd4d98bab03faadb97b34396831e3780aea1"
    say "  aws iam create-instance-profile --instance-profile-name ${PROJECT_PREFIX}-ec2-profile"
    say "  aws iam add-role-to-instance-profile --instance-profile-name ${PROJECT_PREFIX}-ec2-profile --role-name ${EC2_ROLE}"
    say "  aws iam attach-role-policy --role-name ${EC2_ROLE} --policy-arn arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
    say "  Confirm ${ARTIFACT_BUCKET} remains in ap-south-2 with versioning, encryption, Block Public Access, and EventBridge notifications. Do not recreate it."
  fi
}

report_prerequisites

if [[ "$MODE" != "apply" ]]; then
  say "Plan only. No resources were created or changed."
  say "Review the reused roles and missing prerequisites above, then run:"
  say "CONFIRM_CREATE=yes bash infrastructure/create-resources.sh --apply"
  exit 0
fi

[[ "$PREREQ_MISSING" == "0" ]] || fail "Prerequisites are missing. No resources were created or changed."
[[ "$CONFIRM_CREATE" == "yes" ]] || fail "Refusing to apply. Set CONFIRM_CREATE=yes after you approve the plan."

apply_bucket() {
  say "Reusing S3 bucket ${ARTIFACT_BUCKET}. Bucket configuration is left unchanged."
}

apply_codebuild() {
  python3 infrastructure/aws_payloads.py codebuild-create > "${STATE}/codebuild-create.json"
  python3 infrastructure/aws_payloads.py codebuild-update > "${STATE}/codebuild-update.json"
  if aws codebuild batch-get-projects --names "$BUILD_NAME" --query "projects[0].name" --output text | grep -qx "$BUILD_NAME"; then
    say "Updating CodeBuild project ${BUILD_NAME}"
    aws codebuild update-project --cli-input-json "file://${STATE}/codebuild-update.json" >/dev/null
  else
    say "Creating CodeBuild project ${BUILD_NAME}"
    aws codebuild create-project --cli-input-json "file://${STATE}/codebuild-create.json" >/dev/null
  fi
}

apply_codedeploy() {
  if ! aws deploy get-application --application-name "$APP_NAME" >/dev/null 2>&1; then
    say "Creating CodeDeploy application ${APP_NAME}"
    aws deploy create-application \
      --application-name "$APP_NAME" \
      --compute-platform Server \
      --tags "Key=${TAG_KEY},Value=${TAG_VALUE}" "Key=Name,Value=${APP_NAME}" >/dev/null
  else
    say "CodeDeploy application already exists: ${APP_NAME}"
  fi
  if aws deploy get-deployment-group --application-name "$APP_NAME" --deployment-group-name "$GROUP_NAME" >/dev/null 2>&1; then
    say "Updating deployment group ${GROUP_NAME}"
    aws deploy update-deployment-group \
      --application-name "$APP_NAME" \
      --current-deployment-group-name "$GROUP_NAME" \
      --service-role-arn "$DEPLOY_ROLE_ARN" \
      --deployment-config-name CodeDeployDefault.OneAtATime \
      --ec2-tag-filters "Key=${TAG_KEY},Value=${TAG_VALUE},Type=KEY_AND_VALUE" \
      --auto-rollback-configuration enabled=true,events=DEPLOYMENT_FAILURE >/dev/null
  else
    say "Creating deployment group ${GROUP_NAME}"
    aws deploy create-deployment-group \
      --application-name "$APP_NAME" \
      --deployment-group-name "$GROUP_NAME" \
      --service-role-arn "$DEPLOY_ROLE_ARN" \
      --deployment-config-name CodeDeployDefault.OneAtATime \
      --ec2-tag-filters "Key=${TAG_KEY},Value=${TAG_VALUE},Type=KEY_AND_VALUE" \
      --deployment-style deploymentType=IN_PLACE,deploymentOption=WITHOUT_TRAFFIC_CONTROL \
      --auto-rollback-configuration enabled=true,events=DEPLOYMENT_FAILURE >/dev/null
  fi
  aws deploy tag-resource \
    --resource-arn "arn:aws:codedeploy:${AWS_REGION}:${AWS_ACCOUNT_ID}:application:${APP_NAME}" \
    --tags "Key=${TAG_KEY},Value=${TAG_VALUE}" "Key=Name,Value=${APP_NAME}"
  say "CodeDeploy targets EC2 instances tagged ${TAG_KEY}=${TAG_VALUE}."
  say "Confirm rollback later with: aws deploy get-deployment-group --application-name ${APP_NAME} --deployment-group-name ${GROUP_NAME} --query deploymentGroupInfo.autoRollbackConfiguration"
}

apply_github_source() {
  if [[ -z "$GITHUB_OWNER" || -z "$GITHUB_REPO" ]]; then
    fail "GITHUB_OWNER and GITHUB_REPO are required. The GitHub role is not created by this script."
  fi
  printf '%s' "$GITHUB_OWNER" | grep -Eq '^[A-Za-z0-9_.-]+$' || fail "GITHUB_OWNER contains unsupported characters."
  printf '%s' "$GITHUB_REPO" | grep -Eq '^[A-Za-z0-9_.-]+$' || fail "GITHUB_REPO contains unsupported characters."
  say "Reusing GitHub role ${GITHUB_ROLE_ARN}. Its trust policy and permissions are not modified."
  say "GitHub variable AWS_DEPLOY_ROLE_ARN=${GITHUB_ROLE_ARN}"
  say "GitHub variable AWS_ARTIFACT_BUCKET=${ARTIFACT_BUCKET}"
}

apply_pipeline() {
  if [[ -z "$GITHUB_OWNER" || -z "$GITHUB_REPO" ]]; then
    fail "Pipeline not created. GITHUB_OWNER and GITHUB_REPO are required."
  fi
  export GITHUB_OWNER GITHUB_REPO GITHUB_BRANCH
  if aws codepipeline get-pipeline --name "$PIPELINE_NAME" >/dev/null 2>&1; then
    say "Updating pipeline ${PIPELINE_NAME}"
    aws codepipeline get-pipeline --name "$PIPELINE_NAME" --output json > "${STATE}/pipeline-current.json"
    python3 infrastructure/aws_payloads.py pipeline-update < "${STATE}/pipeline-current.json" > "${STATE}/pipeline-update.json"
    aws codepipeline update-pipeline --cli-input-json "file://${STATE}/pipeline-update.json" >/dev/null
  else
    say "Creating pipeline ${PIPELINE_NAME}"
    python3 infrastructure/aws_payloads.py pipeline-create > "${STATE}/pipeline-create.json"
    aws codepipeline create-pipeline --cli-input-json "file://${STATE}/pipeline-create.json" >/dev/null
  fi
  python3 - "$ARTIFACT_BUCKET" <<'PY' > "${STATE}/source-event.json"
import json, sys
# Native S3 EventBridge notification. This pattern does not use CloudTrail.
# The exact key avoids starting the pipeline when CodePipeline writes its own artifacts.
json.dump({
  "source": ["aws.s3"],
  "detail-type": ["Object Created"],
  "detail": {
    "bucket": {"name": [sys.argv[1]]},
    "object": {"key": ["source/github-source.zip"]}
  }
}, sys.stdout)
PY
  aws events put-rule \
    --name "${PROJECT_PREFIX}-source" \
    --event-pattern "file://${STATE}/source-event.json" \
    --state ENABLED \
    --description "Start the PIP pipeline when GitHub publishes the source zip" \
    --tags "Key=${TAG_KEY},Value=${TAG_VALUE}" "Key=Name,Value=${PROJECT_PREFIX}-source" >/dev/null
  aws events put-targets \
    --rule "${PROJECT_PREFIX}-source" \
    --targets "Id=StartPipeline,Arn=arn:aws:codepipeline:${AWS_REGION}:${AWS_ACCOUNT_ID}:${PIPELINE_NAME},RoleArn=${EVENTS_ROLE_ARN}" >/dev/null
  say "Pipeline ${PIPELINE_NAME} uses ${EVENTS_ROLE_ARN}. The bucket notification configuration is not changed."
  say "An administrator must confirm EventBridge is enabled on ${ARTIFACT_BUCKET}. Without that, the rule does not see the source upload."
  say "MANUAL STEP: in the GitHub repository, add Actions variables AWS_DEPLOY_ROLE_ARN and AWS_ARTIFACT_BUCKET, then push main."
}

ensure_security_group() {
  vpc_id="$1"
  existing="$(aws ec2 describe-security-groups --filters "Name=group-name,Values=${SG_NAME}" "Name=vpc-id,Values=${vpc_id}" --query "SecurityGroups[0].GroupId" --output text)"
  if [[ -z "$existing" || "$existing" == "None" ]]; then
    say "Creating security group ${SG_NAME}"
    existing="$(aws ec2 create-security-group \
      --group-name "$SG_NAME" \
      --description "HTTP from the approved PIP test CIDR" \
      --vpc-id "$vpc_id" \
      --tag-specifications "ResourceType=security-group,Tags=[{Key=Name,Value=${SG_NAME}},{Key=${TAG_KEY},Value=${TAG_VALUE}}]" \
      --query "GroupId" --output text)"
  else
    say "Reusing security group ${existing}"
  fi
  if aws ec2 authorize-security-group-ingress --group-id "$existing" --ip-permissions "IpProtocol=tcp,FromPort=80,ToPort=80,IpRanges=[{CidrIp=${HTTP_CIDR}}]" >/dev/null 2>"${STATE}/sg-ingress.err"; then
    say "Opened TCP 80 from ${HTTP_CIDR}"
  else
    if grep -q InvalidPermission.Duplicate "${STATE}/sg-ingress.err"; then
      say "TCP 80 from ${HTTP_CIDR} is already allowed."
    else
      cat "${STATE}/sg-ingress.err" >&2
      fail "Could not authorize HTTP ingress."
    fi
  fi
  aws ec2 describe-security-groups --group-ids "$existing" --output json > "${STATE}/sg.json"
  python3 - "${STATE}/sg.json" <<'PY'
import json
import sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
for perm in data["SecurityGroups"][0].get("IpPermissions", []):
    if perm.get("FromPort") == 22 or perm.get("ToPort") == 22 or perm.get("IpProtocol") == "-1":
        raise SystemExit("ERROR: security group allows SSH or all traffic. Remove that rule before using this evaluation group.")
PY
  printf '%s\n' "$existing"
}

wait_for_user_data() {
  instance_id="$1"
  say "Waiting until user data finishes and the CodeDeploy agent is active on ${instance_id}."
  say "The pipeline is not created until this check succeeds."
  attempt=0
  online=0
  while [[ "$attempt" -lt 36 ]]; do
    ping="$(aws ssm describe-instance-information --filters "Key=InstanceIds,Values=${instance_id}" --query "InstanceInformationList[0].PingStatus" --output text 2>/dev/null || true)"
    if [[ "$ping" == "Online" ]]; then
      online=1
      break
    fi
    attempt=$((attempt + 1))
    sleep 10
  done
  if [[ "$online" -ne 1 ]]; then
    fail "Instance ${instance_id} did not register with Systems Manager. No pipeline was created."
  fi
  cat <<'JSON' > "${STATE}/agent-check.json"
{
  "commands": [
    "test -f /var/lib/siddesha-pip/user-data-complete",
    "systemctl is-active --quiet nginx",
    "systemctl is-active --quiet codedeploy-agent"
  ]
}
JSON
  command_id="$(aws ssm send-command \
    --instance-ids "$instance_id" \
    --document-name AWS-RunShellScript \
    --comment "Confirm user data and the CodeDeploy agent" \
    --parameters "file://${STATE}/agent-check.json" \
    --query "Command.CommandId" --output text)"
  attempt=0
  while [[ "$attempt" -lt 18 ]]; do
    status="$(aws ssm get-command-invocation --command-id "$command_id" --instance-id "$instance_id" --query "Status" --output text 2>/dev/null || true)"
    case "$status" in
      Success)
        say "User data completed. Nginx and the CodeDeploy agent are active."
        return 0
        ;;
      Failed|Cancelled|TimedOut)
        aws ssm get-command-invocation --command-id "$command_id" --instance-id "$instance_id" --query "StandardErrorContent" --output text || true
        fail "The instance is online, but user data or the CodeDeploy agent is not ready. No pipeline was created."
        ;;
    esac
    attempt=$((attempt + 1))
    sleep 10
  done
  fail "Timed out waiting for the CodeDeploy agent check. No pipeline was created."
}

apply_ec2() {
  [[ "$CREATE_EC2" == "yes" ]] || return 0
  [[ -n "$INSTANCE_PROFILE" ]] || fail "EC2 instance profile for ${EC2_ROLE} is missing. No instance was launched."
  vpc_id="$(aws ec2 describe-vpcs --filters Name=isDefault,Values=true --query "Vpcs[0].VpcId" --output text)"
  if [[ -z "$vpc_id" || "$vpc_id" == "None" ]]; then
    fail "No default VPC in ap-south-2. This script does not create a VPC. Create a public subnet path, then rerun."
  fi
  subnet_id="$(aws ec2 describe-subnets --filters "Name=vpc-id,Values=${vpc_id}" "Name=map-public-ip-on-launch,Values=true" --query "sort_by(Subnets,&AvailabilityZone)[0].SubnetId" --output text)"
  if [[ -z "$subnet_id" || "$subnet_id" == "None" ]]; then
    fail "No public subnet with map-public-ip-on-launch in the default VPC."
  fi
  sg_id="$(ensure_security_group "$vpc_id")"
  instance_ids="$(aws ec2 describe-instances \
    --filters "Name=tag:${TAG_KEY},Values=${TAG_VALUE}" "Name=tag:Name,Values=${PROJECT_PREFIX}-web" "Name=instance-state-name,Values=pending,running,stopping,stopped" \
    --query "Reservations[].Instances[].InstanceId" --output text)"
  if [[ "$instance_ids" == "None" ]]; then
    instance_ids=""
  fi
  word_count="$(printf '%s\n' "$instance_ids" | wc -w | tr -d ' ')"
  if [[ "$word_count" -gt 1 ]]; then
    fail "More than one matching instance exists: ${instance_ids}. Refusing to launch another."
  fi
  if [[ "$word_count" -eq 1 ]]; then
    say "Reusing EC2 instance ${instance_ids}"
    INSTANCE_ID="$instance_ids"
  else
    ami_id="$(aws ssm get-parameter --name /aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64 --query "Parameter.Value" --output text)"
    say "Waiting 15 seconds for the instance profile to become usable."
    sleep 15
    say "Launching ${INSTANCE_TYPE} from ${ami_id} in ${subnet_id}. Termination protection is enabled."
    INSTANCE_ID="$(aws ec2 run-instances \
      --image-id "$ami_id" \
      --instance-type "$INSTANCE_TYPE" \
      --iam-instance-profile "Name=${INSTANCE_PROFILE}" \
      --security-group-ids "$sg_id" \
      --subnet-id "$subnet_id" \
      --associate-public-ip-address \
      --disable-api-termination \
      --metadata-options "HttpTokens=required,HttpEndpoint=enabled,HttpPutResponseHopLimit=2" \
      --block-device-mappings '[{"DeviceName":"/dev/xvda","Ebs":{"VolumeSize":8,"VolumeType":"gp3","Encrypted":true,"DeleteOnTermination":true}}]' \
      --user-data "file://${ROOT}/infrastructure/ec2-user-data.sh" \
      --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=${PROJECT_PREFIX}-web},{Key=${TAG_KEY},Value=${TAG_VALUE}}]" "ResourceType=volume,Tags=[{Key=Name,Value=${PROJECT_PREFIX}-web},{Key=${TAG_KEY},Value=${TAG_VALUE}}]" \
      --count 1 \
      --query "Instances[0].InstanceId" --output text)"
    say "Launched ${INSTANCE_ID}. Waiting until the instance status checks pass."
    aws ec2 wait instance-status-ok --instance-ids "$INSTANCE_ID"
  fi
  wait_for_user_data "$INSTANCE_ID"
  public_ip="$(aws ec2 describe-instances --instance-ids "$INSTANCE_ID" --query "Reservations[0].Instances[0].PublicIpAddress" --output text)"
  say "Instance: ${INSTANCE_ID}"
  say "Public IP: ${public_ip}"
  say "Use Session Manager. SSH is not opened: aws ssm start-session --target ${INSTANCE_ID} --region ${AWS_REGION}"
  printf 'INSTANCE_ID=%s\nSECURITY_GROUP_ID=%s\nSUBNET_ID=%s\n' "$INSTANCE_ID" "$sg_id" "$subnet_id" > "${STATE}/ec2.env"
  chmod 600 "${STATE}/ec2.env"
}

apply_bucket
apply_codebuild
apply_codedeploy
apply_ec2
apply_github_source
apply_pipeline

cat > "${STATE}/resources.env" <<EOF
AWS_ACCOUNT_ID=${AWS_ACCOUNT_ID}
AWS_REGION=${AWS_REGION}
ARTIFACT_BUCKET=${ARTIFACT_BUCKET}
PROJECT_PREFIX=${PROJECT_PREFIX}
PIPELINE_NAME=${PIPELINE_NAME}
BUILD_NAME=${BUILD_NAME}
APP_NAME=${APP_NAME}
GROUP_NAME=${GROUP_NAME}
PIPELINE_ROLE=${PIPELINE_ROLE}
BUILD_ROLE=${BUILD_ROLE}
DEPLOY_ROLE=${DEPLOY_ROLE}
EC2_ROLE=${EC2_ROLE}
EVENTS_ROLE=${EVENTS_ROLE}
GITHUB_ROLE=${GITHUB_ROLE}
INSTANCE_PROFILE=${INSTANCE_PROFILE}
GITHUB_OWNER=${GITHUB_OWNER}
GITHUB_REPO=${GITHUB_REPO}
GITHUB_BRANCH=${GITHUB_BRANCH}
EOF
chmod 600 "${STATE}/resources.env"

say "Apply finished. No resources were deleted."
say "Recorded names in infrastructure/.state/resources.env"
say "Next: set the two GitHub Actions variables, push main, then run bash infrastructure/verify-resources.sh"
