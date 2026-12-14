# Prerequisites

The pipeline, build, deployment, artifact bucket, and EC2 instance all stay in **ap-south-2**. No resources are created until you review `infrastructure/create-resources.sh --plan` and explicitly apply it.

## Tools on your workstation

- AWS CLI version 2
- Python 3
- Git
- A browser on a network you can express as a CIDR
- The Session Manager plugin only if you want a shell on the instance from the CLI. The Systems Manager console also works.

Run:

```bash
bash infrastructure/aws-cli-setup.sh
```

The script prints the account and identity. It does not write `~/.aws` and it does not create resources. If the configured region is not `ap-south-2`, the project scripts still export `AWS_DEFAULT_REGION=ap-south-2` for their own commands.

## Identity used to create resources

Use an IAM identity that can create only this project's resources. Do not sign in with the AWS managed administrator policy for the demonstration if a narrower identity is available. The setup script calls, in `ap-south-2` unless noted:

- STS `GetCallerIdentity`. The caller must be account `312892679288`.
- Read the existing artifact bucket. The script does not create the bucket and does not change versioning, encryption, public access, ownership, the bucket policy, tags, or EventBridge notifications.
- IAM read calls for the six existing roles, their policies, the EC2 instance profile, and the GitHub OIDC provider. The script does not call `CreateRole`, `PutRolePolicy`, `UpdateAssumeRolePolicy`, `AttachRolePolicy`, `CreateInstanceProfile`, or `CreateOpenIDConnectProvider`.
- CodeBuild project create and update
- CodeDeploy application, deployment group, and tag operations
- CodePipeline create and update
- EventBridge rule and target operations
- EC2 describe, security group, and `RunInstances` only when `CREATE_EC2=yes`
- SSM `GetParameter` for the Amazon Linux 2023 AMI when EC2 is created
- SSM `DescribeInstanceInformation`, `SendCommand`, and `GetCommandInvocation` when EC2 is created, so the script can wait for user data before it creates the pipeline

## Account prerequisites

- A default VPC in `ap-south-2` with a subnet that maps public IPv4 addresses on launch. The script does not create a VPC, subnet, or NAT gateway.
- Permission to launch one `t3.micro` Amazon Linux 2023 instance.
- A GitHub repository you can push to, and permission to add Actions variables.

## Why GitHub does not use CodeConnections here

AWS CodeConnections, and the CodePipeline `CodeStarSourceConnection` action, are not available in Asia Pacific (Hyderabad). AWS stated that in the 29 March 2024 rename announcement and on the CodePipeline integrations page. The setup script rejects `CONNECTION_ARN` and `CREATE_CONNECTION=yes` so it does not call an unsupported regional API.

In a region where connections exist, authorization is a manual console step:

1. Open Developer Tools, Settings, Connections, in that region.
2. Create a GitHub connection.
3. Install or update the AWS Connector for GitHub and grant it the repository.
4. Wait until the connection status is **Available**. A connection created only by the CLI stays **Pending** until this step.
5. Give the pipeline role `codeconnections:UseConnection` and `codestar-connections:UseConnection` on that connection ARN.

This project does not do those steps. A push to `main` is published by GitHub Actions instead. That flow is in [README.md](../README.md).

## Configuration file

```bash
cp infrastructure/config.env.example infrastructure/config.env
```

Set `GITHUB_OWNER`, `GITHUB_REPO`, and `HTTP_CIDR`. Do not put access keys in that file. `infrastructure/config.env` is gitignored.

`HTTP_CIDR` should be the network you will use to open the site, for example `203.0.113.10/32`. The script rejects `0.0.0.0/0` unless `ALLOW_PUBLIC_HTTP=yes`. Leave that set to `no` for the evaluation.

Set `CREATE_EC2=yes` only when you want the script to launch the instance. Set `CONFIRM_CREATE=yes` only when you want `--apply` to make changes.
