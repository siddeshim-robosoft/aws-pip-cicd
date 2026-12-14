#!/usr/bin/env python3
"""Classify read-only S3 responses. This file does not call AWS."""

import json
import sys


def classify_error(stderr):
    lowered = stderr.lower()
    if "accessdenied" in lowered or "(403)" in lowered or "forbidden" in lowered:
        return "ACCESS DENIED"
    if (
        "nosuchpublicaccessblockconfiguration" in lowered
        or "serversideencryptionconfigurationnotfounderror" in lowered
    ):
        return "NOT CONFIGURED"
    if "nosuchbucket" in lowered or "(404)" in lowered:
        return "MISSING"
    return "ERROR"


def versioning_label(text):
    value = text.strip()
    if value in ("", "None", "null"):
        return "NOT CONFIGURED"
    if value == "Enabled":
        return "ENABLED"
    if value == "Suspended":
        return "SUSPENDED"
    return value


def encryption_label(text):
    value = text.strip()
    if value in ("", "None", "null"):
        return "NOT CONFIGURED"
    return value


def public_access_label(document):
    configuration = document.get("PublicAccessBlockConfiguration") or {}
    flags = (
        "BlockPublicAcls",
        "IgnorePublicAcls",
        "BlockPublicPolicy",
        "RestrictPublicBuckets",
    )
    if all(configuration.get(flag) is True for flag in flags):
        return "ENABLED"
    if any(flag in configuration for flag in flags):
        return "PARTIAL"
    return "NOT CONFIGURED"


def eventbridge_label(document):
    if "EventBridgeConfiguration" in document:
        return "ENABLED"
    return "NOT CONFIGURED"


def main():
    if len(sys.argv) != 2:
        print("Usage: s3_read_status.py classify|versioning|encryption|public-access|eventbridge", file=sys.stderr)
        return 2
    mode = sys.argv[1]
    raw = sys.stdin.read()
    if mode == "classify":
        print(classify_error(raw))
    elif mode == "versioning":
        print(versioning_label(raw))
    elif mode == "encryption":
        print(encryption_label(raw))
    elif mode == "public-access":
        print(public_access_label(json.loads(raw)))
    elif mode == "eventbridge":
        print(eventbridge_label(json.loads(raw)))
    else:
        print("Unknown mode {0}".format(mode), file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
