# Lab 11: CI/CD Pipeline for the USMS Enrolment Service on Floci

## 1. Aim / Objective

To give the USMS enrolment service a build pipeline. The aims were:
- create a versioned S3 artifact store and prove versioning by reading it back;
- write the service's source tree and a `buildspec.yml`, and run it in CodeBuild and with a local runner;
- create scoped CodeBuild and CodePipeline service roles, including a conditioned `iam:PassRole`;
- build a two-stage pipeline (S3 Source, CodeBuild Build), prove which source it consumed, and diagnose a deliberate failure.

## 2. Introduction

**AWS CodeBuild** runs a build in a disposable container. What to run lives in a `buildspec.yml` inside the source: phases `install`, `pre_build`, `build` and `post_build`, plus an `artifacts` section naming the files to keep. The project holds only how to run it: image, compute, role, source and artifact location.

**AWS CodePipeline** joins stages. Every hand-off is a zip file in the artifact bucket, and the pipeline itself never builds: it calls `codebuild:StartBuild` and waits.

Each service runs under its own role. The pipeline needs `iam:PassRole` to hand the build role to CodeBuild, and `iam:PassedToService` pins where that role may go.

On Floci 1.7.0 every API answered (Path A), but execution was only partly real:
- CodeBuild could not pull the managed image, so I used the Known Issues workaround (`python:3.12-slim`);
- after that, builds and pipeline executions reported success, yet the build containers ran for about 50 ms and wrote no logs or artifacts.

The local buildspec runner is therefore the real execution evidence, and the pipeline's recorded source version is the real link to my upload.

## 3. Use Case

1. Turning every change to the enrolment service into a versioned zip that a pipeline builds the same way every time.
2. Catching a misconfigured service (wrong container name or port) in seconds at pre_build, not in a failed deployment.
3. Keeping the build's permissions small, so a malicious buildspec cannot start deployments or read student records.
4. Handing Lab 12 an artifact with `imagedefinitions.json` at its root, so the pipeline can deploy to ECS.

## 4. System Architecture / Design

```
 labs/lab-11-cicd/app ──usms-pack-source.sh──► s3://usms-pipeline-artifacts/source/usms-enrolment-src.zip (versioned)
                                                         │ revisionId recorded per execution
 usms-enrolment-pipeline (usms-codepipeline-role: artifact bucket, StartBuild on one project,
 │                        PassRole usms-codebuild-role only to codebuild.amazonaws.com)
 ├── Stage 1 Source  S3 provider  ──► SourceOutput
 └── Stage 2 Build   CodeBuild usms-enrolment-build ──► BuildOutput (dist/ as the artifact root)
                     image python:3.12-slim (Known Issue; standard:7.0 cannot be pulled)
                     role usms-codebuild-role: own logs + artifact bucket, Deny usms-student-data
                     trust: codebuild + SourceAccount + SourceArn (2 projects, Exercise 3)
 buildspec: install → pre_build (VERSION, JSON parse, container, port 80) → build (dist/, metadata,
            imagedefinitions.json) → post_build (8 smoke tests, finally: build-summary.txt)
 EventBridge rule usms-enrolment-source-changed ──► StartPipelineExecution (Exercise 4, not delivered)
```

**Data flow:**
- I pack the source and upload a new S3 version.
- An execution records that version ID, the Source stage fetches it, and CodeBuild runs the buildspec on it under the build role.
- The files in `dist/` become BuildOutput for Lab 12's Deploy stage.

## 5. Implementation Procedure, with Results and Evidence

I ran every step on 5 Dec on Floci 1.7.0 (account 000000000000). The service source is in `labs/lab-11-cicd/app/`, the folder the page names (Lab 12 builds from it). This report stays in this folder.

### Step 1: Start Floci and confirm where you are

Floci was up in hybrid mode. The storage check is the older five-check version (all ok) and whoami confirmed account 000000000000. For the prerequisites:
- verify-lab-04 scored 39/0 and verify-lab-10 51/0;
- verify-lab-05 scored 47/2. Those two failures are the health-check grace period Floci does not store, already recorded in my Lab 05 report, so the service Lab 12 deploys to is unchanged.

![Step 1](../../screenshots/lab-11/1.png)
*Floci healthy, the Floci account, and the three prerequisite verify scores.*

### Step 2: Source every earlier lab's environment

All ten env files were sourced (including lab-09), and every name this lab reuses resolved:

```
cluster   : usms-ecs-cluster
service   : usms-enrolment-svc
container : enrolment-api
target grp: arn:aws:elasticloadbalancing:us-east-1:000000000000:targetgroup/usms-enrolment-tg/70ac3392cce043de
exec role : arn:aws:iam::000000000000:role/usms-ecs-exec-role
```
*No MISSING values, and the container is enrolment-api.*

### Step 3: Probe CI/CD support and choose your path

CodeBuild list and create (the probe project was deleted), CodePipeline, ECR and even CodeDeploy all answered: **Path A**.

![Step 3](../../screenshots/lab-11/3.png)
*The support probe: every service answered, so Path A applies.*

### Step 4: Create this lab's directories

`mkdir -p` created `labs/lab-11-cicd/app/{src,config,tests}`. `ls -d` listed `config`, `src` and `tests`.

### Step 5: Create the pipeline artifact bucket

I created `usms-pipeline-artifacts` with the tags Project=USMS, Tier=pipeline and Lab=11, versioning Enabled, and public access blocked.

![Step 5](../../screenshots/lab-11/5.png)
*The bucket exists, versioning reads Enabled, and the three tags are present.*

### Step 6: Prove versioning is on

Two puts to `probe/versioning.txt` produced two versions: 7 bytes (Latest) and 6 bytes. I then deleted both by version ID, and the count read 0.

![Step 6](../../screenshots/lab-11/6.png)
*Two versions at one key, then cleaned up to 0.*

### Step 7: Write the enrolment service source tree

I wrote `VERSION` (r3), `src/index.html` (with the placeholders `__RELEASE__` and `__BUILT_AT__`), `src/healthz.html`, `config/service.json` and `tests/smoke.sh` (7 assertions, "syntax OK"):

```
labs/lab-11-cicd/app/config/service.json
labs/lab-11-cicd/app/src/healthz.html
labs/lab-11-cicd/app/src/index.html
labs/lab-11-cicd/app/tests/smoke.sh
labs/lab-11-cicd/app/VERSION
```
*Five files; buildspec.yml comes next.*

### Step 8: Write buildspec.yml

The buildspec is identical to the page's (I diffed it): 64 lines, with `version: 0.2`, `phases:`, `artifacts:` and `base-directory: dist` once each. PyYAML is not installed for the system python3, so the page's parse check printed its skip message. I parsed the file separately with PyYAML in a scratch environment: version 0.2, four phases.

### Step 8 Your turn: check the port

I added a second `- |` block to pre_build: `grep -Eq '"port": 80([^0-9]|$)'`. The `([^0-9]|$)` stops 8080 from matching as a prefix. Its error message says what to fix and why. With the port set to 8080, the local runner stopped in pre_build with that message (exit 1). With 80 restored, it passed again.

![Step 8 Your turn](../../screenshots/lab-11/8%28yourturn%29.png)
*The new pre_build check, the 8080 failure with its message, and the passing build after the fix.*

### Step 9: Create the CodeBuild service role and its policy

`usms-codebuild-role` trusts `codebuild.amazonaws.com` (with SourceAccount) and carries only `USMSCodeBuildBase`. That policy grants:
- its own log group;
- Get/Put on the artifact bucket;
- an explicit Deny on `usms-student-data`.

![Step 9](../../screenshots/lab-11/9.png)
*One attached policy, and the global CodeBuild service principal.*

### Step 10: Create the CodeBuild project

The template had 0 unexpanded `$` characters. `usms-enrolment-build` was created with image `aws/codebuild/standard:7.0`, an S3 source at `usms-pipeline-artifacts/source/usms-enrolment-src.zip`, S3 artifacts and a 15-minute timeout.

![Step 10](../../screenshots/lab-11/10.png)
*The project as created, and read back.*

### Step 11: Package and upload the source

`usms-pack-source.sh` produced a zip with `buildspec.yml` and `VERSION` at the root (9 entries, 3520 bytes, no `app/` prefix). The upload returned version `39829778-…`. `git check-ignore` named the `outputs/*` rule.

![Step 11](../../screenshots/lab-11/11.png)
*The archive's root layout, the first source version, and the ignore rule.*

### Step 12: Run the build on its own

Build `usms-enrolment-build:1` went to FAULT at once. Following Known Issues, I switched the project's image to `python:3.12-slim`, and build `:2` reported SUCCEEDED, with every phase SUCCEEDED in 0 s.

![Step 12](../../screenshots/lab-11/12.png)
*Build 1: FAULT at the first poll.*

![Step 12, workaround](../../screenshots/lab-11/12.2.png)
*Known Issues workaround: build 2 on python:3.12-slim reports SUCCEEDED, but nothing is listed under build/.*

### Step 13: Read the build output and the logs

Build 1's context read `FAULT_ERROR … pull access denied for aws/codebuild/standard`: the image could not be pulled. For build 2, the log stream existed but held no events, and no object appeared under `build/`. Floci's own log shows the build container was started and stopped about 50 ms later, so the status was recorded without the buildspec running.

![Step 13](../../screenshots/lab-11/13.png)
*Build 1's phases and its image-pull context; the log is empty and there is no artifact.*

### Step 14: The local buildspec runner

`usms-buildspec-run.sh` (with the built-in minimal parser) ran all four phases on my Mac:
- `release=r3`;
- 7 of 7 smoke tests ok;
- `"buildId": "local"`;
- exit 0.

I also added `labs/lab-11-cicd/app/dist/` to `.gitignore`, and `git check-ignore` names it (line 33).

![Step 14](../../screenshots/lab-11/14.png)
*The local build passed: release r3, every smoke test ok, buildId local.*

### Step 15: Create the CodePipeline service role and its policy

`usms-codepipeline-role` carries `USMSCodePipelineBase` (Default v1, Attached 1). The policy grants:
- the artifact store;
- Start/BatchGet/Stop on one project;
- `iam:PassRole` on `usms-codebuild-role` only, with `iam:PassedToService = codebuild.amazonaws.com`.

![Step 15](../../screenshots/lab-11/15.png)
*The pipeline role and its policy.*

### Step 16: Write the pipeline definition

```
pipeline template is valid JSON
0
```
*Two stages, every configuration value a string, and no unexpanded variables.*

### Step 17: Create the pipeline

`usms-enrolment-pipeline` was created with the role and 2 stages. Unlike real AWS, no execution started: 30 s later both stages read None and `list-pipeline-executions` was empty.

![Step 17](../../screenshots/lab-11/17.png)
*Pipeline created; Floci started no automatic execution.*

### Step 18: Hand the project to the pipeline

The source and artifacts became `CODEPIPELINE`. Real AWS would then refuse a plain `start-build`, but Floci accepted it (build `:3`); this is recorded, not observed. The override build (`:4`) was accepted too.

![Step 18](../../screenshots/lab-11/18.png)
*CODEPIPELINE source; Floci still accepted a standalone build.*

### Step 19: Run the pipeline end to end, and prove it consumed your source

I set `VERSION` to r4 and uploaded version `7a0bd429-…` (2 versions now). Execution `f608cd95` reported Succeeded, and its recorded source revision was exactly `7a0bd429`. `list-action-executions` showed FetchSource and BuildArtifact (build `:5`) Succeeded.

However, no BuildOutput object was written, so the page's read-back failed with an empty key. As substitute evidence, I downloaded that exact source version and ran the local runner on it: `VERSION r4`, `release=r4`, 7 of 7 smoke tests, with the four files at the root of `dist/`.

![Step 19](../../screenshots/lab-11/19.png)
*r4 uploaded as a second version, and the execution reported Succeeded.*

![Step 19, read back](../../screenshots/lab-11/19.2.png)
*No BuildOutput key exists, but the execution recorded source version 7a0bd429, and both actions report Succeeded.*

![Step 19, substitute](../../screenshots/lab-11/19.3.png)
*The exact version the pipeline fetched, built locally: release r4, all smoke tests ok.*

### Step 19 Your turn: roll forward to r5

r5 became version `2c32a262-…`, and its execution recorded that version. There were 3 source versions and 0 BuildOutput objects, with 2 executions and 2 BuildArtifact runs.

![Step 19 Your turn](../../screenshots/lab-11/19%28yourturn%29.png)
*r5 uploaded and run; three source versions.*

![Step 19 Your turn, counts](../../screenshots/lab-11/19%28yourturn%29.2.png)
*Three source versions, zero build outputs, two executions.*

### Step 20: Make the build fail on purpose, then fix it

With the container set to `enrolment-api-v2` (version `81a1ec66`), execution `6b98d83a` still reported **Succeeded**: both stages read "Action completed.", and build `:7` was SUCCEEDED with 0 FAILED phases. This is the clearest sign that Floci records builds without running them. As the page's limitation box directs, I reproduced the failure with the local runner, which stopped in pre_build with "config/service.json names the wrong container" (exit 1). After the fix the local build passed, and execution 5 was started with the fixed source.

![Step 20](../../screenshots/lab-11/20.png)
*The broken source uploaded and run; the pipeline state shows no failure.*

![Step 20, diagnosis](../../screenshots/lab-11/20.2.png)
*Execution Succeeded and build 7 SUCCEEDED with 0 failed phases; the local runner names the failing check.*

![Step 20, fix](../../screenshots/lab-11/20.3.png)
*Fixed, validated locally, uploaded, and run again.*

### Step 21: Record this lab's outputs

```
all values populated
26
bucket=usms-pipeline-artifacts versioning=Enabled project=usms-enrolment-build stages=2 release=r5 path=A
```
*26 exports. As Known Issues warns, `USMS_BUILD_IMAGE` still records standard:7.0, while the live project uses python:3.12-slim.*

`git status` showed only the expected Lab 11 files, plus the `.gitignore` change, and nothing under outputs/. I did not commit; the commit commands are given separately.

### Section 8: Verification

I wrote `verify-lab-11.sh` and `lab-11-cleanup.sh` exactly as the page gives them (both diffed identical); the cleanup script was not run. As written, the verify script scored **PASS=44 FAIL=2**:
- "project image is standard:7.0" fails because of the Known Issues image swap. I left it as written, as Known Issues says to judge the workaround by live readback.
- "no secret is tracked" matched `outputs/.gitkeep`, the same script bug as in Labs 09 and 10. I fixed that line.

Final: **PASS=45 FAIL=1**, unchanged after the exercises and after the restart.

![Verification, first run](../../screenshots/lab-11/verification-first-run.png)
*As written: 44/2.*

![Verification](../../screenshots/lab-11/verification.png)
*After the .gitkeep fix: 45/1; the remaining failure is the image Known Issue.*

### Restart check

The page has no restart step, so I did one with the Section 16 backup. An inventory of the projects, the project's source type and image, the pipeline stages, the three roles, versioning, the 8 objects under `source/` and the EventBridge rule was identical before and after `floci-down.sh` and `floci-up.sh`, and verify stayed at 45/1. I archived the data to ~/floci-data-lab-11.tar.gz (2.5 MB) while Floci was stopped, then started usms-web-01 and usms-db-01 again. One thing the inventory did not cover: during Lab 12 I found that Floci does not keep CodeBuild build records across a restart. The project's build list started again at `usms-enrolment-build:1`, so builds 1 to 7 above now exist only in these screenshots and in my outputs.

![Restart](../../screenshots/lab-11/restart.png)
*IDENTICAL before and after the restart.*

### Exercise 1: A second build project for the results service

`labs/lab-11-cicd/app-results/` has `VERSION` r1, an HTML page and its own buildspec. `usms-results-build` was created from Step 10's template with `usms-codebuild-role`, an S3 source at `source/usms-results-src.zip`, and `python:3.12-slim`. Its standalone build reported SUCCEEDED, but Floci wrote nothing under `build/`. The local build's `build-metadata.json` reads `"service": "results"`, `"release": "r1"`.

![Exercise 1](../../screenshots/lab-11/e1.png)
*The second project, its source upload, the build on Floci, and the local build with the results metadata.*

### Exercise 2: A finally block and a build report

post_build now records the smoke tests' exit status, and a `finally` block writes `dist/build-summary.txt`. With `healthz.html` broken, the build failed (1 smoke test failed, exit 1). Running the finally commands after it produced `release=r5 tests_exit=1`. A good build produced `tests_exit=0`, and `build-summary.txt` was in `dist/`.

![Exercise 2](../../screenshots/lab-11/e2.png)
*The finally block, the summary after a failed test, and the summary after a passing one.*

### Exercise 3: Make the configuration check robust

The container check now parses the JSON with python3 and names both values. 4-space formatting passed, and a wrong name failed with "expected 'enrolment-api', found 'enrolment-api-v2'". `trust-codebuild.json` now has `aws:SourceArn` for both project ARNs as well as `aws:SourceAccount`, applied and read back.

![Exercise 3](../../screenshots/lab-11/e3.png)
*The trust policy with two conditions, then the check passing on reformatted JSON and failing on the wrong name.*

### Exercise 4: Trigger the pipeline without polling

I wrote the event pattern and the target as `templates/lab-11-eventbridge-rule.json` and `templates/lab-11-eventbridge-target.json`. The role documents are `trust-events-pipeline.json` and `usms-events-start-pipeline-policy.json`. Floci stored:
- the role `usms-events-pipeline-role` with `USMSEventsStartPipeline`;
- the rule and its target (FailedEntryCount 0);
- the bucket's `EventBridgeConfiguration`.

An upload, however, left the execution count at 4. Floci's own log later showed why: at the moment of the upload (20:25:06 UTC) EventBridge matched the rule and then logged "unsupported target ARN type: arn:aws:codepipeline:…". So S3 → EventBridge → rule match worked; only the CodePipeline target is not implemented.

![Exercise 4](../../screenshots/lab-11/e4.png)
*Role, rule, target and bucket setting stored; the upload started no execution.*

### Exercise 5: Prepare the deployment contract for Lab 12

The build phase writes `dist/imagedefinitions.json` as a one-entry array: the name is read from `config/service.json`, and the image comes from `${IMAGE_URI:-public.ecr.aws/nginx/nginx:stable-alpine}`. An eighth smoke assertion validates it, and the local build passed 8 of 8. The pipeline run on source version `430962b6` reported Succeeded with 0 BuildOutput objects. Rebuilt locally, that version put `imagedefinitions.json` at the root of the artifact.

`outputs/lab-11-lab08b-readiness.txt` (git-ignored) records:
```
artifact: none written by Floci 1.7.0 - local build of source version 430962b6-8f6a-4391-8e7d-89cd58ed4bc7 (outputs/lab-11-local-buildoutput.zip)
imagedefinitions.json:
[{"name": "enrolment-api", "imageUri": "public.ecr.aws/nginx/nginx:stable-alpine"}]
```

![Exercise 5](../../screenshots/lab-11/e5.png)
*imagedefinitions.json built and validated, the pipeline run, and the fetched version rebuilt with the file at the artifact root.*

### Section 15 and 16: Keep, and prepare for Lab 12

I kept everything in the KEEP column, plus the exercise resources (`usms-results-build`, the events role and rule). The probe project does not survive (0 found). The readiness checks gave:
- verify-lab-11 45/1;
- verify-lab-05 47/2 (the known grace-period failures);
- 26 exports;
- "docker reachable".

`floci snapshot` is not usable on this version, so I used the tar archive above.

## 6. Results and Evidence

### 6.1 CLI / SDK Output

All CLI screenshots are shown with their steps in Section 5.

### 6.2 AWS Management Console Verification

Not applicable. The lab asked for no console view, so all verification was done through the AWS CLI (Section 5).

## 7. Analysis and Discussion

### 7.1 Outcome

USMS now has:
- a versioned artifact store holding every source release (r3, r4, r5 and the fixed builds);
- two scoped service roles, with PassRole limited to one role and one service;
- a CodeBuild project and a two-stage pipeline whose executions record exactly which source version they fetched;
- a buildspec that validates configuration, builds `dist/`, writes `imagedefinitions.json` for Lab 12 and runs 8 smoke tests.

The buildspec's behaviour, including the deliberate failures, was proven with the local runner. All of it survived a restart.

**Support path:** Path A for the APIs, but CodeBuild execution and artifacts were recorded, not observed. The Known Issues image swap removed the pull error, but the build containers still ran for only about 50 ms, wrote nothing, and reported success even for a broken source.

**Verification:** PASS=45 FAIL=1. The one failure is the standard:7.0 image check, which the Known Issues workaround makes stale.

### 7.2 Errors and how they were resolved

1. **verify-lab-05 at 47/2 (prerequisite):** the known grace-period failures from Lab 05, not a regression. I continued.
2. **No PyYAML (Step 8):** I parsed the buildspec in a scratch environment. The runner used its built-in parser.
3. **Image pull (Step 12, Known Issue):** build 1 FAULT with "pull access denied for aws/codebuild/standard". I switched to `python:3.12-slim` with update-project.
4. **Builds not executed (Steps 12–20):** SUCCEEDED with 0 s phases, no log events and no artifact. Floci's log shows containers living about 50 ms. The local runner provided the execution evidence.
5. **No automatic execution (Step 17), and standalone builds accepted after CODEPIPELINE (Step 18):** recorded as differences from real AWS.
6. **Empty BuildOutput (Step 19):** the page's read-back failed with an empty key. I used the execution's recorded revision plus a local build of that exact version.
7. **The broken source "succeeded" (Step 20):** I reproduced the failure locally, as the page's limitation box directs.
8. **My own mistakes in the terminal:**
   - In Step 19, a cut command left an open `$(` in the shell. I closed it, discarded that capture, and took 19.2 again.
   - The Step 19 Your turn's `printf` lines were garbled by a carriage return, so I took a second, clean image (`19(yourturn).2`).
9. **verify-lab-11 (Section 8):** 44/2 as written, 45/1 after the `.gitkeep` fix. The image check stays failed, as Known Issues advises.
10. **Exercise 4:** the EventBridge rule, target and bucket setting were stored, and the upload's event reached EventBridge and matched the rule (Floci's log), but Floci cannot invoke a CodePipeline target, so no execution started.
11. **floci snapshot:** HTTP 400 on this version; I used the tar archive.

### 7.3 Observed versus conceptual

**Observed:**
- the bucket's versioning, with two and then eight versions;
- every role, policy, trust condition, project and pipeline document, read back;
- each execution recording the exact S3 version ID I had uploaded, and FetchSource and BuildArtifact action records;
- the buildspec's phases, checks, smoke tests, finally block and `imagedefinitions.json`, run by the local runner, including every deliberate failure;
- persistence across a restart.

**Conceptual only:**
- CodeBuild actually running the buildspec, its logs, and the BuildOutput and `build/` artifacts;
- a failing build failing the pipeline;
- the automatic first execution;
- real AWS refusing a standalone build of a CODEPIPELINE project;
- EventBridge starting the pipeline (the event reached the rule, but Floci does not support a CodePipeline target);
- IAM enforcement of PassRole and the trust conditions, because Floci authorises everything.

### 7.4 Your turn answers

**Step 8 (port check):** I added a second `- |` block to pre_build:

```
grep -Eq '"port": 80([^0-9]|$)' config/service.json || {
  echo "config/service.json must say \"port\": 80 - the task definition and the load balancer target group both send traffic to port 80. Fix the port in config/service.json and upload the source again."
  exit 1
}
```

It needs `- |` because the pattern contains `": "`. The `([^0-9]|$)` stops `"port": 8080` from matching as a prefix of 80. The buildspec still parses (four phases, six pre_build commands). With the port set to 8080, the local runner stopped in pre_build with this message and exit 1. With 80 restored, it passed.

**Step 15 (Resource "*" with the condition kept):** the condition only fixes which **service** receives the role. With `Resource: "*"`, whoever controls the pipeline could pass CodeBuild **any role that trusts codebuild.amazonaws.com**. An attacker would name the most powerful build role in the account: `usms-codebuild-role` once Lab 12 gives it ECR push, or, in a real account, a deployment or infrastructure build role with administrator or IAM rights. A buildspec of their choosing would then run with that role's credentials. The Resource list is what limits which role.

**Step 19 (r5, and two numbers):** `list-object-versions` showed **3** versions of `source/usms-enrolment-src.zip` (r3 `39829778`, r4 `7a0bd429`, r5 `2c32a262`). `list-objects-v2 --prefix usms-enrolment-pipeline/BuildOutput/` showed **0** objects, after 2 executions and 2 BuildArtifact runs. The two counts measure different things: a version per **upload**, and a BuildOutput per **successful Build action that wrote output**.
- An upload does not start the pipeline (polling is off, and Floci started no execution at creation).
- One version can be built many times.
- A failed build writes nothing.
- On this Floci build a "successful" build writes nothing at all.

On real AWS I would expect one BuildOutput per succeeded execution, including the automatic one at creation.

### 7.5 Exercises

**Exercise 1 (results build):**
- *What I built:* a second tree at `labs/lab-11-cicd/app-results/` (VERSION r1, `src/index.html`, its own buildspec writing `build-metadata.json` with `"service": "results"`). The project `usms-results-build` reuses `usms-codebuild-role`, has an S3 source at `source/usms-results-src.zip` and artifacts named `usms-results-build.zip` under `build/`.
- *Permissions:* USMSCodeBuildBase already permits the S3 side, because it grants Get, GetVersion and Put on `usms-pipeline-artifacts/*`, which covers both the new source key and the new artifact. It does **not** grant a new log group, so I sent the project's logs to the existing `/aws/codebuild/usms-enrolment-build` group with the stream name `usms-results-build`. That avoided both a second role and a policy version that Lab 12 owns.
- *Result:* Floci reported the standalone build SUCCEEDED, but wrote no `build/usms-results-build.zip`. The local build's metadata (`service: results`, `release: r1`) is how its artifact is told apart from the enrolment service's.

**Exercise 2 (finally and build report):**
- *Change:* post_build now runs `bash tests/smoke.sh || { save the exit status to $TMPDIR/usms-smoke-status; exit with it; }` and saves 0 on success. A `finally` block, at the same indentation as `commands`, writes `dist/build-summary.txt` as `release=<VERSION> tests_exit=<0|1|unknown> at=<UTC time>`.
- *Testing:* the local runner does not implement `finally`. Its minimal parser treats the finally commands as more post_build commands, which run only if everything before them passed. So for the failure case I ran the runner with a deliberately broken health page (smoke tests failed: 1, exit 1), then extracted the finally commands from the buildspec and ran them in the app directory. They wrote `release=r5 tests_exit=1`. A passing build wrote `tests_exit=0`, and the file was in `dist/`, so it is part of the artifact.
- *What this shows:* the finally commands produce the right summary after a failure. That CodeBuild runs them after a failed post_build, and still fails the build, is its documented behaviour, not something I observed on Floci.

**Exercise 3 (robust check, tighter trust):**
- *The check:* the grep is replaced by `python3 -c` (standard library only), which loads `config/service.json`, compares `container` to `enrolment-api`, and exits with "names the wrong container: expected 'enrolment-api', found '<actual>'". Reformatted with 4-space indentation, the build passed. With `enrolment-api-v2`, it failed with both values named. I restored the 2-space file afterwards.
- *The trust policy:* `trust-codebuild.json` now also has `ArnLike aws:SourceArn` naming `project/usms-enrolment-build` and `project/usms-results-build`, applied with update-assume-role-policy and read back.
- *What SourceArn adds:* `aws:SourceAccount` alone lets **any** CodeBuild project in this account assume the role. Someone allowed to create projects, but never meant to have this role's artifact-bucket write access, could create a project that names the role and receive its credentials. SourceArn limits assumption to the two named projects, so a new project, even in the same account, cannot use the role.

**Exercise 4 (trigger without polling):**
- *Design:* PutObject on the source key makes S3 send an "Object Created" event to EventBridge, once the bucket's EventBridge notification setting is on. A rule matching `source: aws.s3`, `detail-type: Object Created`, `bucket.name: usms-pipeline-artifacts` and `object.key: source/usms-enrolment-src.zip` (one key, not the bucket) targets the pipeline ARN.
- *The target's role:* `usms-events-pipeline-role` trusts `events.amazonaws.com`, conditioned on this account and the rule's ARN, and allows only `codepipeline:StartPipelineExecution` on this pipeline. It is not the pipeline role, because the caller is EventBridge, and the pipeline role carries artifact and PassRole permissions that the trigger must not have.
- *The CloudTrail alternative:* with CloudTrail data events for the bucket, rules match `detail-type: AWS API Call via CloudTrail` and `eventName: PutObject` (or CompleteMultipartUpload and CopyObject). That needs a trail with S3 data events, which cost per event, and the event arrives later. The EventBridge notification path needs no trail. Either way, a write to a versioned object produces a new version, and the event carries its `version-id`.
- *What ran:* the role, the policy, the rule, the target (FailedEntryCount 0) and the bucket's `EventBridgeConfiguration` were all created and read back. An upload (version `33cb3480`) left `list-pipeline-executions` at 4 after 20 s. Floci's log at the upload time (20:25:06 UTC, and again for the Exercise 5 upload at 20:26:03) reads "EventBridge: unsupported target ARN type: arn:aws:codepipeline:us-east-1:000000000000:usms-enrolment-pipeline". The S3 event was delivered and matched my pattern; the last hop, EventBridge starting the pipeline, is what Floci does not implement. So the trigger was observed up to the rule match, and the pipeline start was not demonstrated.

**Exercise 5 (deployment contract):**
- *Build change:* the build phase runs `IMAGE_URI="${IMAGE_URI:-public.ecr.aws/nginx/nginx:stable-alpine}" python3 -c …`. It reads the container name from `config/service.json` (not hard-coded a second time) and writes `[{"name": "enrolment-api", "imageUri": "public.ecr.aws/nginx/nginx:stable-alpine"}]`, an array even with one entry. The default is the image the service runs today, from Lab 04.
- *Test:* an eighth smoke assertion checks that the file is a one-entry list naming enrolment-api with a non-empty imageUri. The local build passed 8 of 8.
- *Pipeline run:* the pipeline ran on source version `430962b6` (Succeeded) and wrote 0 BuildOutput objects. I downloaded that version and built it locally, and zipped `dist/` from its root (`outputs/lab-11-local-buildoutput.zip`). The names are `build-metadata.json`, `build-summary.txt`, `healthz.html`, `imagedefinitions.json`, `index.html` and `service.json`, so `imagedefinitions.json` is at the root.
- *Readiness file:* `outputs/lab-11-lab08b-readiness.txt` (git-ignored) records that no Floci artifact key exists, which local build stands in for it, and the file's contents, so Lab 12 Step 1 reads the truth.

### 7.6 Review questions

1. **Green pipeline, unchanged application.**
   - *`artifacts.base-directory` is wrong:* the artifact is empty, or holds `dist/…` one level down, so the deploy finds no `imagedefinitions.json` at the root. One command tells: `unzip -l` on the downloaded BuildOutput.
   - *The source zip's layout is wrong:* the zip has an `app/` prefix or an old tree, so CodeBuild built something other than my change. One command tells: `unzip -l` on the source version named by the execution's `revisionId` (fetched with `--version-id`), checking for `buildspec.yml` and the new `VERSION` at the root.
2. **Why versioning is required.** An execution must record which input it ran on, so that every stage, retry and later inspection means the same bytes. A version ID (the `revisionId` I used in Step 19) names one immutable object. Without versioning, the key names whatever was uploaded last, so an upload during a run would change its input, and the execution could not describe itself.
3. **PassRole is not redundant.** Creating a project chooses what runs. Choosing its role chooses what that code may do with AWS credentials. Without a separate PassRole check, anyone who can create a project could attach the most powerful role that CodeBuild can assume and run their own buildspec as it, gaining permissions they could never assume directly. PassRole keeps "may create" and "may use this role" as separate grants.
4. **Two roles or one.**
   - *For two:* the build runs repository code that any committer can change, while the pipeline runs AWS's orchestration. Separate roles keep a hostile buildspec away from StartBuild, PassRole and (after Lab 12) ecs:UpdateService, and each role stays small enough to audit.
   - *Strongest argument against:* both roles can write the same artifact bucket, so a compromised build can already replace the BuildOutput that Deploy ships. For what gets deployed, the split adds documents to maintain without containing the build. Real containment needs signed artifacts or a separate deploy bucket.
5. **The three heredocs.**
   - *Unquoted `BUILDSPEC`:* my shell would expand `$USMS_RELEASE`, `$ARTIFACT_DIR` and `${CODEBUILD_BUILD_ID:-local}` at write time, mostly to empty values or `local`, giving a valid but wrong buildspec.
   - *Quoted `META`:* the metadata would hold the literal text `$USMS_RELEASE`, which is still valid JSON.
   - *Quoted Step 21 `EOF`:* the env file would hold `$(aws …)` commands rather than values, and would still count 26 exports.

   No error appears, because both forms are legal shell and the output is valid in each case: only the content is wrong.
6. **Removing pre_build validation.**
   - *Right:* when the deploy stage checks the same thing before changing anything, and a failed deploy costs nothing.
   - *Expensively wrong:* when the deploy check comes after an image is built and pushed, or after ECS has started replacing tasks, or when another deploy provider does not check at all. A wrong container name then becomes a failed rollout or an outage. pre_build fails in seconds, names the file, and ships nothing.
7. **Provenance of r4.** The evidence chain has three links:
   - the execution `f608cd95` records source `revisionId` `7a0bd429`;
   - that S3 version still exists, with its LastModified date, and contains `VERSION` r4;
   - the build artifact's `build-metadata.json` would carry release r4 and the build's `sourceVersion`, and the zip came from `labs/lab-11-cicd/app` via `usms-pack-source.sh`, whose content on that date is in Git.

   The weakest link is between Git and the uploaded zip: it is packed on a laptop and uploaded by hand, so nothing ties the S3 version to a commit, and anyone with bucket write access could upload a tree that never existed in Git. On this Floci build the artifact link is also missing, because no BuildOutput was written.

## 8. Reflection

1. **What I learned:** a pipeline is a chain of recorded facts (an S3 version, an action execution, a build ID, an artifact key), and each one has to be checked separately. A green status is only one of them.
2. **Challenges:** Floci reported success for builds that never ran, including a deliberately broken one. I only noticed because of empty phases, the missing artifact and Floci's own container log. I learned to treat "it failed when it should have" as a stronger test than "it passed".
3. **Real world application:** build instructions versioned with the code, cheap validation first, separate build and pipeline roles, PassRole pinned to one role and one service, SourceArn on service trusts, and event-driven triggers instead of polling.
4. **Further exploration:** running the same pipeline on real AWS to see real phase timings, contexts and the automatic first execution, and adding artifact signing so the deploy stage can verify what the build produced.

## 9. Conclusion

The objectives were achieved on Path A, with execution recorded rather than observed:
- the versioned artifact store, both scoped roles, the CodeBuild project, the two-stage pipeline, the source tree with its buildspec, the local runner and all five exercises were done and read back;
- each pipeline execution recorded exactly the source version I uploaded;
- the restart check was IDENTICAL;
- the verify script ended at **PASS=45 FAIL=1** (44/2 as written). The remaining failure is the standard:7.0 image check, which the Known Issues workaround makes stale.

CodeBuild on Floci 1.7.0 did not run the buildspec or write artifacts, so the local runner's results, including the deliberate failures in Step 8, Step 20 and Exercises 2 and 3, are the execution evidence, and I have said so throughout.

I learned that a build is proven by its output, not its status.

Sources: [AWS CodeBuild buildspec reference](https://docs.aws.amazon.com/codebuild/latest/userguide/build-spec-ref.html), [CodePipeline concepts](https://docs.aws.amazon.com/codepipeline/latest/userguide/concepts.html), [S3 source action and versioning](https://docs.aws.amazon.com/codepipeline/latest/userguide/action-reference-S3.html), [Granting a user permissions to pass a role](https://docs.aws.amazon.com/IAM/latest/UserGuide/id_roles_use_passrole.html), [The confused deputy problem](https://docs.aws.amazon.com/IAM/latest/UserGuide/confused-deputy.html), [Starting a pipeline with an S3 event via EventBridge](https://docs.aws.amazon.com/codepipeline/latest/userguide/create-cloudtrail-S3-source.html), [Amazon S3 EventBridge notifications](https://docs.aws.amazon.com/AmazonS3/latest/userguide/EventBridge.html), [ECS image definitions file](https://docs.aws.amazon.com/codepipeline/latest/userguide/file-reference.html), [Lab 11 page](https://norbutlepcha25.github.io/dso303/Lab/Lab-11-pipeline.html), [Known Issues](https://norbutlepcha25.github.io/dso303/Lab/known-issues.html).

## 10. Appendix

Files:
- labs/lab-11-cicd/app/: VERSION (r5), buildspec.yml (with the port check, the parse-based container check, imagedefinitions.json and the finally block), src/index.html, src/healthz.html, config/service.json, tests/smoke.sh (8 assertions)
- labs/lab-11-cicd/app-results/: VERSION, buildspec.yml, src/index.html (Exercise 1)
- policies/: trust-codebuild.json (SourceAccount + SourceArn), usms-codebuild-policy.json, trust-codepipeline.json, usms-codepipeline-policy.json, trust-events-pipeline.json, usms-events-start-pipeline-policy.json
- templates/: lab-11-codebuild-project.json, lab-11-results-project.json, lab-11-pipeline.json, lab-11-eventbridge-rule.json, lab-11-eventbridge-target.json
- configs/lab-11.env (26 exports); .gitignore (the two dist/ folders)
- scripts/utilities/: cicd-support-probe.sh, usms-pack-source.sh, usms-buildspec-run.sh, verify-lab-11.sh (one line fixed)
- scripts/cleanup/lab-11-cleanup.sh (not run)
- notes/lab-11-notes.md

Git-ignored outputs: the support probe, the build records, the source zips, the downloaded pipeline sources and their local builds, the local BuildOutput zip, the pipeline state, the verify runs, the before/after restart inventories, the Lab 12 readiness file and the errors log.
