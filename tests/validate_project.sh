#!/bin/bash
# Local checks. This script does not call AWS.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

echo "Checking shell syntax"
for script in scripts/*.sh infrastructure/*.sh tests/*.sh; do
  bash -n "$script"
done

echo "Checking Python syntax"
python3 -m py_compile tests/stamp_version.py infrastructure/render_policies.py infrastructure/aws_payloads.py infrastructure/check_role_permissions.py infrastructure/s3_read_status.py

echo "Checking IAM JSON"
for policy in iam/*.json; do
  python3 -m json.tool "$policy" >/dev/null
done

if grep -R -n -E 'AKIA[0-9A-Z]{16}|aws_secret_access_key|ASIA[0-9A-Z]{16}' \
  --exclude-dir .git --exclude-dir .state --exclude 'validate_project.sh' . ; then
  echo "ERROR: a credential-like value was found." >&2
  exit 1
fi

if grep -R -n 'AdministratorAccess' --exclude-dir .git --exclude '*.md' --exclude 'validate_project.sh' . ; then
  echo "ERROR: AdministratorAccess is present." >&2
  exit 1
fi

bash tests/test_app.sh

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cp -R app "$work/app"
python3 tests/stamp_version.py "$work"
python3 - "$work" <<'PY'
import json, sys
from pathlib import Path
root = Path(sys.argv[1])
data = json.loads((root / "app" / "version.json").read_text())
html = (root / "app" / "index.html").read_text()
if data["deployedAt"] == "pending-build":
    raise SystemExit("stamp did not change deployedAt")
if data["deployedAt"] not in html:
    raise SystemExit("stamp did not update index.html")
if "pending-build" in html:
    raise SystemExit("index.html still contains pending-build")
print("stamp_version.py updated a copy without being checked further")
PY
grep -q 'pending-build' app/version.json
grep -q 'pending-build' app/index.html

export AWS_ACCOUNT_ID=111111111111
export AWS_REGION=ap-south-2
export ARTIFACT_BUCKET=siddesha-pip-cicd-artifacts-111111111111
export PROJECT_PREFIX=siddesha-pip-cicd
export GITHUB_OWNER=example-owner
export GITHUB_REPO=aws-pip-cicd
export GITHUB_BRANCH=main
export TAG_KEY=PIPProject
export TAG_VALUE=siddesha-pip-evaluation
export CODEBUILD_ROLE_ARN="arn:aws:iam::111111111111:role/codebuild-role-permission-policy"
export CODEPIPELINE_ROLE_ARN="arn:aws:iam::111111111111:role/codepipeline-role-permission-policy"
python3 infrastructure/render_policies.py "$work/iam" >/dev/null
python3 - "$work/iam" <<'PY'
import json, sys
from pathlib import Path
iam = Path(sys.argv[1])
pipeline = json.loads((iam / "codepipeline-policy.json").read_text())
blob = json.dumps(pipeline)
if "111111111111" not in blob or "codeconnections:" in blob:
    raise SystemExit("rendered pipeline policy has an unexpected connection or account")
if "source/github-source.zip" not in blob or "siddesha-pip-cicd-pipeline/*" not in blob:
    raise SystemExit("pipeline S3 access is not limited to the source object and pipeline prefix")
for path in iam.glob("*.json"):
    parsed = json.loads(path.read_text())
    for statement in parsed.get("Statement", []):
        actions = statement.get("Action", [])
        if isinstance(actions, str):
            actions = [actions]
        if "*" in actions:
            raise SystemExit("{0} grants Action *".format(path.name))
print("rendered policies are scoped")
PY

python3 infrastructure/aws_payloads.py pipeline-create > "$work/pipeline.json"
python3 - "$work/pipeline.json" <<'PY'
import json, sys
doc = json.load(open(sys.argv[1]))
stages = [stage["name"] for stage in doc["pipeline"]["stages"]]
if stages != ["Source", "Build", "Deploy"]:
    raise SystemExit("unexpected stages: {0}".format(stages))
source = doc["pipeline"]["stages"][0]["actions"][0]
if source["actionTypeId"]["provider"] != "S3":
    raise SystemExit("source provider is not S3")
if source["configuration"]["PollForSourceChanges"] != "false":
    raise SystemExit("source polling was left enabled")
if source["configuration"]["S3ObjectKey"] != "source/github-source.zip":
    raise SystemExit("unexpected source key")
if doc["pipeline"].get("executionMode") != "QUEUED":
    raise SystemExit("pipeline execution mode is not QUEUED")
if doc["pipeline"]["roleArn"] != "arn:aws:iam::111111111111:role/codepipeline-role-permission-policy":
    raise SystemExit("pipeline role ARN is not the administrator role")
print("pipeline payload has Source, Build, and Deploy")
PY

python3 - <<'PY'
import json
import subprocess
import tempfile
from pathlib import Path

root = Path("infrastructure/check_role_permissions.py")
expected = {
    "Version": "2012-10-17",
    "Statement": [{
        "Effect": "Allow",
        "Action": ["s3:GetObject", "s3:PutObject"],
        "Resource": "arn:aws:s3:::example/prefix/*",
    }],
}
trust = {
    "Version": "2012-10-17",
    "Statement": [{
        "Effect": "Allow",
        "Principal": {"Service": "codepipeline.amazonaws.com"},
        "Action": "sts:AssumeRole",
    }],
}
complete = {
    "Version": "2012-10-17",
    "Statement": [
        expected["Statement"][0],
        {"Effect": "Deny", "Action": "s3:GetObject", "Resource": "*", "Condition": {"StringNotEquals": {"aws:RequestedRegion": "ap-south-2"}}},
    ],
}
short = {
    "Version": "2012-10-17",
    "Statement": [{
        "Effect": "Allow",
        "Action": "s3:GetObject",
        "Resource": "arn:aws:s3:::example/prefix/*",
    }],
}
with tempfile.TemporaryDirectory() as directory:
    base = Path(directory)
    (base / "expected.json").write_text(json.dumps(expected))
    (base / "trust.json").write_text(json.dumps(trust))
    (base / "complete.json").write_text(json.dumps(complete))
    (base / "short.json").write_text(json.dumps(short))
    good = subprocess.run(["python3", str(root), str(base / "expected.json"), str(base / "complete.json"), str(base / "trust.json"), str(base / "trust.json")], capture_output=True, text=True)
    if good.returncode != 0 or good.stdout.strip() != "OK":
        raise SystemExit(good.stdout + good.stderr)
    bad = subprocess.run(["python3", str(root), str(base / "expected.json"), str(base / "short.json"), str(base / "trust.json"), str(base / "trust.json")], capture_output=True, text=True)
    if bad.returncode == 0 or "s3:PutObject" not in bad.stdout:
        raise SystemExit("missing permission was not reported")
print("role permission comparison reports gaps and ignores an extra deny")
PY

python3 - <<'PY'
from pathlib import Path
forbidden = (
    "aws iam create-role",
    "aws iam put-role-policy",
    "aws iam update-assume-role-policy",
    "aws iam attach-role-policy",
    "aws iam create-instance-profile",
    "aws iam add-role-to-instance-profile",
    "aws iam create-open-id-connect-provider",
    "aws iam delete-role",
    "aws s3api create-bucket",
    "aws s3api put-bucket",
    "aws s3api delete-bucket",
)
for path in (Path("infrastructure/create-resources.sh"), Path("infrastructure/cleanup.sh")):
    for number, line in enumerate(path.read_text().splitlines(), 1):
        stripped = line.strip()
        if stripped.startswith("say ") or stripped.startswith("say\""):
            continue
        for item in forbidden:
            if item in line:
                raise SystemExit("{0}:{1} calls {2}".format(path, number, item))
text = Path("infrastructure/create-resources.sh").read_text()
for role in (
    "codepipeline-role-permission-policy",
    "codebuild-role-permission-policy",
    "codedeploy-role-permission-policy",
    "ec2-role-permission-policy",
    "events-role-permission-policy",
    "github-oidc-role-permission-policy",
):
    if role not in text:
        raise SystemExit("missing reused role {0}".format(role))
print("setup and cleanup do not create, edit, or delete the administrator IAM roles or the artifact bucket")
PY

python3 - <<'PY'
import json
import subprocess
from pathlib import Path

script = Path("infrastructure/s3_read_status.py")
cases = [
    ("classify", "An error occurred (403) when calling the HeadBucket operation: Forbidden\n", "ACCESS DENIED"),
    ("classify", "An error occurred (AccessDenied) when calling the GetBucketVersioning operation: not authorized to perform: s3:GetBucketVersioning\n", "ACCESS DENIED"),
    ("classify", "An error occurred (404) when calling the HeadBucket operation: Not Found\n", "MISSING"),
    ("classify", "An error occurred (NoSuchBucket) when calling the GetBucketEncryption operation: The specified bucket does not exist\n", "MISSING"),
    ("classify", "An error occurred (NoSuchPublicAccessBlockConfiguration) when calling the GetPublicAccessBlock operation: The public access block configuration was not found\n", "NOT CONFIGURED"),
    ("classify", "An error occurred (ServerSideEncryptionConfigurationNotFoundError) when calling the GetBucketEncryption operation: The server side encryption configuration was not found\n", "NOT CONFIGURED"),
    ("versioning", "Enabled\n", "ENABLED"),
    ("versioning", "None\n", "NOT CONFIGURED"),
    ("encryption", "AES256\n", "AES256"),
    ("public-access", json.dumps({"PublicAccessBlockConfiguration": {"BlockPublicAcls": True, "IgnorePublicAcls": True, "BlockPublicPolicy": True, "RestrictPublicBuckets": True}}), "ENABLED"),
    ("eventbridge", json.dumps({"EventBridgeConfiguration": {}}), "ENABLED"),
    ("eventbridge", "{}", "NOT CONFIGURED"),
]
for mode, payload, expected in cases:
    result = subprocess.run(["python3", str(script), mode], input=payload, capture_output=True, text=True, check=True)
    if result.stdout.strip() != expected:
        raise SystemExit("{0} returned {1!r}, expected {2}".format(mode, result.stdout.strip(), expected))

verify = Path("infrastructure/verify-resources.sh").read_text()
lines = verify.splitlines()
head_index = next(index for index, line in enumerate(lines) if "aws s3api head-bucket" in line)
before_existence = "\n".join(lines[:head_index])
if "get-public-access-block" in before_existence:
    raise SystemExit("public access block is used to decide whether the bucket exists")
for call in (
    "get-bucket-versioning",
    "get-bucket-encryption",
    "get-public-access-block",
    "get-bucket-notification-configuration",
):
    if call not in verify:
        raise SystemExit("missing independent S3 check {0}".format(call))
if '[[ "$AWS_ACCOUNT_ID" == "312892679288" ]]' not in verify or '[[ "$AWS_REGION" == "ap-south-2" ]]' not in verify:
    raise SystemExit("account or region validation was removed")
print("S3 existence is separate from configuration, and access denied is not reported as missing")
PY

echo "Local validation passed."
