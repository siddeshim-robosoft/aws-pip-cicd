#!/bin/bash
# Check the local AWS CLI without changing credentials or creating resources.
set -euo pipefail

echo "Checking the AWS CLI. This script does not create or delete resources."

if ! command -v aws >/dev/null 2>&1; then
  echo "ERROR: the aws command is not installed." >&2
  echo "Install AWS CLI v2, then run aws configure or aws sso login." >&2
  exit 1
fi

if ! command -v python3 >/dev/null 2>&1; then
  echo "ERROR: python3 is required by the setup scripts." >&2
  exit 1
fi

aws --version

if ! IDENTITY="$(aws sts get-caller-identity --output json 2>/tmp/siddesha-pip-sts.err)"; then
  echo "ERROR: AWS credentials are not available. No resources were changed." >&2
  cat /tmp/siddesha-pip-sts.err >&2 || true
  rm -f /tmp/siddesha-pip-sts.err
  exit 1
fi
rm -f /tmp/siddesha-pip-sts.err

python3 -c 'import json,sys; data=json.loads(sys.argv[1]); print("Account: {0}".format(data["Account"])); print("Identity: {0}".format(data["Arn"]))' "$IDENTITY"

CONFIGURED_REGION="$(aws configure get region || true)"
echo "Configured region: ${CONFIGURED_REGION:-unset}"
echo "Project region: ap-south-2"

if [[ "$CONFIGURED_REGION" != "ap-south-2" ]]; then
  echo "The CLI default region is not ap-south-2."
  echo "The project scripts export AWS_DEFAULT_REGION=ap-south-2 for their own commands."
  echo "To change your default, run: aws configure set region ap-south-2"
fi

echo "CLI check completed. No resources were changed."
