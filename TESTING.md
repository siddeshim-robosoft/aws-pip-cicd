# Testing

Local checks can be run before any AWS resource exists. AWS rows stay **Not run** until you execute them in the account. Do not copy a sample id into the actual-result column.

## Local validation

```bash
bash tests/validate_project.sh
```

Expected: shell syntax, IAM JSON, application content, version stamping on a temporary copy, rendered policies, and a pipeline payload with Source, Build, and Deploy all pass.

| Check | Expected | Actual | Evidence |
| --- | --- | --- | --- |
| `bash tests/validate_project.sh` | Exit 0 | | Command output |
| Homepage contains the application name, version, timestamp, environment, and status | Present in `app/index.html` | | File or browser |
| `version.json` application version is `1.0.0` | Matches the homepage before stamping | | File |

## AWS tests

Run these in order. Record the pipeline execution id and, for the HTTP test, the `version.json` body with secrets removed. There are no secrets in that file.

### Test 1. Initial publish

Push `main` after the GitHub Actions variables exist.

| | |
| --- | --- |
| Expected | CodePipeline execution starts without a manual button. EventBridge is the trigger. |
| Actual | Not run |
| Evidence | Pipeline execution id and the GitHub Actions run URL |

### Test 2. Build

| | |
| --- | --- |
| Expected | CodeBuild status Succeeded. The log shows `Application checks passed` and a stamped timestamp. |
| Actual | Not run |
| Evidence | Build id and the post_build log line |

### Test 3. Artifact

| | |
| --- | --- |
| Expected | The build output object exists in the artifact bucket. The zip root contains `appspec.yml`, `scripts/`, and `app/`. |
| Actual | Not run |
| Evidence | S3 key and a listing of the zip root |

### Test 4. Deploy

| | |
| --- | --- |
| Expected | CodeDeploy deployment Succeeded on the instance tagged `PIPProject=siddesha-pip-evaluation`. All lifecycle events succeed. ApplicationStop may be Skipped on the first deployment. |
| Actual | Not run |
| Evidence | Deployment id and the event list |

### Test 5. HTTP

From the approved CIDR:

```bash
curl -fsS "http://PUBLIC_IP/version.json"
```

Open `http://PUBLIC_IP/` in a browser on that network.

| | |
| --- | --- |
| Expected | HTTP 200. The browser shows **AWS CI/CD PIP Demonstration**, status Running, version `1.0.0`, environment **AWS EC2**, and a UTC timestamp rather than `pending-build`. |
| Actual | Not run |
| Evidence | `version.json` body and a browser note. A screenshot is optional and must be captured by you. |

### Test 6. Source update

Change the version in `app/version.json` and the visible version in `app/index.html` to `1.0.1`, or change the homepage sentence. Commit and push `main`.

| | |
| --- | --- |
| Expected | A second execution runs. The instance serves `1.0.1` or the new sentence, with a new timestamp. |
| Actual | Not run |
| Evidence | Second execution id and the new `version.json` |

### Test 7. Controlled failure

Do this after Test 6. A build failure does not deploy, so the instance should keep the last good revision.

Preferred method: on `main`, make `tests/test_app.sh` exit 1, push, observe the Build stage fail, then push a revert. A branch push does not start this pipeline, because the workflow and the OIDC role allow `main` only.

You can instead upload a deliberately invalid zip to `source/github-source.zip` from a role that is allowed to write it. Do not leave the bad object in place. Publish the good `main` archive again after the observation.

| | |
| --- | --- |
| Expected | CodeBuild or CodeDeploy shows Failed. The log names the failing command. The previous good site is still served if the failure is in Build. |
| Actual | Not run |
| Evidence | Failed execution id and the log line. Do not record this as a successful deployment. |

## Evidence checklist

- [ ] GitHub Actions run for the successful publish
- [ ] CodePipeline execution id, all three stages green
- [ ] CodeBuild log with the stamped version
- [ ] S3 artifact key
- [ ] CodeDeploy deployment id and lifecycle events
- [ ] `version.json` from the instance's public IP
- [ ] Browser confirmation from the approved CIDR
- [ ] Second execution after the version change
- [ ] Failed build or deployment id, plus the revert or restored zip
- [ ] `get-deployment-group` output for `autoRollbackConfiguration` after apply

Rollback output shows whether the setting was applied. It is not evidence that a rollback deployment ran, unless you also record the rollback deployment id.

## Commands used while collecting evidence

```bash
bash infrastructure/verify-resources.sh
aws codepipeline get-pipeline-state --region ap-south-2 --name siddesha-pip-cicd-pipeline
aws deploy list-deployments --region ap-south-2 --application-name siddesha-pip-cicd --deployment-group-name siddesha-pip-cicd-ec2
```
