# Lab 11 notes: CI/CD pipeline

**Path: A** (cicd-support-probe.sh on 5 Dec: CodeBuild list and create, CodePipeline list, ECR and CodeDeploy all answered).

**What ran and what was only recorded.** Floci stored every document in this lab: the bucket with versioning, both roles, both projects, the pipeline, the EventBridge rule. CodeBuild could not pull `aws/codebuild/standard:7.0` (build 1 FAULT), so I applied the Known Issues workaround (`python:3.12-slim`). After that, every build and every pipeline execution reported success. However, Floci's log shows each build container ran for about 50 ms, no log events and no artifacts were written, and even a deliberately broken source "succeeded" (Step 20). So the CodeBuild execution and the BuildOutput artifact are recorded, not observed. The buildspec was executed, and passed or failed as expected, only by `usms-buildspec-run.sh` ("the build passed locally"). What the pipeline did observably was fetch the right source version: its execution records the exact S3 version ID I uploaded.

## Step 8 Your turn: a port check

I added a second `- |` block to pre_build: `grep -Eq '"port": 80([^0-9]|$)' config/service.json`. The `([^0-9]|$)` part stops `"port": 8080` from matching as a prefix. The error message is "config/service.json must say "port": 80 - the task definition and the load balancer target group both send traffic to port 80. Fix the port in config/service.json and upload the source again." PyYAML (in a scratch environment) still parses the file: version 0.2, four phases, and pre_build has 6 commands. With the port set to 8080, the local runner stopped in pre_build with that message and exit 1. With 80 restored, it passed again.

## Step 15: Resource "*" with the condition kept

If the pipeline policy allowed `iam:PassRole` on `"*"` but kept `iam:PassedToService = codebuild.amazonaws.com`, whoever controls the pipeline (or its definition) could hand CodeBuild **any role that trusts codebuild.amazonaws.com**, not just `usms-codebuild-role`. The role an attacker would name is the most powerful build role in the account. In Lab 12 that is `usms-codebuild-role` itself after version 2 (ECR push), and in a real account it is typically a deployment or infrastructure build role with administrator or broad IAM rights. They would point a project at that role and put their own commands in the buildspec, which then run with that role's credentials. The condition only limits *which service* receives the role; the Resource list is what limits *which role*. Both halves are needed.

## Step 19 Your turn: r5, and two numbers that differ

After rolling forward to r5 (version 2c32a262…), `list-object-versions` showed **3** versions of `source/usms-enrolment-src.zip` (r3 39829778, r4 7a0bd429, r5 2c32a262), and `list-objects-v2 --prefix usms-enrolment-pipeline/BuildOutput/` showed **0** objects. At that point there were 2 pipeline executions and 2 BuildArtifact action executions.

The two numbers measure different things:
- A source version exists for every **upload**.
- A BuildOutput object exists for every **successful Build action that wrote its output**.

They differ for these reasons:
- An upload does not start the pipeline here (PollForSourceChanges is "false", and no execution started at creation on Floci), so a version can exist that was never built.
- One version can be built many times.
- A failed build writes nothing.
- On this Floci build, the Build action reports Succeeded without writing any artifact, so the BuildOutput count stays at 0 however many executions run.

On real AWS I would expect one BuildOutput object per succeeded execution, including the automatic one at creation.

## Exercises (full answers are in the lab report, section 7.5)

1. `usms-results-build`, the same role, `source/usms-results-src.zip`. USMSCodeBuildBase already covers it for S3, because it grants Get/Put on all of `usms-pipeline-artifacts/*`. It does not cover a new log group, so I pointed the project's logs at the existing `/aws/codebuild/usms-enrolment-build` group with stream `usms-results-build`.
2. A `finally` block on post_build writes `dist/build-summary.txt` (`release=… tests_exit=… at=…`). The local runner does not implement `finally`, so I ran the finally commands myself after a deliberately failed post_build: the summary read `tests_exit=1`. The claim is therefore "the finally commands produce the right summary after a failure". That CodeBuild runs them after a failure is its documented behaviour, not something I observed.
3. The parse-based container check passes with 4-space JSON, and fails with "expected 'enrolment-api', found 'enrolment-api-v2'". The trust policy now has `aws:SourceArn` for the two project ARNs. `aws:SourceAccount` alone lets **any** CodeBuild project in this account assume `usms-codebuild-role`, including one created by someone who can create projects but who was never meant to get this role's S3 and log permissions. Combined with PassRole, any project in the account could name it. SourceArn limits the assumption to the two named projects, so a new project, even in the same account, cannot use the role.
4. EventBridge rule `usms-enrolment-source-changed` (source aws.s3, detail-type "Object Created", bucket usms-pipeline-artifacts, key source/usms-enrolment-src.zip), a target with `usms-events-pipeline-role` (only `codepipeline:StartPipelineExecution` on this pipeline), and the bucket's EventBridge setting. All were stored. The upload's S3 event reached EventBridge and matched the rule (Floci's log: "unsupported target ARN type: arn:aws:codepipeline:…" at the upload time), but Floci cannot invoke a CodePipeline target, so no execution started.
5. `imagedefinitions.json` (`[{"name": "enrolment-api", "imageUri": "public.ecr.aws/nginx/nginx:stable-alpine"}]`) is written by the build phase, with the name read from config/service.json. There is an eighth smoke assertion, and the readiness file is `outputs/lab-11-lab08b-readiness.txt`.

## Section 14: review questions

**1. Green pipeline, unchanged application.**
- *First explanation, `artifacts.base-directory`:* it points somewhere other than where the build wrote. The build succeeds, but the artifact holds nothing useful, or holds `dist/` one level down, so the deploy stage finds no `imagedefinitions.json` at the root and deploys nothing new. To tell, I would list the artifact (`unzip -l` on the downloaded BuildOutput zip) and look for the files at the root.
- *Second explanation, the source zip's layout:* the zip has an `app/` prefix, or holds an old tree, so CodeBuild built something other than my change. To tell, I would `unzip -l` the source version the execution names (`get-object --version-id <revisionId>`) and check that `buildspec.yml` and the new `VERSION` are at the root.

**2. Why S3 sources must be versioned.** An execution has to record exactly which input it ran on, so that every later stage, a retry, or a later look at the history refers to the same bytes. With versioning, the execution stores a version ID (`artifactRevisions[0].revisionId`, which I used in Step 19) that names one immutable object. Without it, the key `source/usms-enrolment-src.zip` names whatever was uploaded last, so an upload during an execution would silently change its input. The execution could then neither describe nor reproduce itself.

**3. iam:PassRole is not redundant.** Creating a project says what to build. Naming its role says what the build **may do** with AWS credentials, and those are different powers. Without PassRole, anyone who can create a project could attach the most privileged role that CodeBuild can assume, and put their own commands in the buildspec. They would gain that role's permissions without ever being allowed to assume it themselves. PassRole makes "may hand role X to service Y" an explicit grant, so the permission to create things and the permission to use a role do not merge.

**4. Two roles or one.**
- *For two roles:* each runs a different kind of code. The pipeline role runs only AWS's orchestration. The build role runs whatever is in the buildspec, which is code from the repository that any committer can change. Keeping them separate means a malicious or buggy buildspec gets only logs and the artifact bucket, not `codebuild:StartBuild`, `iam:PassRole` or (after Lab 12) `ecs:UpdateService`. Each role is also small enough to read and audit.
- *Strongest argument against:* the artifact bucket is shared and both roles can write to it. A compromised build can already write the BuildOutput that the Deploy stage will ship. So for the most important outcome, what gets deployed, the split adds documents to maintain without fully containing the build. Real containment needs artifact signing or a separate deploy bucket.

**5. The three heredocs.**
- *`<< 'BUILDSPEC'` (quoted):* if unquoted, my shell would expand `$USMS_RELEASE`, `$ARTIFACT_DIR` and `${CODEBUILD_BUILD_ID:-local}` while writing the file, mostly to empty strings or `local`. The buildspec would be valid YAML with the variables baked in or missing, and the build would write `release=` with no value. Nothing fails at write time.
- *`<< META` (unquoted, inside it):* if quoted, `build-metadata.json` would contain the literal text `$USMS_RELEASE`. It is still valid JSON, so the build passes, and only the smoke check on placeholders or a person reading the file would notice.
- *`<< EOF` in Step 21:* if quoted, `configs/lab-11.env` would contain the `$(aws …)` commands rather than their values. Sourcing it would then run AWS calls (or fail quietly) every time, and `grep -c '^export'` still prints 26.

In every case the shell treats both forms as legal, so there is never an error: only the content differs.

**6. Removing pre_build validation.**
- *When the colleague is right:* if the deploy stage checks the same thing before changing anything, and a failed deploy costs nothing, then the check is redundant.
- *When they are expensively wrong:* the deploy check may come after an image has been built and pushed, or after a partial rollout. A wrong container name could then fail only once ECS has started replacing tasks, or roll back with an outage, or (with a different deploy provider) not be checked at all. The pre_build check fails in seconds, with a message that names the file, before anything is built or shipped. That is cheaper than any later stage.

**7. Proving r4's provenance to an auditor.** The chain I would present has four links:
- The pipeline execution (f608cd95) records source `revisionId` 7a0bd429.
- That S3 version of `source/usms-enrolment-src.zip` has a LastModified date and can still be downloaded, and its `VERSION` reads r4 (versioning keeps it immutable).
- The build artifact's `build-metadata.json` records release r4 and the `sourceVersion` and `buildId` of the CodeBuild run.
- The local zip was made by `usms-pack-source.sh` from `labs/lab-11-cicd/app`, whose state on that date is in the Git history.

The weakest link is between the repository and the uploaded zip. The zip is built on a laptop and uploaded by hand, so nothing ties the S3 version cryptographically to a Git commit. Anyone with write access to the bucket could upload a zip that never existed in Git. On this Floci build the artifact link is missing too, because no BuildOutput was written.
