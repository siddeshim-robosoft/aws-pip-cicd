#!/bin/bash
# Source checks used by CodeBuild and by local validation. Does not call AWS.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

fail() {
  echo "ERROR: $1" >&2
  exit 1
}

require_file() {
  [[ -f "$1" ]] || fail "missing $1"
}

require_file app/index.html
require_file app/style.css
require_file app/app.js
require_file app/version.json
require_file appspec.yml
require_file buildspec.yml
require_file scripts/install_dependencies.sh
require_file scripts/stop_server.sh
require_file scripts/set_permissions.sh
require_file scripts/start_server.sh
require_file scripts/validate_service.sh

for script in scripts/*.sh; do
  head -n 1 "$script" | grep -q 'bash' || fail "$script is missing a bash shebang"
  grep -q 'set -euo pipefail' "$script" || fail "$script does not stop on errors"
done

grep -q "AWS CI/CD PIP Demonstration" app/index.html || fail "homepage is missing the application name"
grep -q "Deployment status" app/index.html || fail "homepage is missing deployment status"
grep -q "Application version" app/index.html || fail "homepage is missing application version"
grep -q "Deployment timestamp" app/index.html || fail "homepage is missing deployment timestamp"
grep -q "Environment" app/index.html || fail "homepage is missing environment"
grep -q 'id="environment">AWS EC2' app/index.html || fail "homepage environment is not AWS EC2"
grep -q "viewport" app/index.html || fail "homepage is missing a responsive viewport"
grep -q "version.json" app/app.js || fail "app.js does not load version.json"

python3 - <<'PY'
import json
import sys

with open("app/version.json", encoding="utf-8") as handle:
    data = json.load(handle)
expected = {
    "application": "AWS CI/CD PIP Demonstration",
    "version": "1.0.0",
    "environment": "AWS EC2",
    "deployedAt": "pending-build",
}
for key, value in expected.items():
    if data.get(key) != value:
        sys.exit("ERROR: version.json {0} is {1!r}".format(key, data.get(key)))
if "1.0.0" not in open("app/index.html", encoding="utf-8").read():
    sys.exit("ERROR: homepage does not show version 1.0.0")
print("version.json matches the homepage version")
PY

for hook in ApplicationStop BeforeInstall AfterInstall ApplicationStart ValidateService; do
  grep -q "$hook" appspec.yml || fail "appspec.yml is missing $hook"
done

grep -q "scripts/stop_server.sh" appspec.yml || fail "ApplicationStop script is not wired"
grep -q "scripts/install_dependencies.sh" appspec.yml || fail "BeforeInstall script is not wired"
grep -q "scripts/set_permissions.sh" appspec.yml || fail "AfterInstall script is not wired"
grep -q "scripts/start_server.sh" appspec.yml || fail "ApplicationStart script is not wired"
grep -q "scripts/validate_service.sh" appspec.yml || fail "ValidateService script is not wired"
grep -q "/opt/siddesha-pip/incoming" appspec.yml || fail "appspec.yml does not stage files before publishing"

grep -q "appspec.yml" buildspec.yml || fail "buildspec.yml does not include appspec.yml"
grep -q "scripts/\*\*/\*" buildspec.yml || fail "buildspec.yml does not include scripts"
grep -q "app/\*\*/\*" buildspec.yml || fail "buildspec.yml does not include app"
grep -q "discard-paths: no" buildspec.yml || fail "buildspec.yml may flatten the artifact"
grep -q "tests/test_app.sh" buildspec.yml || fail "buildspec.yml does not run the tests"

echo "Application checks passed."
