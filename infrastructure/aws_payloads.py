#!/usr/bin/env python3
"""Build CodeBuild and CodePipeline API payloads. This file does not call AWS."""

import json
import os
import sys


def require(name):
    value = os.environ.get(name, "")
    if not value:
        raise SystemExit("ERROR: {0} is required to build the payload".format(name))
    return value


def tags():
    prefix = require("PROJECT_PREFIX")
    return [
        {"key": require("TAG_KEY"), "value": require("TAG_VALUE")},
        {"key": "Name", "value": prefix},
    ]


def codebuild_project(include_tags):
    prefix = require("PROJECT_PREFIX")
    payload = {
        "name": prefix + "-build",
        "description": "Build and test the PIP EC2 web application",
        "source": {
            "type": "CODEPIPELINE",
            "buildspec": "buildspec.yml",
        },
        "artifacts": {"type": "CODEPIPELINE"},
        "environment": {
            "type": "LINUX_CONTAINER",
            "image": "aws/codebuild/amazonlinux-x86_64-standard:5.0",
            "computeType": "BUILD_GENERAL1_SMALL",
            "privilegedMode": False,
            "imagePullCredentialsType": "CODEBUILD",
        },
        "serviceRole": require("CODEBUILD_ROLE_ARN"),
        "timeoutInMinutes": 15,
        "queuedTimeoutInMinutes": 15,
    }
    if include_tags:
        named = tags()
        named[1]["value"] = prefix + "-build"
        payload["tags"] = named
    return payload


def pipeline_document():
    prefix = require("PROJECT_PREFIX")
    pipeline = {
        "name": prefix + "-pipeline",
        "roleArn": require("CODEPIPELINE_ROLE_ARN"),
        "artifactStore": {
            "type": "S3",
            "location": require("ARTIFACT_BUCKET"),
        },
        "executionMode": "QUEUED",
        "stages": [
            {
                "name": "Source",
                "actions": [
                    {
                        "name": "GitHubViaS3",
                        "actionTypeId": {
                            "category": "Source",
                            "owner": "AWS",
                            "provider": "S3",
                            "version": "1",
                        },
                        "configuration": {
                            "S3Bucket": require("ARTIFACT_BUCKET"),
                            "S3ObjectKey": "source/github-source.zip",
                            "PollForSourceChanges": "false",
                        },
                        "outputArtifacts": [{"name": "SourceOutput"}],
                        "runOrder": 1,
                    }
                ],
            },
            {
                "name": "Build",
                "actions": [
                    {
                        "name": "BuildAndTest",
                        "actionTypeId": {
                            "category": "Build",
                            "owner": "AWS",
                            "provider": "CodeBuild",
                            "version": "1",
                        },
                        "configuration": {"ProjectName": prefix + "-build"},
                        "inputArtifacts": [{"name": "SourceOutput"}],
                        "outputArtifacts": [{"name": "BuildOutput"}],
                        "runOrder": 1,
                    }
                ],
            },
            {
                "name": "Deploy",
                "actions": [
                    {
                        "name": "DeployToEC2",
                        "actionTypeId": {
                            "category": "Deploy",
                            "owner": "AWS",
                            "provider": "CodeDeploy",
                            "version": "1",
                        },
                        "configuration": {
                            "ApplicationName": prefix,
                            "DeploymentGroupName": prefix + "-ec2",
                        },
                        "inputArtifacts": [{"name": "BuildOutput"}],
                        "runOrder": 1,
                    }
                ],
            },
        ],
    }
    named = tags()
    named[1]["value"] = prefix + "-pipeline"
    return {
        "pipeline": pipeline,
        "tags": named,
    }


def main():
    if len(sys.argv) != 2:
        raise SystemExit("Usage: aws_payloads.py codebuild-create|codebuild-update|pipeline-create|pipeline-update")
    mode = sys.argv[1]
    if mode == "codebuild-create":
        json.dump(codebuild_project(True), sys.stdout, indent=2)
    elif mode == "codebuild-update":
        json.dump(codebuild_project(False), sys.stdout, indent=2)
    elif mode == "pipeline-create":
        json.dump(pipeline_document(), sys.stdout, indent=2)
    elif mode == "pipeline-update":
        current = json.load(sys.stdin)
        desired = pipeline_document()["pipeline"]
        desired["version"] = current["pipeline"]["version"]
        json.dump({"pipeline": desired}, sys.stdout, indent=2)
    else:
        raise SystemExit("ERROR: unknown payload mode {0}".format(mode))
    sys.stdout.write("\n")


if __name__ == "__main__":
    main()
