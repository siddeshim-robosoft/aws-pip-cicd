# Troubleshooting

Use the account and region where the resources were created: `ap-south-2`. Replace ids with the values from `infrastructure/verify-resources.sh` or `infrastructure/.state/resources.env`. Do not paste access keys into tickets or notes.

Retry a whole pipeline with:

```bash
aws codepipeline start-pipeline-execution \
  --region ap-south-2 \
  --name siddesha-pip-cicd-pipeline
```

Retry only the failed actions in a stage with:

```bash
aws codepipeline retry-stage-execution \
  --region ap-south-2 \
  --pipeline-name siddesha-pip-cicd-pipeline \
  --stage-name Build \
  --pipeline-execution-id EXECUTION_ID \
  --retry-mode FAILED_ACTIONS
```

`get-pipeline-state` shows the current stage status and the execution id.

## 1. Source stage failure

**Where:** CodePipeline, stage Source, action GitHubViaS3.

**Console:** CodePipeline, Pipelines, `siddesha-pip-cicd-pipeline`, the failed execution, Source details.

**CLI:**

```bash
aws codepipeline get-pipeline-state --region ap-south-2 --name siddesha-pip-cicd-pipeline
aws s3api head-object --region ap-south-2 --bucket BUCKET --key source/github-source.zip
```

**Cause:** The object is missing, the pipeline role cannot read it, or the bucket is in another region.

**Fix:** Confirm the GitHub Actions run uploaded the object and that `AWS_ARTIFACT_BUCKET` matches the pipeline bucket. Then retry the Source stage or push an empty commit to publish the zip again.

## 2. GitHub authorization failure

**Where:** GitHub Actions run, or a CodeConnections connection in another region.

**Console:** GitHub, Actions, the failed workflow. For a supported-region connection, Developer Tools, Settings, Connections. The status must be Available, not Pending.

**CLI:**

```bash
aws iam get-role --role-name github-oidc-role-permission-policy
```

In a supported region only:

```bash
aws codeconnections get-connection --connection-arn CONNECTION_ARN --query Connection.ConnectionStatus
```

**Cause in this project:** The Actions variables are missing, the OIDC subject does not match `repo:OWNER/REPO:ref:refs/heads/main`, or the workflow was pushed before the role existed.

**Cause if someone uses CodeConnections:** The connector was not installed, the repository was not granted, or the connection is still Pending. That product is not available in `ap-south-2`, so a Pending connection cannot be completed there.

**Fix:** Set `AWS_DEPLOY_ROLE_ARN` and `AWS_ARTIFACT_BUCKET` in the repository variables. Re-run the failed workflow after the role exists. Do not create a CodeConnections connection in Hyderabad.

## 3. CodeBuild failure

**Where:** CodePipeline stage Build, and CloudWatch log group `/aws/codebuild/siddesha-pip-cicd-build`.

**Console:** CodeBuild, Build projects, `siddesha-pip-cicd-build`, Build history, Phase details.

**CLI:**

```bash
aws codebuild batch-get-builds --region ap-south-2 --ids BUILD_ID
aws logs tail /aws/codebuild/siddesha-pip-cicd-build --region ap-south-2
```

**Cause:** `tests/test_app.sh` found a missing file or string, Python could not stamp the version, or the build role could not write logs.

**Fix:** Read the phase that failed. A test failure is fixed in Git and republished. A log permission failure is an IAM mismatch; compare the role with `iam/codebuild-policy.json`. Retry the Build stage after the fix.

A build failure does not start CodeDeploy, so the instance keeps the previous site.

## 4. Missing or incorrect build artifact

**Where:** CodeBuild phase `post_build`, or the CodeDeploy revision.

**Console:** The build's Artifacts section, then the S3 object for that execution. CodeDeploy, Applications, Revisions.

**CLI:**

```bash
aws codepipeline list-action-executions \
  --region ap-south-2 \
  --pipeline-name siddesha-pip-cicd-pipeline
```

Download the Build output artifact and confirm the zip root contains `appspec.yml`, `scripts/`, and `app/`. `discard-paths` is `no`, so those directories must remain.

**Fix:** If the zip root is flat or missing `appspec.yml`, the running `buildspec.yml` is not the one in this repository. Push the corrected file. CodeDeploy reports a missing appspec or a bad script path when the layout is wrong.

## 5. S3 access denied

**Where:** Source, Build, or the CodeDeploy agent download.

**Console:** The failed stage error text, IAM Access Analyzer or the role's policy, and the bucket's Block Public Access settings. Do not turn public access on.

**CLI:**

```bash
aws s3api get-bucket-location --bucket BUCKET
aws s3api get-public-access-block --bucket BUCKET
aws iam get-role-policy --role-name codepipeline-role-permission-policy --policy-name codepipeline-role-permission-policyPolicy
```

**Cause:** The rendered policy still has a placeholder, the bucket name differs from the policy, or the request is HTTP and the bucket policy denied it.

**Fix:** Rerun `create-resources.sh --apply` so the policies are rendered for the current account and bucket. Keep the client on HTTPS. Retry the failed stage.

## 6. CodeDeploy deployment failure

**Where:** CodePipeline stage Deploy, and CodeDeploy deployment details.

**Console:** CodeDeploy, Deployments, the deployment id, Events. Each lifecycle event shows Succeeded, Failed, or Skipped.

**CLI:**

```bash
aws deploy get-deployment --region ap-south-2 --deployment-id DEPLOYMENT_ID
aws deploy list-deployment-instances --region ap-south-2 --deployment-id DEPLOYMENT_ID
```

**Fix:** Open the failed lifecycle event. Hook output is on the instance, not in the CodePipeline page. After the script or appspec change is fixed and rebuilt, retry Deploy. If auto rollback is enabled and an older success exists, CodeDeploy starts that revision on `DEPLOYMENT_FAILURE`. Confirm the setting; do not assume a rollback happened unless a second deployment id is visible.

## 7. CodeDeploy agent not running

**Where:** The deployment stays pending, or CodeDeploy reports that no instances were found or the agent is offline.

**Console:** EC2, Instances, the instance status. Systems Manager, Fleet Manager or Session Manager. CodeDeploy, the deployment's instance list.

**CLI:**

```bash
aws ssm start-session --target INSTANCE_ID --region ap-south-2
```

On the instance:

```bash
systemctl status codedeploy-agent
systemctl status nginx
sudo tail -n 100 /var/log/siddesha-pip-user-data.log
sudo journalctl -u codedeploy-agent -n 100 --no-pager
```

Also look for `codedeploy-agent-deployments.log` under `/opt/codedeploy-agent/deployment-root/deployment-logs/` and the per-deployment `logs/scripts.log` under `/opt/codedeploy-agent/deployment-root/`.

**Cause:** User data has not finished, the instance has no outbound HTTPS path, or the instance profile was attached after launch and the agent has not been restarted.

**Fix:** Wait for user data, or rerun the installer from the user-data script. Restart the agent with `sudo systemctl restart codedeploy-agent`. Confirm the instance tags, then retry Deploy. The agent installer URL for this region is the `latestv2` object in `aws-codedeploy-ap-south-2`.

## 8. IAM permission errors

**Where:** The stage error says AccessDenied, or a role cannot be assumed.

**Console:** IAM, Roles, the role named in the error, Permissions and Trust relationships.

**CLI:**

```bash
aws iam get-role --role-name ROLE_NAME
aws iam get-role-policy --role-name ROLE_NAME --policy-name ROLE_NAME-policy
```

**Cause:** A service principal is wrong, the CodeBuild `aws:SourceArn` does not match the project, or an action that this project intentionally omitted is now required.

**Fix:** Compare the attached policy with the file in `iam/`. Add the single missing action if the deployment error names it. Do not replace the role with the administrator policy. For CodeDeploy, the managed `AWSCodeDeployRole` is broader than this project; use it only as a comparison, then add the one denied action if describe access is not enough.

The pipeline role does not include `codeconnections:UseConnection` because that service is not used in this region.

## 9. Nginx service failure

**Where:** `ApplicationStart` or `ValidateService`.

**Console:** CodeDeploy lifecycle event `ApplicationStart`. Then Session Manager.

**CLI on the instance:**

```bash
sudo nginx -t
sudo systemctl status nginx --no-pager
sudo journalctl -u nginx -n 50 --no-pager
```

**Cause:** The package is missing, the configuration test failed, or SELinux denied the web root. `AfterInstall` runs `restorecon` when it is available.

**Fix:** Install Nginx with `sudo dnf install -y nginx` if the hook did not, correct the configuration, and retry Deploy. The hook is idempotent.

## 10. HTTP validation failure

**Where:** `ValidateService`, or a browser that cannot reach the instance.

**Console:** CodeDeploy, the ValidateService event. EC2, Security, the security group.

**CLI:**

```bash
aws ec2 describe-security-groups --region ap-south-2 --group-ids SECURITY_GROUP_ID
```

On the instance:

```bash
curl -sS -D- http://127.0.0.1/version.json
grep pending-build /usr/share/nginx/html/index.html || true
```

From the approved network, not from an arbitrary network:

```bash
curl -fsS "http://PUBLIC_IP/version.json"
```

**Cause:** Nginx is down, the timestamp was not stamped, the security group does not include your current IP, or the browser is outside `HTTP_CIDR`. `curl` against the HTML will still show the pre-JavaScript title. The timestamp proof is `version.json` and the browser.

**Fix:** If the instance check fails, read the validation message. A failed validation also moves `/usr/share/nginx/html.previous` back to `/usr/share/nginx/html` when that directory exists, then restarts Nginx. If a hook fails before that publish step, Nginx is stopped and the previous files are still in `/usr/share/nginx/html`; start Nginx again with `sudo systemctl start nginx` or rerun the deployment. If the instance check succeeds and the workstation does not, update `HTTP_CIDR` to your current address and rerun the approved apply. Keep `ALLOW_PUBLIC_HTTP=no` for the evaluation.

## Recover a previous deployment

List successful deployments:

```bash
aws deploy list-deployments \
  --region ap-south-2 \
  --application-name siddesha-pip-cicd \
  --deployment-group-name siddesha-pip-cicd-ec2 \
  --include-only-statuses Succeeded
```

Inspect one deployment and redeploy its revision:

```bash
aws deploy get-deployment --region ap-south-2 --deployment-id DEPLOYMENT_ID
aws deploy create-deployment \
  --region ap-south-2 \
  --application-name siddesha-pip-cicd \
  --deployment-group-name siddesha-pip-cicd-ec2 \
  --s3-location bucket=BUCKET,key=OBJECT_KEY,bundleType=zip
```

Stop a bad in-progress deployment and ask CodeDeploy to roll back when a previous success exists:

```bash
aws deploy stop-deployment \
  --region ap-south-2 \
  --deployment-id DEPLOYMENT_ID \
  --auto-rollback-enabled
```

Rollback creates a new deployment id. Record that id in the test evidence. If `get-deployment-group` shows rollback disabled, the setup script was not applied, or a later update removed the setting. The script's request is not the same thing as a tested rollback.
