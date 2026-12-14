#!/usr/bin/env python3
"""Compare a required IAM policy with a live role policy. Does not call AWS."""

import json
import sys


def as_list(value):
    if value is None:
        return []
    if isinstance(value, str):
        return [value]
    return list(value)


def action_covers(granted, needed):
    if granted in (needed, "*"):
        return True
    if granted.endswith(":*") and needed.startswith(granted[:-1]):
        return True
    return False


def resource_covers(granted, needed):
    if granted in (needed, "*"):
        return True
    if granted.endswith("*") and needed.startswith(granted[:-1]):
        return True
    return False


def statement_covers(statement, action, resource):
    if statement.get("Effect") != "Allow":
        return False
    if not any(action_covers(item, action) for item in as_list(statement.get("Action"))):
        return False
    granted = as_list(statement.get("Resource")) or ["*"]
    return any(resource_covers(item, resource) for item in granted)


def missing_permissions(expected, actual):
    gaps = []
    for statement in expected.get("Statement", []):
        if statement.get("Effect") != "Allow":
            continue
        for action in as_list(statement.get("Action")):
            for resource in as_list(statement.get("Resource")) or ["*"]:
                covered = any(
                    statement_covers(candidate, action, resource)
                    for candidate in actual.get("Statement", [])
                )
                if not covered:
                    gaps.append((action, resource))
    return gaps


def principal_values(statement):
    principal = statement.get("Principal", {})
    values = []
    if isinstance(principal, str):
        return [principal]
    for key in ("Service", "Federated", "AWS"):
        values.extend(as_list(principal.get(key)))
    return values


def trust_gaps(expected, actual):
    gaps = []
    for needed in expected.get("Statement", []):
        if needed.get("Effect") != "Allow":
            continue
        needed_actions = set(as_list(needed.get("Action")))
        needed_principals = set(principal_values(needed))
        needed_pairs = []
        for key, value in needed.get("Condition", {}).get("StringEquals", {}).items():
            for item in as_list(value):
                needed_pairs.append((key, item))
        matched = False
        for candidate in actual.get("Statement", []):
            if candidate.get("Effect") != "Allow":
                continue
            if not needed_actions.issubset(set(as_list(candidate.get("Action")))):
                continue
            if not needed_principals.issubset(set(principal_values(candidate))):
                continue
            actual_pairs = []
            for key, value in candidate.get("Condition", {}).get("StringEquals", {}).items():
                for item in as_list(value):
                    actual_pairs.append((key, item))
            if all(pair in actual_pairs for pair in needed_pairs):
                matched = True
                break
        if not matched:
            gaps.append(
                "missing trust for {0} {1}".format(
                    ",".join(sorted(needed_principals)),
                    ",".join(sorted(needed_actions)),
                )
            )
    return gaps


def load(path):
    with open(path, encoding="utf-8") as handle:
        return json.load(handle)


def main():
    if len(sys.argv) != 5:
        print(
            "Usage: check_role_permissions.py EXPECTED_POLICY LIVE_POLICY EXPECTED_TRUST LIVE_TRUST",
            file=sys.stderr,
        )
        return 2
    expected, actual, expected_trust, live_trust = (load(path) for path in sys.argv[1:])
    gaps = missing_permissions(expected, actual)
    trust = trust_gaps(expected_trust, live_trust)
    for action, resource in gaps:
        print("MISSING {0} {1}".format(action, resource))
    for item in trust:
        print("MISSING {0}".format(item))
    if gaps or trust:
        return 1
    print("OK")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
