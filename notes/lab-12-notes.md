# Lab 12 notes: deploying to ECS from the pipeline

**Path A** (deploy-support-probe.sh on 5 Dec: Docker, ECR, ECS and CodeDeploy all answered). The registry is Floci's own `registry:2` container on host port 5100, so Step 4's docker-compose change was not needed (it would have collided with that port). `docker push` and `docker pull` worked; `aws ecr describe-images` never saw the image (Known Issue), so digests come from the registry API. Floci moves a service's task definition pointer on update-service but does not replace running tasks; I stopped the old tasks so the service started revision 3 tasks, which serve release r6.

## Step 12 Your turn: my version 2 of USMSCodePipelineBase

`notes/lab-12-my-pipeline-policy.json` keeps v1's three statements and adds three:
- `ecs:DescribeServices` and `ecs:UpdateService` on the one service ARN `service/usms-ecs-cluster/usms-enrolment-svc`;
- `ecs:DescribeTaskDefinition` and `ecs:RegisterTaskDefinition` on `"*"` (a revision that does not exist yet has no ARN to scope to);
- `iam:PassRole` on `usms-ecs-exec-role` and `usms-ecs-task-role`, with `iam:PassedToService = ecs-tasks.amazonaws.com`.

The hint said five statements; I wrote six, because the task-definition calls cannot share the service statement's Resource. Step 15's document also has six. Compared with it, my service statement and my ECS PassRole statement have the same actions, resources and condition, only different Sids. The real difference is in the task-definition statement: Step 15 adds `ecs:ListTaskDefinitions`, which I missed. The deploy action can list a family's revisions, and without that action it would be refused on real AWS.

## Step 16 Your turn: Deploy reading SourceOutput

SourceOutput is the source zip: `buildspec.yml`, `VERSION`, `Dockerfile`, `src/`, `config/`, `tests/`. `imagedefinitions.json` does not exist in it (my count was 0). It is written only by the build phase, into `dist/`, and `artifacts.base-directory: dist` puts it at the root of BuildOutput (count 1). With `inputArtifacts: SourceOutput`, the ECS action would open the source archive, look for `imagedefinitions.json` at its root, not find it, and fail. The failure would be reported by the **Deploy** stage (DeployToECS), after Build had already succeeded, even though the mistake is in the pipeline document's wiring and not in Deploy's configuration.

## Step 18 Your turn: what to do about usms-enrolment:5

**Decision: I deregistered it.** Revision 5 names `usms-enrolment:r8`, a tag that has never existed in the registry (manifest HEAD 404). Leaving it ACTIVE keeps a "deployable" revision that I already know cannot start. Anyone running `update-service --task-definition usms-enrolment:5`, or a script that picks "the latest ACTIVE revision" (as `describe-task-definition --task-definition usms-enrolment` does), would cause the same outage I saw in the drill. Deregistering does not delete the history: `:5` is still describable, now `INACTIVE`, with its image, so the failed deployment stays auditable, and the next registration becomes `:6`, so revision numbers are never reused.

**How somebody notices in six months without being told:** with the check I ran first. It lists every ACTIVE revision in the family and asks the registry whether each image exists (`registry=200` for `:3` and `:4`, `404` for `:5`). Run on a schedule or as a pipeline gate, it flags any revision whose image is missing. A second, simpler signal is that `list-task-definitions --status INACTIVE` shows `:5`, which tells a reader that this revision was withdrawn on purpose and was not lost.

## Exercises (full answers are in the lab report, section 7.5)

1. `r7-alt` was built on `public.ecr.aws/nginx/nginx:stable-alpine` (VERSION untouched) and pushed. Registry: r7 has 9 layers, 21.81 MB compressed; r7-alt has 9 layers, 25.97 MB. Local: 49.7 MB and 61.8 MB uncompressed. describe-images returns nothing on this build (Known Issue), so the sizes came from the registry's manifests.
2. IMMUTABLE was stored but not enforced: a second push of r7 was accepted and moved the tag. The buildspec now tags `<release>-<resolved source version | build number | local timestamp>`; the local run produced `r7-local20261204210201`, and imagedefinitions.json names it. Mutability is back to MUTABLE.
3. `usms-enrolment-tg-green` and an HTTP:8080 test listener (control plane only). The deployment group template holds both real listener ARNs.
4. Attack described below; v3 scopes RegisterTaskDefinition to the enrolment family but cannot close the hole; the control belongs elsewhere.
5. `outputs/lab-12-release-evidence.md`, plus the retag demonstration.

## Section 14: review questions

**1. Changes that cannot travel through the ECS deploy action.** The action copies the running revision and changes only the image.
- *More memory or CPU* (e.g. 1024 to 2048 MB): register a revision by hand or from a template, then update the service. Better, keep the task definition in CloudFormation, so the change is reviewed as code.
- *A new environment variable or secret* (e.g. a database endpoint from Secrets Manager): it lives in the container definition, so the same path applies: template or describe-strip-register, plus a PassRole and secret-access change on the execution role.
- *A new log configuration or a sidecar container* (e.g. an awslogs group, or an X-Ray daemon for Lab 13): again a new revision written outside the pipeline. Alternatively, switch the deploy to a provider that takes a full task definition from the artifact (CodeDeploy's `taskdef.json`, or a CloudFormation deploy stage).

**2. Two kinds of `Resource: "*"`.**
- *Same kind:* in both cases IAM has no resource to name at the moment of the call. GetAuthorizationToken works on the registry, and RegisterTaskDefinition (as the course wrote it) creates a revision with no ARN yet. Both are scoped by something else: the repository statements, and PassRole.
- *Different kind:* GetAuthorizationToken grants nothing by itself, because the token is useless without per-repository push or pull rights. RegisterTaskDefinition defines what code runs with which role. The documentation also lists a `task-definition` resource type for RegisterTaskDefinition, so it can be scoped to a family (my v3 does that).

**My answer:** not the same. The first is a harmless technical necessity; the second is a real grant of power, and it can and should be narrowed.

**3. Digest versus tag.**
- *For the digest:* a tag is a pointer anyone with push rights can move, and I watched it move four times in this lab without any error. A digest is the content's hash, so a task definition that names one deploys exactly the bytes that were tested, on every task start, for as long as the revision exists. It also makes the audit chain close by itself (Exercise 5).
- *Against pinning:* a pinned digest never receives a base-image security fix. Patching then requires a new build, a new revision and a deployment for every service, whereas a team that deliberately re-pushes a patched `:stable` tag gets the fix on the next task replacement. Pinning moves the patching responsibility entirely into the pipeline, so it is only safe if rebuilds are automatic.

**4. A failure the circuit breaker does not catch.** The breaker only watches whether new tasks start and pass health checks. A release that starts, answers `/` with 200, and then returns wrong data, or fails only on `/enrol` POSTs, or leaks memory and dies after an hour, completes the deployment and is never rolled back. Catching it needs application-level signals: CloudWatch alarms on 5XX rate, latency or a business metric (Lab 13), wired to roll back. Examples are CodeDeploy blue/green with `DEPLOYMENT_STOP_ON_ALARM` (already in my Step 19 document), or an ECS deployment alarm configuration, together with a smoke test through the test listener before traffic shifts.

**5. Replace-only APIs.**
- *What they have in common:* each document is a single, internally consistent whole, where the meaning of one part depends on the others. Examples are stage order and artifact names in a pipeline, statement interactions in a policy, and overlapping prefix filters in notifications. Replacing the whole document is atomic, idempotent and easy to diff and version.
- *What a merge version of update-pipeline would have to decide:*
  - how to identify a stage (by name or position);
  - what an omitted stage means (delete or keep);
  - how to insert at a position;
  - what happens when a merged stage references an artifact another stage no longer produces;
  - how two concurrent merges combine;
  - how to remove something at all.

  Replacement avoids all of these by making the caller state the whole truth.

**6. Why create-policy-version does not set the default.** A new version may be wrong, and the default is what every attached principal evaluates on its next call. Keeping "add" and "activate" separate supports a stage-then-promote workflow:
1. write v2;
2. review it, or simulate it with the policy simulator or Access Analyzer, against the old one;
3. switch the default at a chosen moment;
4. if something breaks, roll back instantly with set-default-policy-version v1.

I used exactly this in Exercise 4: v3 was default only for one test execution, and v2 became default again.

**7. Was unreviewed code run?**
- *What helps:* the pipeline execution history ties each execution to an exact S3 source version, which can be downloaded and compared with the reviewed Git commit. `outputs/lab-12-deploy-evidence.txt` ties the service to a revision and the image tag.
- *What does not help:* `lab-12-image-digest.txt` is a ledger I appended to by hand. It shows that `r7` moved several times, so a tag alone cannot say which bytes run. The source version has no link to Git either.
- *What I would have needed to record at build time:* the Git commit SHA inside the source archive and in `build-metadata.json`, and the image **digest** in the artifact, with the task definition naming that digest. Then one command settles it: read the running task's image digest from `describe-tasks`, read the commit from the build metadata for that digest, and check that the commit is on the reviewed branch.
