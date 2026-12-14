#!/bin/bash
# ValidateService: require Nginx, HTTP 200, the application name, and a stamped version.
set -euo pipefail

if ! systemctl is-active --quiet nginx; then
  echo "ERROR: nginx is not active." >&2
  systemctl status nginx --no-pager || true
  exit 1
fi

attempt=1
http_code=""
while [[ "$attempt" -le 6 ]]; do
  http_code="$(curl -sS -o /tmp/pip-index.html -w "%{http_code}" --max-time 5 http://127.0.0.1/ || true)"
  if [[ "$http_code" == "200" ]]; then
    break
  fi
  echo "Homepage attempt ${attempt} returned ${http_code:-curl-failed}."
  attempt=$((attempt + 1))
  sleep 2
done

restore_previous() {
  previous="/usr/share/nginx/html.previous"
  live="/usr/share/nginx/html"
  if [[ ! -d "$previous" ]]; then
    echo "No previous web root is available to restore."
    return 0
  fi
  echo "Restoring the previous web root after validation failed."
  rm -rf /usr/share/nginx/html.failed
  if [[ -d "$live" ]]; then
    mv "$live" /usr/share/nginx/html.failed
  fi
  mv "$previous" "$live"
  systemctl restart nginx || true
}

if [[ "$http_code" != "200" ]]; then
  echo "ERROR: homepage did not return HTTP 200." >&2
  restore_previous
  exit 1
fi

if ! grep -q "AWS CI/CD PIP Demonstration" /tmp/pip-index.html; then
  echo "ERROR: homepage does not contain the application name." >&2
  restore_previous
  exit 1
fi

if grep -q "pending-build" /tmp/pip-index.html; then
  echo "ERROR: homepage still has the unstamped deployment timestamp." >&2
  restore_previous
  exit 1
fi

for asset in style.css app.js version.json; do
  asset_code="$(curl -sS -o /dev/null -w "%{http_code}" --max-time 5 "http://127.0.0.1/${asset}" || true)"
  if [[ "$asset_code" != "200" ]]; then
    echo "ERROR: /${asset} returned ${asset_code:-curl-failed}." >&2
    restore_previous
    exit 1
  fi
done

if ! curl -fsS --max-time 5 http://127.0.0.1/version.json -o /tmp/pip-version.json; then
  echo "ERROR: version.json request failed." >&2
  restore_previous
  exit 1
fi

if ! python3 - <<'PY'
import json
import sys

with open("/tmp/pip-version.json", encoding="utf-8") as handle:
    data = json.load(handle)

required = ("application", "version", "environment", "deployedAt", "sourceRevision")
missing = [key for key in required if not data.get(key)]
if missing:
    sys.exit("ERROR: version.json is missing " + ", ".join(missing))
if data["application"] != "AWS CI/CD PIP Demonstration":
    sys.exit("ERROR: unexpected application name in version.json")
if data["environment"] != "AWS EC2":
    sys.exit("ERROR: unexpected environment in version.json")
if data["deployedAt"] == "pending-build":
    sys.exit("ERROR: CodeBuild did not stamp deployedAt")
print("Validated {0} deployed at {1}".format(data["version"], data["deployedAt"]))
PY
then
  restore_previous
  exit 1
fi
