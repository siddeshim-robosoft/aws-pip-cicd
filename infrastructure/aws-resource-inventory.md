# Resource inventory

Region: `ap-south-2`.

Mandatory tag: `PIPProject=siddesha-pip-evaluation`.

Names below are the defaults for prefix `siddesha-pip-cicd` in account `312892679288`. The six IAM roles already exist and are reused. Do not rename them. Fill the remaining **Actual ID** cells after apply. Do not invent resource IDs.

| Resource | Name | Actual ID |
| --- | --- | --- |
| S3 artifact bucket | `siddesha-pip-cicd-artifacts-312892679288` | Reused. This caller could not read its configuration. |
| CodePipeline | `siddesha-pip-cicd-pipeline` | |
| CodeBuild project | `siddesha-pip-cicd-build` | |
| CodeDeploy application | `siddesha-pip-cicd` | |
| Deployment group | `siddesha-pip-cicd-ec2` | |
| EventBridge rule | `siddesha-pip-cicd-source` | |
| CodePipeline role | `codepipeline-role-permission-policy` | `arn:aws:iam::312892679288:role/codepipeline-role-permission-policy` |
| CodeBuild role | `codebuild-role-permission-policy` | `arn:aws:iam::312892679288:role/codebuild-role-permission-policy` |
| CodeDeploy role | `codedeploy-role-permission-policy` | `arn:aws:iam::312892679288:role/codedeploy-role-permission-policy` |
| EC2 role | `ec2-role-permission-policy` | `arn:aws:iam::312892679288:role/ec2-role-permission-policy` |
| EC2 instance profile | Profile that contains `ec2-role-permission-policy` | Missing |
| EventBridge role | `events-role-permission-policy` | `arn:aws:iam::312892679288:role/events-role-permission-policy` |
| GitHub Actions role | `github-oidc-role-permission-policy` | `arn:aws:iam::312892679288:role/github-oidc-role-permission-policy` |
| GitHub OIDC provider | `token.actions.githubusercontent.com` | Missing. Cleanup does not create or delete it. |
| Security group | `siddesha-pip-cicd-web` | |
| EC2 instance | Name `siddesha-pip-cicd-web` and `PIPProject=siddesha-pip-evaluation` | |
| Source object | `s3://<bucket>/source/github-source.zip` | Created by GitHub Actions, not by the setup script |
| CloudWatch log group | `/aws/codebuild/siddesha-pip-cicd-build` | Created on the first build |

## Deployment target

CodeDeploy selects the instance with this tag filter:

- Key: `PIPProject`
- Value: `siddesha-pip-evaluation`
- Type: `KEY_AND_VALUE`

## Not created

- No ECS or EKS resources
- No CodeConnections connection
- No SSH key pair and no inbound port 22
- No public S3 bucket policy
- No second EC2 instance when one tagged instance already exists
