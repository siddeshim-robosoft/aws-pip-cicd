<<<<<<< HEAD
# AWS CI/CD PIP Demonstration

End-to-end delivery of a static web application from GitHub to one Amazon EC2 instance in **ap-south-2 (Hyderabad)**.

GitHub Actions publishes a source zip. EventBridge starts AWS CodePipeline. CodeBuild tests the application and writes a deployment revision to Amazon S3. AWS CodeDeploy copies that revision onto Amazon Linux 2023 and Nginx serves it.

The six administrator IAM roles already exist in account `312892679288`. `infrastructure/create-resources.sh --apply` has not been run. The script reuses those roles and does not change them.

## Architecture

```mermaid
flowchart TD
  push[Push to main] --> actions[GitHub Actions]
  actions --> sourceZip[S3 source zip]
  sourceZip --> events[EventBridge]
  events --> pipeline[CodePipeline]
  pipeline --> build[CodeBuild]
  build --> revision[S3 revision]
  revision --> deploy[CodeDeploy]
  deploy --> ec2[EC2 Nginx]
  ec2 --> validate[HTTP validation]
```

The detailed flow, IAM relationships, and lifecycle are in [ARCHITECTURE.md](ARCHITECTURE.md).

## AWS services

- GitHub and GitHub Actions, using OpenID Connect. No stored access keys.
- Amazon S3 for the private source object and the pipeline artifacts
- Amazon EventBridge
- AWS CodePipeline
- AWS CodeBuild on the Amazon Linux 2023 image `aws/codebuild/amazonlinux-x86_64-standard:5.0`
- AWS CodeDeploy, in-place, to one EC2 instance
- Amazon EC2, Amazon Linux 2023, Nginx
- AWS Systems Manager Session Manager
- IAM and CloudWatch Logs

CodeConnections is the normal CodePipeline GitHub integration, and it is **not available in ap-south-2**. The authorization steps for a supported region are documented below so the manual console action is explicit. This pipeline does not call that API.

## Prerequisites

See [infrastructure/setup-prerequisites.md](infrastructure/setup-prerequisites.md).

```bash
bash infrastructure/aws-cli-setup.sh
bash tests/validate_project.sh
```

## Resource names

The prefix `siddesha-pip-cicd` and the tag `PIPProject=siddesha-pip-evaluation` are the defaults. The inventory, including blank ID fields to fill after creation, is [infrastructure/aws-resource-inventory.md](infrastructure/aws-resource-inventory.md).

## Setup

1. Create a GitHub repository and note the owner and repository name.
2. Copy the configuration file and edit it:

```bash
cp infrastructure/config.env.example infrastructure/config.env
```

Set `GITHUB_OWNER`, `GITHUB_REPO`, and `HTTP_CIDR`. Set `CREATE_EC2=yes` when you are ready to launch the instance. Do not put credentials in the file.

3. Review the plan. It reads the six existing roles and prints missing prerequisites. It does not create or change AWS resources:

```bash
bash infrastructure/create-resources.sh --plan
```

4. After the missing prerequisites are in place and you approve the remaining resources, apply them:

```bash
CONFIRM_CREATE=yes bash infrastructure/create-resources.sh --apply
```

`--apply` refuses to run while the GitHub OIDC provider, the EC2 instance profile, or `AmazonSSMManagedInstanceCore` is missing. It does not create IAM roles and does not change the artifact bucket. It creates or updates CodeBuild, CodeDeploy, the pipeline, and the EventBridge rule, and it launches EC2 only when `CREATE_EC2=yes`. The first EC2 launch waits for status checks and can take several minutes.

5. In the GitHub repository, open Settings, Secrets and variables, Actions, Variables, and add:

- `AWS_DEPLOY_ROLE_ARN` = the role ARN printed by the script
- `AWS_ARTIFACT_BUCKET` = the bucket name printed by the script

These are variables, not secrets. The workflow assumes the role with GitHub's OIDC token.

6. Push `main`. The workflow in `.github/workflows/publish-source.yml` uploads `source/github-source.zip`. EventBridge starts the pipeline. Polling is disabled.

7. Check progress:

```bash
bash infrastructure/verify-resources.sh
aws codepipeline get-pipeline-state --name siddesha-pip-cicd-pipeline --region ap-south-2
```

## Authorize a GitHub connection in a supported region

Do not perform this in `ap-south-2`. The service is absent there, and the setup script stops if `CONNECTION_ARN` is set.

In a supported region the manual steps are:

1. Open the Developer Tools console, then Settings, then Connections.
2. Create a connection and choose GitHub.
3. Sign in to GitHub and install or update the AWS Connector app.
4. Grant the connector access to this repository. Organization repositories need an organization owner.
5. Return to AWS and confirm the connection status is **Available**. CLI creation alone leaves it **Pending**, and CodePipeline will not run until the console authorization is finished.
6. Use provider `CodeStarSourceConnection` with that connection ARN. The pipeline role needs both `codeconnections:UseConnection` and `codestar-connections:UseConnection`.

## Deployment

CodeDeploy uses `CodeDeployDefault.OneAtATime` and an in-place deployment without a load balancer. The instance must be tagged `PIPProject=siddesha-pip-evaluation`.

The revision contains `appspec.yml` at its root, plus `app/` and `scripts/`. CodeDeploy copies the site into `/opt/siddesha-pip/incoming`. The publish script moves that complete tree into `/usr/share/nginx/html` only after all four files are present. `ValidateService` puts the previous tree back if the HTTP check fails. The pipeline execution mode is `QUEUED`.

When `CREATE_EC2=yes`, the setup script waits until Systems Manager can run a command that sees `/var/lib/siddesha-pip/user-data-complete`, active Nginx, and an active CodeDeploy agent. It creates the pipeline after that check. A push can still happen later; do not push before the script reports that the agent is active.

The setup script asks CodeDeploy to roll back automatically when a deployment fails. That setting is not active until `--apply` succeeds, and a rollback has not been executed in an AWS account from this workspace. Confirm it after apply:

```bash
aws deploy get-deployment-group \
  --region ap-south-2 \
  --application-name siddesha-pip-cicd \
  --deployment-group-name siddesha-pip-cicd-ec2 \
  --query 'deploymentGroupInfo.autoRollbackConfiguration'
```

There is no previous good revision on the first deployment, so a first-deployment failure has nothing to roll back to. Retry the stage after fixing the cause.

Before the first push, confirm the CodeDeploy agent is running. Status checks can pass while user data is still installing it. Use Session Manager:

```bash
aws ssm start-session --target INSTANCE_ID --region ap-south-2
sudo systemctl status codedeploy-agent
sudo systemctl status nginx
```

SSH is not opened.

## Application

The homepage shows the application name, deployment status, version, deployment timestamp, environment, and source revision. CodeBuild replaces `pending-build` with the UTC build time. Open the public IP from the approved CIDR only:

```bash
curl -fsS "http://PUBLIC_IP/version.json"
```

A browser check from that same network should show status **Running** and the stamped timestamp. `curl` does not execute JavaScript; use `version.json` for the timestamp.

## Testing

Follow [TESTING.md](TESTING.md). Local validation is:

```bash
bash tests/validate_project.sh
```

AWS execution results are not filled in. They stay blank until you run the pipeline in the account.

## Troubleshooting and cleanup

- Investigation and recovery: [TROUBLESHOOTING.md](TROUBLESHOOTING.md)
- Cleanup impact and commands: the Cleanup section below and `infrastructure/cleanup.sh`

## IAM summary

Policies in `iam/` are the permission baseline. The setup script compares them with the administrator roles and prints any missing action. It does not attach those files.

- CodePipeline can read and write only the artifact bucket, start this CodeBuild project, and deploy this CodeDeploy application.
- CodeBuild can write its own log group and read and write the artifact bucket.
- CodeDeploy can describe EC2 instances and Auto Scaling groups and read tags. It cannot terminate instances.
- The instance role can read this bucket and the `aws-codedeploy-ap-south-2` agent bucket. Session Manager uses the AWS managed policy `AmazonSSMManagedInstanceCore`.
- GitHub Actions can `s3:PutObject` only on `source/github-source.zip`, and only from `repo:OWNER/REPO:ref:refs/heads/BRANCH`.
- EventBridge can call `codepipeline:StartPipelineExecution` on this pipeline.

`codedeploy:ListDeploymentConfigs` and the EC2 describe actions are on resource `*` because those APIs do not support a resource ARN. No policy grants `Action: "*"`.

## Ongoing cost

Confirm current prices before the evaluation. The resources that can generate a charge are:

- One `t3.micro` instance, an 8 GiB encrypted `gp3` volume, and a public IPv4 address
- CodePipeline, while the pipeline exists
- CodeBuild minutes for `BUILD_GENERAL1_SMALL`
- S3 storage for artifacts and the source zip
- CloudWatch Logs for the build

CodeDeploy on EC2 has no separate service charge in the usual price list. Confirm that on the CodeDeploy pricing page. No NAT gateway is created. Terminate the instance and delete the pipeline when the evaluation is over.

## Cleanup

Review the impact first:

```bash
bash infrastructure/cleanup.sh --plan
```

The plan does not delete anything. It describes termination of the tagged instance, deletion of the named pipeline resources, and retention of the artifact bucket.

After you approve that impact:

```bash
CONFIRM_DESTROY=delete-siddesha-pip-cicd bash infrastructure/cleanup.sh --apply
```

To also delete the bucket, first download any evidence you need, then add `DELETE_ARTIFACTS=yes`. The account-wide GitHub OIDC provider is not deleted, because other projects may use it. The project-specific GitHub role is deleted.

The cleanup script refuses a bucket name that does not start with the project prefix, refuses more than one matching instance, and refuses a role that still has an unexpected managed policy.
=======
# aws-pip-cicd
>>>>>>> origin/main
