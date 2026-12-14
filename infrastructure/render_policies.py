#!/usr/bin/env python3
"""Copy iam/*.json and replace resource placeholders. Does not call AWS."""

import json
import os
import sys
from pathlib import Path

REQUIRED = (
    "AWS_ACCOUNT_ID",
    "AWS_REGION",
    "ARTIFACT_BUCKET",
    "PROJECT_PREFIX",
)


def main():
    if len(sys.argv) != 2:
        print("Usage: render_policies.py OUTPUT_DIR", file=sys.stderr)
        return 2
    missing = [name for name in REQUIRED if not os.environ.get(name)]
    if missing:
        print("ERROR: missing environment values: {0}".format(", ".join(missing)), file=sys.stderr)
        return 2
    account = os.environ["AWS_ACCOUNT_ID"]
    if not (account.isdigit() and len(account) == 12):
        print("ERROR: AWS_ACCOUNT_ID must be a 12-digit account id", file=sys.stderr)
        return 2
    bucket = os.environ["ARTIFACT_BUCKET"]
    if "/" in bucket or "*" in bucket or bucket.startswith("."):
        print("ERROR: ARTIFACT_BUCKET is not a single bucket name", file=sys.stderr)
        return 2

    root = Path(__file__).resolve().parents[1]
    destination = Path(sys.argv[1])
    destination.mkdir(parents=True, exist_ok=True)
    owner = os.environ.get("GITHUB_OWNER", "")
    repo = os.environ.get("GITHUB_REPO", "")
    branch = os.environ.get("GITHUB_BRANCH", "")
    for label, value in (("GITHUB_OWNER", owner), ("GITHUB_REPO", repo), ("GITHUB_BRANCH", branch)):
        if value and any(char in value for char in "*?"):
            print("ERROR: {0} must not contain a wildcard".format(label), file=sys.stderr)
            return 2
    replacements = {
        "__AWS_ACCOUNT_ID__": account,
        "__AWS_REGION__": os.environ["AWS_REGION"],
        "__ARTIFACT_BUCKET__": bucket,
        "__PROJECT_PREFIX__": os.environ["PROJECT_PREFIX"],
        "__GITHUB_OWNER__": owner,
        "__GITHUB_REPO__": repo,
        "__GITHUB_BRANCH__": branch,
    }
    for source in sorted((root / "iam").glob("*.json")):
        text = source.read_text(encoding="utf-8")
        if "__GITHUB_" in text and not (
            replacements["__GITHUB_OWNER__"]
            and replacements["__GITHUB_REPO__"]
            and replacements["__GITHUB_BRANCH__"]
        ):
            print("Skipped {0} until GITHUB_OWNER, GITHUB_REPO, and GITHUB_BRANCH are set".format(source.name))
            continue
        for key, value in replacements.items():
            if value:
                text = text.replace(key, value)
        if "__" in text:
            print("ERROR: unresolved placeholder in {0}".format(source.name), file=sys.stderr)
            return 1
        parsed = json.loads(text)
        for statement in parsed.get("Statement", []):
            actions = statement.get("Action", [])
            if isinstance(actions, str):
                actions = [actions]
            if "*" in actions:
                print("ERROR: {0} grants Action *".format(source.name), file=sys.stderr)
                return 1
        (destination / source.name).write_text(text, encoding="utf-8")
        print("Rendered {0}".format(source.name))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
