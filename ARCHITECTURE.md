# Architecture

## Diagram

```mermaid
flowchart TD
  subgraph github [GitHub]
    commit[Commit on main]
    action[Actions workflow]
  end
  subgraph aws [AWS ap-south-2]
    source[S3 source/github-source.zip]
    rule[EventBridge rule]
    pipeline[CodePipeline]
    build[CodeBuild]
    artifacts[S3 artifact versions]
    deploy[CodeDeploy]
    ec2[EC2 Amazon Linux 2023]
  end
  commit --> action
  action -->|OIDC role| source
  source --> rule
  rule -->|StartPipelineExecution| pipeline
  pipeline --> build
  build --> artifacts
  artifacts --> deploy
  deploy --> ec2
  ec2 --> nginx[Nginx on port 80]
```

## Workflow

1. A push to `main` starts `.github/workflows/publish-source.yml`.
2. GitHub Actions assumes `github-oidc-role-permission-policy` with an OIDC token. The role can upload one object: `source/github-source.zip`.
3. S3 sends an Object Created event to EventBridge. The rule `siddesha-pip-cicd-source` matches that bucket and key.
4. EventBridge assumes `events-role-permission-policy` and starts `siddesha-pip-cicd-pipeline`. `PollForSourceChanges` is `false`, so the pipeline does not poll.
5. The Source stage reads the zip. CodePipeline stores the stage output in the versioned artifact bucket.
6. CodeBuild, on Amazon Linux 2023 image `aws/codebuild/amazonlinux-x86_64-standard:5.0`, runs `tests/test_app.sh`, stamps `app/version.json` and the homepage, and emits a revision whose root contains `appspec.yml`, `scripts/`, and `app/`.
7. CodeDeploy registers that revision and runs an in-place deployment to the instance tagged `PIPProject=siddesha-pip-evaluation`, using `CodeDeployDefault.OneAtATime`.
8. `ValidateService` requests `http://127.0.0.1/` and `http://127.0.0.1/version.json` on the instance. A failed hook fails the deployment.

The pipeline `executionMode` is `QUEUED`. A second push waits until the current execution finishes, so two deployments do not update the same instance at once. `PollForSourceChanges` is `false`. The EventBridge pattern is the native S3 `Object Created` notification for `source/github-source.zip`. That pattern uses the bucket's EventBridge notification and does not require a CloudTrail trail or S3 data events. The key filter is deliberate: a bucket-wide pattern would also see CodePipeline write its own artifacts and start another execution.

CodePipeline stores its own artifacts under the `siddesha-pip-cicd-pipeline/` prefix. The pipeline and CodeBuild roles can write only that prefix. The EC2 role can read only that prefix. The GitHub role can write only `source/github-source.zip`.

The CodeDeploy trust principal is `codedeploy.ap-south-2.amazonaws.com`. The CodeDeploy service-role documentation uses `codedeploy.amazonaws.com` when the role may be used in every region, and lists `codedeploy.ap-south-2.amazonaws.com` as the principal that limits the role to Hyderabad. This project uses the Hyderabad principal.

CodeConnections is not part of this flow. AWS documents that CodeConnections and `CodeStarSourceConnection` are unavailable in `ap-south-2`. In a supported region, the Source stage would be a `CodeStarSourceConnection` action, and a person would still authorize the GitHub connector in the console.

## Artifact flow

| Object | Written by | Read by |
| --- | --- | --- |
| `source/github-source.zip` | GitHub Actions | CodePipeline source action |
| Pipeline artifact keys under the bucket | CodePipeline and CodeBuild | CodePipeline, CodeBuild, and the CodeDeploy agent |
| `/opt/siddesha-pip/incoming/` | CodeDeploy file copy | `scripts/set_permissions.sh` |
| `/usr/share/nginx/html/` | Published only after the incoming tree is complete | Nginx |

The bucket blocks public access, enforces bucket-owner ownership, enables versioning, and defaults to AES256 encryption. A bucket policy denies requests that are not sent over TLS. The bucket is created in `ap-south-2`. Credentials are not written into the archive. `git archive` excludes `.git` and does not include `infrastructure/config.env`, which is gitignored.

`file_exists_behavior` is `OVERWRITE` for the staging directory. `BeforeInstall` deletes `/opt/siddesha-pip/incoming` and leaves `/usr/share/nginx/html` in place. The live directory changes only in `AfterInstall`, after all four staged files exist.

## Deployment lifecycle

| Event | Script | Behavior |
| --- | --- | --- |
| ApplicationStop | `scripts/stop_server.sh` | Stops Nginx when it is installed. CodeDeploy skips this hook on the first deployment to an instance. |
| DownloadBundle | CodeDeploy agent | Downloads the revision from S3 with the instance role. |
| BeforeInstall | `scripts/install_dependencies.sh` | Installs Nginx, curl, and Python 3 if needed. Clears only `/opt/siddesha-pip/incoming`. |
| Install | `appspec.yml` | Copies the four application files into the staging directory. |
| AfterInstall | `scripts/set_permissions.sh` | Refuses to continue if any staged file is missing. Moves the current web root aside, then moves the complete new tree into `/usr/share/nginx/html`. |
| ApplicationStart | `scripts/start_server.sh` | Runs `nginx -t`, then restarts and checks Nginx. |
| ValidateService | `scripts/validate_service.sh` | Requires HTTP 200, the application name, a stamped timestamp, and a readable `version.json`. On failure, moves the previous web root back into place. |

Every hook uses `set -euo pipefail` and exits non-zero on a failed check. Scripts are marked executable during the CodeBuild `pre_build` phase so the revision keeps that mode even if Git records them differently.

## IAM relationships

The six roles already exist in account `312892679288`. The setup script reuses them and does not create roles or change their trust or permission policies. The JSON files in `iam/` are the baseline used to report missing permissions.

| Role | Principal | Permissions |
| --- | --- | --- |
| `codepipeline-role-permission-policy` | `codepipeline.amazonaws.com` | Artifact bucket metadata and objects; `codebuild:StartBuild` and `BatchGetBuilds` on this project; CodeDeploy deployment actions on this application and deployment group; `GetDeploymentConfig` for `CodeDeployDefault.OneAtATime`; `ListDeploymentConfigs` on `*` |
| `codebuild-role-permission-policy` | `codebuild.amazonaws.com`, restricted with `aws:SourceAccount` and `aws:SourceArn` to this project | Create and write the project's CloudWatch log group; get and put objects in the artifact bucket |
| `codedeploy-role-permission-policy` | `codedeploy.ap-south-2.amazonaws.com` | `ec2:DescribeInstances`, `ec2:DescribeInstanceStatus`, two Auto Scaling describe actions, and `tag:GetResources` |
| `ec2-role-permission-policy` | `ec2.amazonaws.com` | Read and list the artifact bucket; read the regional agent bucket `aws-codedeploy-ap-south-2`. Session Manager also needs the managed policy `AmazonSSMManagedInstanceCore` |
| `events-role-permission-policy` | `events.amazonaws.com`, limited to this account and rule `siddesha-pip-cicd-source` | `codepipeline:StartPipelineExecution` on this pipeline |
| `github-oidc-role-permission-policy` | GitHub OIDC provider, subject limited to `repo:siddeshim-robosoft/aws-pip-cicd:ref:refs/heads/main` | `s3:PutObject` on `source/github-source.zip` only |

The CodeDeploy managed policy `AWSCodeDeployRole` also allows terminating instances, changing Auto Scaling groups, registering load-balancer targets, publishing to SNS, and writing CloudWatch alarms. Those actions are omitted because this deployment group has one tagged instance, no Auto Scaling group, no load balancer, and no alarm. The two Auto Scaling describe calls remain because CodeDeploy checks whether a matched instance belongs to an Auto Scaling group. Describe and tag-read actions do not accept a resource ARN, so those statements use `*`.

`codedeploy:ListDeploymentConfigs` is also on `*` because the CodePipeline action reference lists that action without a resource-level ARN.

The CodeBuild trust policy uses `aws:SourceArn` so another project in the account cannot assume the role. The condition is evaluated when the role is assumed. The administrator role already contains that condition for `siddesha-pip-cicd-build`.

The instance profile does not grant permission to write artifacts or to call CodePipeline. The agent downloads the revision that CodeDeploy identifies. Access to `aws-codedeploy-ap-south-2` is the regional resource-kit bucket named in the CodeDeploy documentation for Hyderabad. User data installs the agent from the public `latestv2` installer in that bucket.

Session Manager uses the AWS managed policy `AmazonSSMManagedInstanceCore` on the existing EC2 role. The setup script reports when that policy or the instance profile is missing. It does not attach the policy or create the profile.

These statements were checked against the AWS documentation retrieved on 11 December 2026:

- CodePipeline service role and the `CodeStarSourceConnection`, CodeBuild, and CodeDeploy action references
- CodeBuild service role guidance, including the `codebuild.amazonaws.com` principal
- CodeDeploy service role guidance, including the regional principal `codedeploy.ap-south-2.amazonaws.com` and the contents of `AWSCodeDeployRole`
- The EC2 instance profile guidance and `AmazonEC2RoleforAWSCodeDeploy`
- The CodeDeploy agent install page and the resource-kit bucket `aws-codedeploy-ap-south-2`
- The CodeBuild image page for `aws/codebuild/amazonlinux-x86_64-standard:5.0`
- The CodeConnections regional availability notice for Hyderabad

Re-check those pages before the evaluation if AWS has changed a required action.

## Network

The instance is launched in the default VPC, in a subnet that assigns a public IPv4 address, without an SSH key. The security group allows TCP 80 only from `HTTP_CIDR`. It does not allow port 22. Outbound access is the VPC default, which the instance needs for Amazon Linux repositories, the CodeDeploy installer, S3, and the public Systems Manager endpoints. IMDSv2 is required.

The public address is how the approved network reaches Nginx and how the instance reaches AWS APIs without VPC endpoints. It is not an invitation to open SSH.

## Automatic rollback

`create-resources.sh` sets the deployment group auto-rollback configuration to `enabled=true` and event `DEPLOYMENT_FAILURE`. CodeDeploy then starts a new deployment of the last successful revision. This repository contains that request. It does not contain evidence that a rollback has run in the account. The first failure cannot roll back, because there is no successful revision yet.

Manual recovery is `aws deploy stop-deployment --auto-rollback-enabled`, or a new deployment that names an older S3 revision. Both are in [TROUBLESHOOTING.md](TROUBLESHOOTING.md).
