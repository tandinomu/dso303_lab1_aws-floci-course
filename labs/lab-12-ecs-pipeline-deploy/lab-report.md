# Lab 12: Deploying the Enrolment Service to ECS from the Pipeline on Floci

## 1. Aim / Objective

To take the USMS enrolment pipeline from "build an artifact" to "run it on ECS". The aims were:
- create a private ECR repository, log Docker in with a token on standard input, and push an image whose registry host is read from the API;
- separate tags from digests, and derive a new task definition revision by describe, strip, register;
- version both pipeline IAM policies and add an ECS Deploy stage with get-modify-put, driven by `imagedefinitions.json`;
- deploy, prove the service moved, roll a bad release back by hand, and specify (not perform) a blue/green deployment.

## 2. Introduction

**Amazon ECR** is a private OCI registry. An image has a **tag** (a movable name such as `r7`) and a **digest** (`sha256:…`, the hash of its content, which cannot move).

**An ECS task definition** is an append-only family of revisions. Deploying means pointing a service at a new revision, and ECS then replaces the running tasks.

**The CodePipeline ECS deploy action** does exactly that from a small artifact file, `imagedefinitions.json` (an array of `{name, imageUri}`). It reads the service's current revision, changes one image, registers the result and updates the service.

The pipeline role therefore needs `ecs:UpdateService`, `ecs:RegisterTaskDefinition` and `iam:PassRole` for the two ECS roles, and the build role needs ECR push. Blue/green deployment (CodeDeploy) uses a second target group and a test listener instead of a rolling replacement.

On Floci 1.7.0, Docker, ECR, ECS and even CodeDeploy answered (Path A), and push and pull really worked. Three things did not:
- `ecr describe-images` never saw pushed images (Known Issue);
- the CodePipeline ECS deploy provider is not available (Known Issue);
- Floci moved the service pointer without replacing running tasks.

I followed the Known Issues alternative (deploy the build artifact by hand) and checked every deployment by asking the running containers which release they serve.

## 3. Use Case

1. Shipping the enrolment portal as an image built from reviewed source, instead of Lab 04's public nginx placeholder.
2. Changing one line (`VERSION`) and having the service run that release without anyone hand-editing a task definition.
3. Recovering from a bad release in one command by pointing the service back at a known-good revision.
4. Giving an auditor a chain from source bytes to the running container, and showing where a mutable tag breaks it.

## 4. System Architecture / Design

```
 labs/lab-11-cicd/app (src, config, tests, VERSION, buildspec.yml, Dockerfile NEW)
   │ usms-pack-source.sh                                   ECR usms-enrolment (registry:2 on localhost:5100)
   ▼                                                        r6, r7, r7-alt, r7-local…   (tags move; digests do not)
 s3://usms-pipeline-artifacts/source/usms-enrolment-src.zip (versioned)        ▲ docker push   │ pull by tag
   │                                                                          │               ▼
 usms-enrolment-pipeline v2: Source ─► Build (CodeBuild, privilegedMode, IMAGE_REPO_URI) ─► Deploy (ECS provider)
   (USMSCodePipelineBase v2:                 writes dist/imagedefinitions.json            "Provider ECS is not
    ECS on one service, PassRole 2 roles)    (USMSCodeBuildBase v2: ECR push)              available in Floci" → manual
                                                                                           register + update-service
 ECS usms-enrolment-svc (usms-ecs-cluster) ── usms-enrolment:4 (image …/usms-enrolment:r7) ── 2 tasks serve release r7
   :3 r6 (by hand)  :4 r7 (artifact, by hand)  :5 r8 never pushed → outage → rolled back → deregistered
 ALB usms-enrolment-alb: HTTP:80 → usms-enrolment-tg (blue)   HTTP:8080 → usms-enrolment-tg-green (Exercise 3)
 templates/lab-12-appspec.yaml + codedeploy-deployment-group.json: blue/green, written and validated, not run
```

**Data flow:**
- `VERSION` changes and the source is zipped to a new S3 version.
- The pipeline fetches that version and the build writes `imagedefinitions.json` naming `<repository>:<release>`.
- The deploy (here, by hand from that file) registers a revision with that image and points the service at it.
- ECS tasks pull the image from the registry and serve the new release.

## 5. Implementation Procedure, with Results and Evidence

I ran every step on 5 Dec on Floci 1.7.0. The Dockerfile and buildspec live in `labs/lab-11-cicd/app/`, beside the source they package, as the page says. This report is the lab's whole write-up (no separate exercises file).

### Step 1: Start Floci, and read what Lab 11 left you

Floci was up, whoami confirmed account 000000000000, and Lab 11's readiness file was present. It says honestly that no Floci artifact existed and names the local build with `imagedefinitions.json`. The prerequisites were:
- verify-lab-04 39/0;
- verify-lab-05 47/2 (the known grace-period failures);
- verify-lab-11 45/1 (the image Known Issue);
- "docker reachable".

```
--- Lab 11 readiness file ---
artifact: none written by Floci 1.7.0 - local build of source version 430962b6-8f6a-4391-8e7d-89cd58ed4bc7 (outputs/lab-11-local-buildoutput.zip)
[{"name": "enrolment-api", "imageUri": "public.ecr.aws/nginx/nginx:stable-alpine"}]
```
*What Lab 11 Exercise 5 handed over.*

### Step 2: Source every earlier lab's environment

All eleven env files were sourced:

```
cluster=usms-ecs-cluster service=usms-enrolment-svc container=enrolment-api pipeline=usms-enrolment-pipeline project=usms-enrolment-build exec-role=arn:aws:iam::000000000000:role/usms-ecs-exec-role
```
*No MISSING values.*

### Step 3: Probe the deployment surface

The probe found Docker, ECR (create, read-back and delete of a probe repository), ECS and CodeDeploy, so this is **Path A**. The repositoryUri is `000000000000.dkr.ecr.us-east-1.localhost:5100/…`.

![Step 3](../../screenshots/lab-12/3.png)
*The deployment support probe: Path A, with a registry host on port 5100.*

### Step 4: Publish the ECR port range

I did not need this change, and I did not make it. Floci 1.7.0 already runs its registry as a separate container (`floci-floci-course-ecr-registry`, `registry:2`) that publishes host port 5100, so uncommenting `5100-5104` on the Floci container would have collided with it. `GET /v2/` on localhost:5100 returned 200, the compose line stayed commented, and the service was still ACTIVE on `usms-enrolment:2`.

![Step 4](../../screenshots/lab-12/4.png)
*The compose line still commented, the registry container already on 5100, and the service unchanged.*

### Step 5 and 6: Create the ECR repository, and log Docker in

`usms-enrolment` was created MUTABLE, with scanOnPush and AES256. The registry host was derived from the URI with `${ECR_URI%%/*}`, and `get-login-password | docker login --password-stdin` printed "Login Succeeded". The token never appeared on a command line.

![Step 5 and 6](../../screenshots/lab-12/5.png)
*Repository created, URI and registry host read from the API, and Docker logged in.*

### Step 7: Write the Dockerfile

I wrote `Dockerfile` (`FROM nginx:1.27-alpine`, `COPY dist/`, `EXPOSE 80`) and a `.dockerignore` that excludes the source, tests, config and buildspec:

```
-rw-r--r--@ 1 macbookairm4chip  staff   89 Dec  5 02:33 labs/lab-11-cicd/app/.dockerignore
-rw-r--r--@ 1 macbookairm4chip  staff  495 Dec  5 02:33 labs/lab-11-cicd/app/Dockerfile
dist/ present - Step 8 can build
dist/ rebuilt by the local runner
```
*Both files exist. The page's check prints both lines because of shell operator precedence; dist/ was already present.*

### Step 8: Build the image and push it, by hand

With `VERSION` r6, the local runner built `dist/` (`release=r6`, smoke tests passed). `docker build`, `tag` and `push` then sent nine layers, and the push reported `r6: digest: sha256:0acba13e…`.

![Step 8](../../screenshots/lab-12/8.png)
*The image built from dist/ and pushed to the Floci registry.*

### Step 9: Prove the image is in the registry

`describe-images` returned an empty table, and `--image-ids imageTag=r6` failed with ImageNotFoundException. This is the Known Issue: Floci's ECR metadata never sees what `docker push` stores, and the first ledger line was written with an empty digest. Following Known Issues ("check the image itself rather than its metadata"), I took the digest from the registry API. Its `Docker-Content-Digest` was `sha256:0acba13e…`, equal to the push output. After `docker rmi` left no local copy, `docker pull "$ECR_URI@$IMAGE_DIGEST"` fetched it back by digest.

![Step 9](../../screenshots/lab-12/9.png)
*describe-images fails on this build; the local copies are removed.*

![Step 9, registry](../../screenshots/lab-12/9.2.png)
*The registry's own manifest digest equals the push digest, and the image is pulled back by digest.*

### Step 10: Register a task definition revision that names your image

Describe, strip the 8 read-only fields, change one image, register: the script printed the old image (`public.ecr.aws/nginx/nginx:stable-alpine`) and the new one (`…/usms-enrolment:r6`). It wrote valid JSON with 0 `$` characters, and the registration created `usms-enrolment:3` with Cpu 256 and Memory 1024. Health reads null because revision 2 never had a container health check either; none of the Lab 04 templates contain one.

![Step 10](../../screenshots/lab-12/10.png)
*Revision 3 derived from revision 2 with only the image changed.*

### Step 11: Deploy revision 3 by hand, and watch it

`update-service` to `:3` "settled" in one poll: one PRIMARY deployment, running 2. However, the two running tasks were still revision 2 on the old nginx image, and `--force-new-deployment` changed nothing. Floci moves the pointer but does not replace tasks. I did what a real rolling deployment does and stopped the two revision-2 tasks. The service then started two revision-3 tasks, which run `…/usms-enrolment:r6` and serve `"release":"r6"`.

![Step 11](../../screenshots/lab-12/11.png)
*update-service to revision 3; the watcher settles at once.*

![Step 11, tasks](../../screenshots/lab-12/11.2.png)
*The tasks are still revision 2 and serve no build metadata, even after a forced deployment.*

![Step 11, replaced](../../screenshots/lab-12/11.3.png)
*After stopping the old tasks: two revision 3 tasks run the r6 image and serve release r6.*

### Step 12: Version 2 of USMSCodeBuildBase

v2 adds `ecr:GetAuthorizationToken` on `*` and the five push actions plus pull on the one repository, and it is the default (v1 False).

![Step 12](../../screenshots/lab-12/12.png)
*USMSCodeBuildBase: v2 default, v1 kept.*

### Step 12 Your turn: write the pipeline policy v2 first

Before reading Step 15, I wrote `notes/lab-12-my-pipeline-policy.json`. It has v1's three statements plus three new ones:
- DescribeServices and UpdateService on the one service;
- DescribeTaskDefinition and RegisterTaskDefinition on `*`;
- PassRole on the two ECS roles to `ecs-tasks.amazonaws.com`.

![Step 12 Your turn](../../screenshots/lab-12/12%28yourturn%29.png)
*My draft: six statements, the last three new.*

### Step 13: Let the build run Docker

`update-project` set privilegedMode true and four environment variables, including `IMAGE_REPO_URI` = the ECR URI. Source is still CODEPIPELINE and the role is still `usms-codebuild-role`. I kept the Lab 11 Known Issues image (`python:3.12-slim`) in `templates/lab-12-codebuild-update.json`, because the page's `standard:7.0` cannot be pulled on Floci and would have undone that workaround.

![Step 13](../../screenshots/lab-12/13.png)
*Privileged, repo URI set, source unchanged, image still the workaround.*

### Step 14: Extend the buildspec

The new buildspec logs in, builds and pushes when Docker is available, and always writes `imagedefinitions.json` from `config/service.json`. The Lab 11 version is kept as `buildspec.yml.lab08a`. The eighth smoke assertion was already present from my Lab 11 Exercise 5, so part 2 printed "already present". Run locally with `IMAGE_REPO_URI=$ECR_URI`, all 8 smoke tests passed and the file named `…/usms-enrolment:r6`. The source was uploaded as version `b6fc7363`.

Because Docker is available locally, this run also rebuilt and pushed r6. The tag moved from `0acba13e…` to `049a2f25…`, which was the first sign of how mutable tags behave.

![Step 14](../../screenshots/lab-12/14.png)
*Eight smoke tests, imagedefinitions.json with the registry host, and the new source version.*

### Step 15: Version 2 of USMSCodePipelineBase

v2 has six Sids and is the default. Compared with my draft:
- my service statement and ECS PassRole statement match in actions, resources and condition, with different Sid names;
- Step 15 also grants `ecs:ListTaskDefinitions`, which I had missed.

![Step 15](../../screenshots/lab-12/15.png)
*Six statements, v2 default, and the diff against my Your-turn draft.*

### Step 16: Add the Deploy stage

The pipeline document was read without metadata, a Deploy stage was appended by a script that refuses unexpected stages, and the result was put back. `update-pipeline` returned 3 stages, pipeline version 2. The input column reads None → SourceOutput → BuildOutput.

![Step 16](../../screenshots/lab-12/16.png)
*Source, Build and Deploy, with the artifact chain down the Input column.*

### Step 16 Your turn: Deploy reading SourceOutput

From the document alone: `imagedefinitions.json` exists only in BuildOutput, at its root (count 1), and not in the source archive (count 0). So a Deploy action reading SourceOutput would fail in the **Deploy** stage, even though the wiring mistake is not in Deploy's own configuration.

![Step 16 Your turn](../../screenshots/lab-12/16%28yourturn%29.png)
*Each action's input and output, and where imagedefinitions.json actually is.*

### Step 17: Run it end to end, and prove the service moved

As the page advises when the managed build cannot push, I pushed r7 by hand first (`538c17b6…`). With `VERSION` r7 uploaded (`d65106b7`), execution `188a0038` recorded that source version. Source and Build succeeded, and Deploy **failed** with "Provider ECS is not available in Floci CodePipeline", the Lab 12 Known Issue.

I followed the Known Issues alternative:
1. I fetched that exact source version and built it (8/8, which also re-pushed r7 as `96ec2710…`).
2. I read the imageUri from its `imagedefinitions.json`, pulled it, and registered `usms-enrolment:4` derived from `:3`.
3. I updated the service and replaced the tasks.

`outputs/lab-12-deploy-evidence.txt` reads before `usms-enrolment:3`, after `:4`, image `…:r7`. Revision 4 kept Cpu 256, Mem 1024 and both roles. Log reads None because Floci never stored Lab 04's log configuration (revision 2 shows null too). Both new tasks serve `"release":"r7"`.

![Step 17](../../screenshots/lab-12/17.png)
*Before = revision 3; r7 uploaded; the execution fails.*

![Step 17, manual deploy](../../screenshots/lab-12/17.2.png)
*Known Issues alternative: the fetched source built, its imageUri pulled, revision 4 registered and deployed.*

![Step 17, proof](../../screenshots/lab-12/17.3.png)
*The deploy evidence (3 → 4, image r7), revision 4's unchanged settings, and both tasks serving release r7.*

### Step 18: The rollback drill

1. **Upload:** with `VERSION` r8 uploaded (`a52143a7`), the registry listed only r7 and r6, so r8 was never pushed. I remembered the good revision, `:4`.
2. **Pipeline run:** execution `1b4673ca` failed at Deploy (Known Issue).
3. **Bad deploy by hand:** I deployed what the build would have produced: revision 5 naming `…:r8`. After 30 s there was one PRIMARY deployment on `:5` with running 0 and rollout IN_PROGRESS, and no service events. Floci's log said "manifest unknown" and "Failed to start ECS task". The circuit breaker never fired, and the service had **no running container**: a real outage that nothing reported.
4. **Rollback:** `update-service` back to `:4`. Floci started two r7 tasks, which serve release r7.
5. **Fix:** the source was reset to r7 (`d1a5a291`).

![Step 18](../../screenshots/lab-12/18.png)
*r8 uploaded but never pushed, the good revision recorded, and the pipeline failing at Deploy.*

![Step 18, failure](../../screenshots/lab-12/18.2.png)
*Revision 5 deployed: running 0, no events, tasks fail to pull, no enrolment container left.*

![Step 18, rollback](../../screenshots/lab-12/18.3.png)
*Rolled back to revision 4: settled, two r7 tasks serving release r7, source fixed.*

### Step 18 Your turn: what to do about revision 5

I checked every ACTIVE revision's image against the registry: `:3` and `:4` returned 200 and `:5` returned **404**. Then I deregistered `:5`, which is now INACTIVE but still describable with its r8 image.

![Step 18 Your turn](../../screenshots/lab-12/18%28yourturn%29.png)
*The image audit finds revision 5's missing image; revision 5 deregistered.*

### Step 19: Blue/green with CodeDeploy, on paper

I wrote `templates/lab-12-appspec.yaml` (container enrolment-api, port 80, 5 hooks) and the deployment group document (BLUE_GREEN, two target groups, two listeners). The JSON is valid. The page's PyYAML check printed "absent", so I parsed the appspec separately with PyYAML in a scratch environment:

```
appspec parses. container: enrolment-api port: 80 hooks: 5
```
*The appspec parses.*

On this build `aws deploy list-applications` answers with an empty list. Even so, I created no CodeDeploy application and did not change the service's deployment controller: I specified blue/green, I did not perform it.

![Step 19](../../screenshots/lab-12/19.png)
*Both conceptual documents validated; CodeDeploy holds no applications.*

### Step 20: Record this lab's outputs

```
all values populated
26
repo=000000000000.dkr.ecr.us-east-1.localhost:5100/usms-enrolment
tag=r7
digest=not-pushed
svc-taskdef=arn:aws:ecs:us-east-1:000000000000:task-definition/usms-enrolment:4
stages=3
cb=v2 cp=v2
path=A
```
*26 exports. `USMS_IMAGE_DIGEST` reads not-pushed only because describe-images cannot see the image (Known Issue). The real r7 digest, `sha256:96ec2710…`, is in outputs/lab-12-image-digest.txt.*

### Step 21: Commit

`git status` showed no outputs/ files and no compose backup. I added the page's `docker-compose.yml.bak-*` rule to `.gitignore` (no backup exists, because Step 4 was not applied). I did not commit; the commit commands are given separately. `templates/lab-12-taskdef-base.json` and `lab-12-pipeline-current.json` are snapshots, and I leave them out of the commits, as the page says.

### Section 8: Verification

I wrote `verify-lab-12.sh` and `lab-12-cleanup.sh` exactly as the page gives them; the cleanup script was not run. As written, the verify script scored **PASS=42 FAIL=3**:
- "at least one image is present" and "tag r7 is present" fail because of the describe-images Known Issue (the registry holds r6, r7, r7-alt and r7-local…). I left them as written.
- "no secret is tracked" matched `outputs/.gitkeep`, the same script bug as in Labs 09 to 11. I fixed that one line.

Final: **PASS=43 FAIL=2**, also after the restart.

![Verification, first run](../../screenshots/lab-12/verification-first-run.png)
*As written: 42/3.*

![Verification](../../screenshots/lab-12/verification.png)
*After the .gitkeep fix: 43/2; both remaining failures are the ECR metadata Known Issue.*

### Restart check

An inventory of the following was identical before and after `floci-down.sh` and `floci-up.sh`:
- the repository settings and the registry's four tags;
- the INACTIVE revision 5;
- the service on `:4`;
- the three stages;
- both policy defaults;
- the privileged project;
- the green target group and the 80 and 8080 listeners.

I archived the data to ~/floci-data-lab-12.tar.gz (48 MB, now including registry layers) while Floci was stopped. My ACTIVE-revisions query had a JMESPath error, so that line was empty on both sides. A second check showed `:1` to `:4` ACTIVE, and the service's new tasks, started fresh from the r7 tag after the restart, run the same image (`7b8e42a6…`) and serve release r7.

![Restart](../../screenshots/lab-12/restart.png)
*IDENTICAL before and after the restart.*

![Restart, service](../../screenshots/lab-12/restart.2.png)
*After the restart: revisions 1 to 4 ACTIVE, and two fresh r7 tasks serving release r7.*

### Exercise 1: A second base image, and a smaller one

r7-alt was built on `public.ecr.aws/nginx/nginx:stable-alpine` with VERSION still r7, pushed, and not deployed. Both images have 9 layers:

| Image | Registry (compressed) | Local (uncompressed) |
|---|---|---|
| r7 | 21.81 MB | 49.7 MB |
| r7-alt | 25.97 MB | 61.8 MB |

describe-images returns nothing on this build, so the registry sizes come from the manifests.

![Exercise 1](../../screenshots/lab-12/e1.png)
*r7-alt pushed; registry and local sizes and layers; r7-alt's non-empty layers.*

### Exercise 2: Argue for immutable tags, then implement it

`put-image-tag-mutability IMMUTABLE` was stored, but the registry accepted a second push of r7 (exit 0) and moved the tag to the r7-alt image (`d2d7ded1…`), so immutability is not enforced. I then changed the buildspec to tag `<release>-<source version | build number | local timestamp>`. Locally that produced `r7-local20261204210201` (`f24fb567…`), and an `imagedefinitions.json` naming it. I set the repository back to MUTABLE, and restored r7 to the digest the service runs.

![Exercise 2](../../screenshots/lab-12/e2.png)
*IMMUTABLE stored but a re-push accepted; the unique-tag build; MUTABLE again.*

![Exercise 2, restore](../../screenshots/lab-12/e2.2.png)
*r7 back on sha256:96ec2710…, the digest the running tasks were started from.*

### Exercise 3: Build the blue/green scaffolding

I created `usms-enrolment-tg-green` with Lab 05's settings (ip, HTTP:80, `/`, 200, 2/2) and an HTTP:8080 listener on `usms-enrolment-alb` forwarding to it. Then I substituted the two real listener ARNs into the deployment group document (valid JSON, 0 placeholders). Floci binds no host port for listeners, and the host's 8080 stayed with the other project's port-forward.

![Exercise 3](../../screenshots/lab-12/e3.png)
*Blue and green target groups with the same settings, the 80 and 8080 listeners, and the completed deployment group document.*

### Exercise 4: Close the hole in the pipeline policy

v3 scopes `ecs:RegisterTaskDefinition` to `task-definition/usms-enrolment:*` (the documentation lists that resource type for the action), and keeps Describe and List on `*`. I made it the default, ran one execution, and saw the same result as under v2 (Source and Build Succeeded; Deploy failed on the Known Issue). Then I set v2 back as the default, because the verify script and later labs expect v2.

![Exercise 4](../../screenshots/lab-12/e4.png)
*v3 created and tested with one execution, then v2 default again.*

### Exercise 5: Prove a release end to end, for an auditor

`scripts/utilities/usms-release-evidence.sh` wrote `outputs/lab-12-release-evidence.md`. Each value appears with the command that produced it:
- source version `d65106b7`;
- execution `188a0038`;
- build `usms-enrolment-build:1`;
- registry digest `96ec2710…`;
- revision `:4`;
- service on `:4`;
- running containers on image `7b8e42a6…`, whose repo digest is `96ec2710…`.

I then retagged r7 to the r7-alt image (a ledger line for the same tag) without deploying it, and appended the evidence again. Then I restored r7.

![Exercise 5](../../screenshots/lab-12/e5.png)
*The evidence document written, and r7 deliberately retagged and recorded.*

![Exercise 5, comparison](../../screenshots/lab-12/e5.2.png)
*Before and after: the tag's digest changes while revision 4 and the running bytes do not; r7 restored.*

### Section 15 and 16: Keep, and prepare for the next lab

I kept everything Lab 12 created, including the exercise resources: r7-alt, r7-local…, the green target group, the 8080 listener and policy v3 (not default). The pre-session checks gave:
- verify-lab-12 43/2;
- verify-lab-11 44/2: the image Known Issue, plus "pipeline has 2 stages", which Known Issues says not to fix by deleting Deploy;
- 26 exports;
- "Lab 10's bucket is present".

## 6. Results and Evidence

### 6.1 CLI / SDK Output

All CLI screenshots are shown with their steps in Section 5.

### 6.2 AWS Management Console Verification

Not applicable. The lab asked for no console view, so all verification was done through the AWS CLI, Docker and the registry API (Section 5).

## 7. Analysis and Discussion

### 7.1 Outcome

The enrolment service now runs USMS's own image: release r7, built from the source version the pipeline fetched, pulled from the Floci registry and served by two ECS tasks on `usms-enrolment:4`. Behind it are:
- an ECR repository;
- a Dockerfile beside the source;
- a buildspec that builds, pushes and writes `imagedefinitions.json`;
- both pipeline policies at v2, with PassRole pinned to the right roles and services;
- a three-stage pipeline;
- a rehearsed rollback;
- documented blue/green scaffolding;
- an evidence chain for auditors.

All of it survived a restart.

**Support path:** Path A for Docker, ECR, ECS and the pipeline APIs. Two things fell back to Known Issues alternatives:
- ECR metadata, replaced by the registry API;
- the ECS deploy provider, replaced by a manual deploy of the build artifact.

Floci also needed task replacement by hand.

**Verification:** PASS=43 FAIL=2. Both failures are describe-images not seeing pushed images.

### 7.2 Errors and how they were resolved

1. **Step 4 not needed:** the registry container already publishes 5100. The compose file is unchanged and recorded.
2. **describe-images (Steps 9 and 20, verify; Known Issue):** empty results and ImageNotFound. I used the registry API for digests. The first ledger line has an empty digest, `USMS_IMAGE_DIGEST` reads not-pushed, and two verify checks fail.
3. **Health null (Step 10) and Log None (Step 17):** Lab 04's revisions never stored them on Floci, so nothing was dropped by the derivation.
4. **Tasks not replaced (Steps 11, 17, 18):** `update-service` and `--force-new-deployment` moved only the pointer. I stopped the old tasks, as a rolling deployment would.
5. **My own wait loop in Step 11:** it never ended, because Floci keeps listing stopped tasks. I interrupted it, and the following lines are the evidence.
6. **Step 13 image:** I kept `python:3.12-slim` rather than undo Lab 11's Known Issues workaround.
7. **Deploy provider (Steps 17 and 18, Exercise 4; Known Issue):** "Provider ECS is not available in Floci CodePipeline". I used the manual alternative from Known Issues.
8. **Tags moving (Steps 14, 17, Exercise 2):** every local build with Docker re-pushes the release tag. I recorded each move in the ledger. One ledger timestamp I had first typed in myself was replaced with "time not recorded".
9. **Immutability not enforced (Exercise 2):** recorded, and r7 restored.
10. **zsh `:r` modifier (Exercise 1):** `"$ECR_URI:r7-alt"` became `usms-enrolment7-alt`. I removed that wrong local tag and the bad screenshot, and redid it with `${ECR_URI}`.
11. **verify-lab-12:** 42/3 as written, 43/2 after the `.gitkeep` fix.
12. **Restart inventory:** a JMESPath error left one line empty; a second capture covered it.
13. **Two corrections to Lab 11:**
    - Floci's log showed that Lab 11 Exercise 4's S3 events did reach EventBridge and match the rule (only the CodePipeline target is unsupported);
    - CodeBuild build records do not survive a restart.

    I corrected the Lab 11 report and notes.

### 7.3 Observed versus conceptual

**Observed:**
- docker login, build, push and pull by tag and by digest;
- the registry's manifests and digests;
- tags moving on every re-push, including while IMMUTABLE;
- task definition revisions 3 to 5 and their settings;
- service updates;
- ECS tasks actually pulling my images and serving r6 and then r7;
- a missing image causing tasks that fail to start and a silent outage;
- a rollback restoring service;
- the policy versions;
- the three-stage pipeline document and executions that record the exact source version;
- the green target group and test listener objects;
- persistence across a restart.

**Conceptual only:**
- `describe-images` metadata and scanOnPush;
- tag immutability enforcement;
- CodeBuild building and pushing the image itself (the build reports success without running);
- the CodePipeline ECS deploy action;
- the circuit breaker and service events;
- automatic rolling replacement;
- IAM enforcement of the new policies;
- CodeDeploy blue/green and test traffic through port 8080.

### 7.4 Your turn answers

**Step 12 (pipeline policy v2 before reading Step 15):** I kept v1's three statements and added three:
- `ecs:DescribeServices` and `ecs:UpdateService` on `service/usms-ecs-cluster/usms-enrolment-svc`;
- `ecs:DescribeTaskDefinition` and `ecs:RegisterTaskDefinition` on `"*"`, because a revision that does not exist yet has no ARN to name;
- `iam:PassRole` on `usms-ecs-exec-role` and `usms-ecs-task-role`, with `iam:PassedToService = ecs-tasks.amazonaws.com`.

The hint expected five statements; I wrote six, because the task-definition calls cannot share the service statement's Resource, and Step 15 also has six. My service and PassRole statements match Step 15's in actions, resources and condition, and differ only in Sid. The real difference is in the task-definition statement: Step 15 adds `ecs:ListTaskDefinitions`, which the deploy action can call and which I had missed.

**Step 16 (Deploy reading SourceOutput):** SourceOutput is the source archive: `buildspec.yml`, `VERSION`, `Dockerfile`, `src/`, `config/` and `tests/`, with **no `imagedefinitions.json`** (my count was 0). That file is written only by the build phase into `dist/`, and `base-directory: dist` puts it at the root of BuildOutput (count 1). With `inputArtifacts: SourceOutput`, DeployToECS would open the source archive, look for `imagedefinitions.json` at its root, not find it, and fail. The **Deploy** stage would report the failure after Build had succeeded, even though the mistake is in the pipeline's wiring, not in Deploy's configuration.

**Step 18 (revision 5):** **I deregistered it.** It names `usms-enrolment:r8`, a tag that has never existed (manifest 404). Leaving it ACTIVE keeps a deployable revision that I know causes an outage: someone running `update-service --task-definition usms-enrolment:5`, or a script that takes "the latest ACTIVE revision", would repeat the drill. Deregistering keeps the history, because `:5` is still describable as INACTIVE with its image, and revision numbers are never reused.

Someone would notice in six months, without being told, through the check I ran first: list every ACTIVE revision and ask the registry whether its image exists (`:3` 200, `:4` 200, `:5` 404). Run on a schedule or as a pipeline gate, it flags such a revision. `list-task-definitions --status INACTIVE` also shows a deliberately withdrawn revision.

### 7.5 Exercises

**Exercise 1 (second base image):** r7-alt (base `public.ecr.aws/nginx/nginx:stable-alpine`) and r7 (base `nginx:1.27-alpine`) both have 9 layers, but r7-alt is larger: 25.97 MB against 21.81 MB in the registry, and 61.8 MB against 49.7 MB locally. `docker history` shows where the difference is:
- the nginx layer is 48.6 MB against 37.4 MB, because the public image is nginx 1.30.5 with the njs and ACME modules (`NJS_VERSION=1.0.1`, `ACME_VERSION`), while the older base ships fewer modules;
- the Alpine root filesystem is 3.24.2 against 3.21.3 (8.66 MB against 8.17 MB).

My own layer, the copied `dist/`, is under 1 kB in both.

The registry and local numbers differ because the registry stores and reports **compressed** layer blobs (gzip of each tar), while the daemon reports the **uncompressed** size of the unpacked filesystem. The rest of the gap is metadata: the config blob and manifest count in the registry total but not in the layer sizes, and local sizes can share layers. describe-images could not report either size on this build, so I read the manifests directly.

**Exercise 2 (immutable tags):**
- *What happened:* with the repository IMMUTABLE, `docker push` of r7 (pointing at a different image) succeeded and the tag moved. On real ECR it is rejected with `ImageTagAlreadyExistsException`. Floci stores the setting, but its `registry:2` backend knows nothing of it.
- *The buildspec change:* the build tags `IMAGE_TAG="$USMS_RELEASE-<suffix>"`, where the suffix is `CODEBUILD_RESOLVED_SOURCE_VERSION`, else `CODEBUILD_BUILD_NUMBER`, else `local<UTC timestamp>` (the local runner sets neither). It is cut to 20 characters and limited to tag-safe characters. The same `IMAGE_TAG` is used for `docker build`, `docker push`, `build-metadata.json` and `imagedefinitions.json`, so the deployable file always names the exact tag that was pushed. The local run produced `r7-local20261204210201`.
- *What immutable tags buy:* a tag means the same bytes forever, so a task definition that names a tag is as reproducible as one naming a digest, and nobody can silently replace a released image. (In this lab r7 moved four times without any error.)
- *What they cost:* every build needs a unique tag, so "r7" alone can no longer be rebuilt. Retrying a failed push of the same tag fails. Convenience tags like `latest` or `stable` cannot be moved. More tags accumulate, so lifecycle rules are needed.
- *Final state:* I set the repository back to **MUTABLE**, because Exercise 5 has to retag r7 deliberately and Section 8 does not check the field. A later lab should not assume immutability.

**Exercise 3 (blue/green scaffolding):**
- *What I created:* `usms-enrolment-tg-green` with exactly Lab 05's settings (target type ip, HTTP 80, health check HTTP on traffic-port `/`, matcher 200, thresholds 2 and 2, interval 30 s, timeout 5 s, in the same VPC, found by query), and an HTTP:8080 listener on `usms-enrolment-alb` forwarding to it.
- *The deployment group document:* a Python substitution put the real production (:80) and test (:8080) listener ARNs into it. It is valid JSON with no angle-bracket placeholders.
- *What else a CodeDeploy account would need:* the `usms-codedeploy-role` it names, an application, and the ALB security group opened on 8080 to testers only (I did not open it).
- *What I did not do:* I did not change the service's deployment controller.
- *Host ports:* the listener is a control-plane object on Floci, and the host's port 8080 stayed with the other project's port-forward.

**Exercise 4 (the hole in the pipeline policy):**
- *The attack:* with v2, a compromised pipeline role can register a new revision of `usms-enrolment` whose container runs an attacker's image, or the real image with an overridden `command` or `environment`, and name `usms-ecs-task-role` (PassRole allows exactly that role, to exactly that service). It can then `UpdateService` the enrolment service onto it. The resulting tasks run the attacker's code with `USMSStudentDataReadWrite`, so they can read or alter every student record and send it anywhere the task's network allows, while looking like a normal deployment.
- *Why PassRole does not stop it:* PassRole limits which roles can be handed over, not what the task does once it has one.
- *What v3 does:* the ECS authorization reference lists `task-definition` as a resource type for RegisterTaskDefinition, so v3 restricts registration to `task-definition/usms-enrolment:*`. That stops the role creating revisions in other families. It does not close the attack above, because registering a new enrolment revision with a new image is precisely the pipeline's job. The condition keys that reference lists for RegisterTaskDefinition (request and resource tags, `ecs:compute-compatibility`, `ecs:privileged`, `ecs:task-cpu`, `ecs:task-memory`) include none for the container image or the task role inside the request.
- *Conclusion:* this hole **cannot be closed with IAM alone**. The controls belong elsewhere:
  - a narrower task role, so the enrolment container does not need full student-data read and write;
  - an ECR repository policy, so only the build role can push, plus image signing verified before deployment, so only built and signed images can run;
  - a detective control: an EventBridge rule on `RegisterTaskDefinition` events whose image is not from `usms-enrolment` or whose caller is not the pipeline;
  - task definitions managed as reviewed code (CloudFormation), with the pipeline only changing the image.
- *Testing v3:* v3 was default for one execution, which behaved exactly as under v2. Floci does not evaluate IAM, so this shows only that the document is accepted. I then set v2 back as the default, because the verify script and later labs expect v2; v3 remains as a non-default version.
- *Source:* [Actions, resources, and condition keys for Amazon ECS](https://docs.aws.amazon.com/service-authorization/latest/reference/list_amazonelasticcontainerservice.html).

**Exercise 5 (release evidence):**
- *The document:* `outputs/lab-12-release-evidence.md` shows each command with its output:
  1. execution `188a0038` fetched `source/usms-enrolment-src.zip` version `d65106b7`;
  2. it failed only at Deploy (Known Issue);
  3. its Build action is `usms-enrolment-build:1`;
  4. the r7 tag resolves to `sha256:96ec2710…`;
  5. the ledger records every move of r7;
  6. `usms-enrolment:4` names `…/usms-enrolment:r7`;
  7. the service runs `:4`, 2 of 2 running;
  8. both containers run local image `7b8e42a6…`, which serves `release r7` built at 20:52:52Z, and whose repo digest is `96ec2710…`.
- *The retag:* I retagged r7 to the r7-alt image (`d2d7ded1…`) and recorded a second ledger line for r7, without deploying it.
- *Still proven afterwards:* the source version, the execution, the revision, and (from block 8) the bytes actually running.
- *No longer provable:* which bytes revision 4 means. It names a tag, the tag now resolves to `d2d7ded1…`, and any task started from now on would run that image without a deployment. So a mutable tag breaks the link between the **task definition and the bytes**. Only my record of the running containers and the ledger kept the chain intact. The build link is weak too: build `:1` recorded no digest, and on this emulator the digest connects to the source version only through my local build of that exact version.
- *What would make it hold:* a task definition naming `@sha256:…`, and the build writing that digest into its metadata.
- *Afterwards:* r7 was restored to `96ec2710…` straight after the demonstration, and after the restart the fresh tasks pulled exactly that image.

### 7.6 Review questions

1. **Changes the deploy action cannot carry:**
   - more memory or CPU;
   - a new environment variable or secret;
   - a new log configuration or sidecar (such as an X-Ray daemon).

   Each lives in the task definition outside the image, so each needs a revision registered from a reviewed template (CloudFormation, or describe-strip-register), followed by update-service. For secrets, the execution role also needs access. Alternatively, a deploy provider that takes a full task definition from the artifact (CodeDeploy's `taskdef.json`, or a CloudFormation stage) can carry them.
2. **Two kinds of `"*"`.**
   - *Same kind:* in both cases there is no resource to name at call time.
   - *Different kind:* GetAuthorizationToken grants nothing alone, because the token is useless without per-repository rights. RegisterTaskDefinition decides what code runs with which role, and the documentation offers a `task-definition` resource type to narrow it.

   **Not the same:** one is a harmless technicality; the other is a real power that should be scoped (my v3).
3. **Digest versus tag.**
   - *For the digest:* tags moved four times in this lab with no error, and a digest is the content's hash, so a task definition naming one deploys the tested bytes on every task start, and the audit chain closes by itself.
   - *Against pinning:* a pinned digest never receives base-image security fixes. Every patch needs a rebuild, a new revision and a deployment, so pinning is only safe when rebuilds are automatic.
4. **What the breaker misses:** a release that starts and passes `/` but returns wrong enrolment data, fails only on POSTs, or degrades after an hour. The deployment completes and is never rolled back. That needs application alarms (5XX rate, latency, business metrics, Lab 13) wired to rollback, such as CodeDeploy's `DEPLOYMENT_STOP_ON_ALARM` or ECS deployment alarms, plus smoke tests through the test listener before the traffic shift.
5. **Replace-only APIs.**
   - *What they share:* each document is one consistent whole whose parts depend on each other (stage order and artifact names, interacting statements, overlapping notification filters). Replacing it is atomic, idempotent and easy to diff.
   - *What a merge update-pipeline would have to decide:*
     - how to identify a stage (name or position);
     - whether an omission means delete or keep;
     - where to insert;
     - what to do with dangling artifact references;
     - how to resolve concurrent merges;
     - how to express a removal at all.
6. **Add is not activate:** a new version may be wrong, and the default is evaluated by every attached principal on its next call. Separating the two supports stage, review or simulate, promote, and instant rollback to the previous version. I used exactly that for v3 in Exercise 4.
7. **Unreviewed code.**
   - *What helps:* the pipeline history ties each execution to an exact S3 source version, which can be compared with the reviewed commit. The deploy evidence ties the service to a revision and tag.
   - *What does not help:* the hand-kept digest ledger, which shows r7 moving and so proves that a tag cannot say which bytes ran.
   - *What I needed to record at build time:* the Git commit inside the archive and in `build-metadata.json`, and the image digest in the artifact and in the task definition. Then one command (the running task's digest from `describe-tasks`, then that build's commit) settles it.

## 8. Reflection

1. **What I learned:** "deployed" has three meanings that can disagree:
   - the service's pointer;
   - the tag the revision names;
   - the bytes the containers actually run.

   This Floci build separated all three at some point in the lab, and only asking the running container (`build-metadata.json`) told the truth every time.
2. **Challenges:** a green watcher with the old tasks still running, a registry that ignored IMMUTABLE, and a deploy that took the service to zero tasks with no event. Each one looked like success from the control plane. I also caught two mistakes of my own (a zsh `:r` modifier and a ledger time I had estimated) and corrected them rather than leaving them.
3. **Real world application:** build once, push, deploy by digest; scoped PassRole; policy versions promoted deliberately; health-based rollback plus alarms; blue/green with a test listener when a release must be checked before users see it.
4. **Further exploration:** the same pipeline on real AWS, to see the ECS deploy action, the circuit breaker and `ImageTagAlreadyExistsException` for real, and image signing so the deploy can refuse images the build did not produce.

## 9. Conclusion

The objectives were achieved on Path A:
- the ECR repository, a pushed image, task definition revisions derived by describe-strip-register, both policy versions, the three-stage pipeline, the rollback drill, the blue/green documents and all five exercises are done;
- the service really serves release r7 from my own image, and the restart check was IDENTICAL;
- the verify script ended at **PASS=43 FAIL=2** (42/3 as written). The two remaining failures are describe-images not seeing pushed images, a Known Issue.

The pipeline's Deploy stage itself failed on Floci ("Provider ECS is not available"), so every deployment in this report was done by hand from the build artifact, as Known Issues directs. The blue/green deployment was specified and validated, not performed.

I learned that the only proof of a deployment is the running bytes, and that a mutable tag is the weakest link between a release and those bytes.

Sources: [Amazon ECR concepts](https://docs.aws.amazon.com/AmazonECR/latest/userguide/what-is-ecr.html), [Pushing a Docker image to ECR](https://docs.aws.amazon.com/AmazonECR/latest/userguide/docker-push-ecr-image.html), [Image tag mutability](https://docs.aws.amazon.com/AmazonECR/latest/userguide/image-tag-mutability.html), [ECS task definition parameters](https://docs.aws.amazon.com/AmazonECS/latest/developerguide/task_definition_parameters.html), [ECS rolling update and the deployment circuit breaker](https://docs.aws.amazon.com/AmazonECS/latest/developerguide/deployment-circuit-breaker.html), [CodePipeline ECS deploy action and imagedefinitions.json](https://docs.aws.amazon.com/codepipeline/latest/userguide/file-reference.html), [Blue/green deployments with CodeDeploy](https://docs.aws.amazon.com/AmazonECS/latest/developerguide/deployment-type-bluegreen.html), [Actions, resources, and condition keys for Amazon ECS](https://docs.aws.amazon.com/service-authorization/latest/reference/list_amazonelasticcontainerservice.html), [IAM policy versions](https://docs.aws.amazon.com/IAM/latest/UserGuide/access_policies_managed-versioning.html), [Lab 12 page](https://norbutlepcha25.github.io/dso303/Lab/Lab-12-ECSpipeline.html), [Known Issues](https://norbutlepcha25.github.io/dso303/Lab/known-issues.html).

## 10. Appendix

Files:
- labs/lab-11-cicd/app/: Dockerfile, .dockerignore, buildspec.yml (image build, imagedefinitions.json, unique image tags from Exercise 2), buildspec.yml.lab08a (the Lab 11 version), VERSION (r7), tests/smoke.sh (8 assertions)
- policies/: usms-codebuild-policy-v2.json, usms-codepipeline-policy-v2.json, usms-codepipeline-policy-v3.json (Exercise 4)
- templates/: lab-12-taskdef-v3.json, lab-12-codebuild-update.json, lab-12-pipeline.json, lab-12-appspec.yaml, lab-12-codedeploy-deployment-group.json (real listener ARNs)
- configs/lab-12.env (26 exports); .gitignore (docker-compose.yml.bak-*)
- scripts/utilities/: deploy-support-probe.sh, usms-ecs-watch.sh, verify-lab-12.sh (one line fixed), usms-release-evidence.sh (Exercise 5)
- scripts/cleanup/lab-12-cleanup.sh (not run)
- notes/lab-12-notes.md, notes/lab-12-my-pipeline-policy.json

Git-ignored outputs: the deploy probe, the image digest ledger, the deploy evidence, the release evidence, the r7 and r8 task definition documents, the fetched r7 source and its build, the before/after restart inventories, the next-lab checks and the errors log.
