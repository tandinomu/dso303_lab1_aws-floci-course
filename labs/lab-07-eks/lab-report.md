# Lab 07: Amazon EKS and Kubernetes Microservices on Floci

## 1. Aim / Objective

To build an EKS cluster and managed node group for USMS with the AWS CLI on Floci, deploy three microservices (gateway, enrolment, results) with kubectl, prove service discovery, rolling updates, rollback and failure diagnosis, and show that the whole setup survives a restart.

## 2. Introduction

Amazon Elastic Kubernetes Service (EKS) runs the Kubernetes control plane (API server, etcd, scheduler and controllers) as a managed service, while the worker nodes in a node group form the data plane where pods run. Kubernetes is declarative: I write a manifest describing the desired state (a Deployment with two replicas, a Service with a stable name), and controllers keep the real state matching it. Compared with ECS in Labs 04 to 06, the unit is the pod instead of the task, a ReplicaSet keeps the copies alive, and services find each other through cluster DNS instead of a load balancer. On Floci, `aws eks create-cluster` starts a real k3s container, so everything inside the cluster runs for real.

## 3. Use Case

1. Running the USMS gateway, enrolment and results services as separate Deployments that each scale and roll independently.
2. Letting the gateway reach the backends by DNS name, so backends can be replaced or scaled without changing the gateway.
3. Releasing a new configuration with a rolling update, and rolling back to the previous ReplicaSet when something goes wrong.
4. Preparing the cluster (CPU requests, the `_lb_ports_` tag, the env file) for autoscaling and external access in Lab 08.

## 4. System Architecture / Design

```
  AWS side (Floci API, port 4566)                       Kubernetes side (k3s container, API on localhost:6502)
  ┌──────────────────────────────────────┐             ┌──────────────────────────────────────────────────────┐
  │ IAM: usms-eks-cluster-role (eks)     │             │ namespace usms                                       │
  │      usms-eks-node-role (ec2)        │             │                                                      │
  │      + USMSStudentDataReadWrite      │             │  usms-gateway (1) ──/enrolment/──→ usms-enrolment (2)│
  │ SG:  usms-eks-cluster-sg, tcp 443    │  creates    │        │         ──/results/───→ usms-results (2)    │
  │ EKS: usms-eks-cluster 1.30, ACTIVE   │────────────→│        │         ──/timetable/─→ usms-timetable (1)  │
  │      4 subnets in usms-vpc           │             │        │   (by Service DNS name, CoreDNS 10.43.0.10) │
  │      tag _lb_ports_ = 8081,8082      │             │  ConfigMaps: usms-app-config + one nginx conf each   │
  │ Node group: usms-eks-nodes (2, 2-4)  │             │  Secret: usms-enrolment-secret (dummy values)        │
  │ OIDC provider (IRSA steps 1 and 2)   │             │  PDB: usms-enrolment-pdb, ServiceAccount usms-...-sa │
  └──────────────────────────────────────┘             └──────────────────────────────────────────────────────┘
                     ↑ aws eks / iam / ec2                            ↑ kubectl (KUBECONFIG=~/.kube/usms-eks.config)
                     └──────────────────── my terminal ───────────────┘
```

**Data flow:** a request from a pod inside the cluster → CoreDNS resolves usms-gateway.usms.svc.cluster.local to a ClusterIP → kube-proxy sends it to the gateway pod → nginx proxies /enrolment/ by Service name → kube-proxy spreads it across the enrolment pods → the pod answers with JSON naming itself and its node.

## 5. Implementation Procedure, with Results and Evidence

Steps 1 to 9 were first carried out on 14 Nov (support path, roles, cluster creation). On 4 Dec I re-ran every step on screen against the existing resources, so the screenshots show the real current state.

### Step 1: Resume the environment

Started Floci (version 1.7.0, hybrid storage), sourced the env files for Labs 01 to 04 and checked the earlier labs: verify-lab-02 gave 33/0 and verify-lab-04 gave 39/0, and all four subnets were present.

![Step 1 start](../../screenshots/lab-07/1.1.png)
*Floci started and the caller identity is account 000000000000.*

![Step 1 storage check part 1](../../screenshots/lab-07/1.2.png)
![Step 1 storage check part 2](../../screenshots/lab-07/1.3.png)
*Storage check: hybrid mode, data directory mounted.*

![Step 1 verify](../../screenshots/lab-07/1verify.png)
*Earlier labs intact: 33/0 and 39/0, four subnets across two AZs.*

### Step 2: Probe EKS support

The probe script found the EKS API answering and kubectl installed, so the verdict was **Path A** (`aws eks` throughout), recorded at the top of the notes.

![Step 2 probe](../../screenshots/lab-07/2.png)
![Step 2 verify](../../screenshots/lab-07/2verify.png)
*Support probe verdict PATH A, recorded in notes/lab-07-notes.md.*

### Step 3: Control plane and data plane

I wrote the Your turn answer comparing EKS with ECS (who runs the data plane) in the notes.

![Step 3 your turn](../../screenshots/lab-07/3%28yourturn%29.png)
*The Step 3 answer in the notes.*

### Step 4: Trust policies

Wrote the two trust policies: the cluster role trusts eks.amazonaws.com and the node role trusts ec2.amazonaws.com, both with sts:AssumeRole.

![Step 4 trust policies](../../screenshots/lab-07/4.png)
![Step 4 verify](../../screenshots/lab-07/4verify.png)
*Both trust documents are valid JSON with the expected principals.*

### Step 5: Permission policies

Wrote local stand-ins for the AWS managed EKS policies: the cluster policy has 3 statements and the node policy 5, each ending in an explicit Deny.

![Step 5 policies](../../screenshots/lab-07/5.png)
*Policy documents validated and their statements listed.*

### Step 6: Cluster role and security group

The role and policy already existed from 14 Nov (EntityAlreadyExists, then the fallback lookup), and the security group lookup returned sg-3473f863baf642f1f. Re-running the ingress rule exposed a Floci quirk: it accepted a duplicate tcp/443 rule, so I removed both and added one back (see 7.2).

![Step 6 role](../../screenshots/lab-07/6.1.png)
![Step 6 security group](../../screenshots/lab-07/6.2.png)
*Role and policy attached, security group found in usms-vpc.*

![Step 6 duplicate rule](../../screenshots/lab-07/6verify.1.png)
*Floci accepted a duplicate 443 rule: Ports [443, 443].*

![Step 6 revoke by id](../../screenshots/lab-07/6.3.png)
![Step 6 revoke by cidr](../../screenshots/lab-07/6.4.png)
![Step 6 empty](../../screenshots/lab-07/6.5.png)
![Step 6 re-add](../../screenshots/lab-07/6.6.png)
*Revoke by rule ID did nothing; revoke by protocol, port and CIDR removed both; one rule re-added.*

![Step 6 verify](../../screenshots/lab-07/6verify.2.png)
*Final state: USMSEKSClusterPolicy attached, eks.amazonaws.com trusted, Ports [443].*

### Step 7: Node role

The node role carries USMSEKSNodePolicy and Lab 01's USMSStudentDataReadWrite. That policy is now on three roles: usms-ec2-app-role, usms-ecs-task-role and usms-eks-node-role.

![Step 7 node role](../../screenshots/lab-07/7.1.png)
![Step 7 S3 policy](../../screenshots/lab-07/7.2.png)
![Step 7 verify](../../screenshots/lab-07/7verify.png)
*Node role with both policies, trusting ec2.amazonaws.com.*

### Step 8: Create the cluster

Rewrote templates/lab-07-create-cluster.json (four subnets, the cluster SG and the `_lb_ports_` tag 8081,8082) and assumed usms-developer-role. On 14 Nov create-cluster had made the cluster. This time it correctly refused with ResourceInUseException, because the cluster already existed. I then unset the assumed credentials.

```
$ aws sts get-caller-identity        (after assume-role)
"Arn": "arn:aws:sts::000000000000:assumed-role/usms-developer-role/floci-session"
```

![Step 8 create cluster](../../screenshots/lab-07/8.4.png)
*create-cluster returns ResourceInUseException for the existing usms-eks-cluster.*

![Step 8 restore identity](../../screenshots/lab-07/8.5.png)
*Assumed credentials unset; back to the Floci root identity.*

### Step 9: Wait for ACTIVE and check the tag

The cluster was ACTIVE, version 1.30, endpoint https://localhost:6502, in vpc-0dd84e20 with all four subnets and the `_lb_ports_` tag; the details were saved to outputs/lab-07-cluster.json.

![Step 9 wait](../../screenshots/lab-07/9.png)
![Step 9 verify](../../screenshots/lab-07/9verify.1.png)
![Step 9 tag](../../screenshots/lab-07/9verify.2.png)
*Cluster ACTIVE with the 8081,8082 tag Lab 08 needs.*

### Step 9 Your turn: version and OIDC issuer

![Step 9 your turn](../../screenshots/lab-07/9%28yourturn%29.png)
*Version 1.30 and an OIDC issuer URL from one command.*

### Step 10: Node group

Created usms-eks-nodes (t3.small, min 2, max 4, desired 2, both private subnets, labels workload=usms and tier=app); it reported ACTIVE immediately.

![Step 10 template](../../screenshots/lab-07/10.1.png)
![Step 10 create](../../screenshots/lab-07/10.2.png)
![Step 10 verify](../../screenshots/lab-07/10verify.png)
*Node group ACTIVE with the private subnets and the node role.*

### Step 11: Point kubectl at the cluster

I wrote the kubeconfig to a separate file (`KUBECONFIG=~/.kube/usms-eks.config`), so the other project's kubectl context on this Mac was left alone. The first `kubectl cluster-info` was refused: the k3s container had been stopped since 25 Nov and failed to restart (see 7.2). After the fix, the API answered with one Ready node running v1.34.1+k3s1.

![Step 11 kubeconfig](../../screenshots/lab-07/11.1.png)
![Step 11 refused](../../screenshots/lab-07/11.2.png)
![Step 11 container exited](../../screenshots/lab-07/11.3.png)
![Step 11 restart failed](../../screenshots/lab-07/11.4.png)
*kubectl refused: the k3s container had exited and stopped again on start.*

![Step 11 fix](../../screenshots/lab-07/11.5.png)
*A k3s config file disabling the network policy controller let the container stay up.*

![Step 11 cluster info](../../screenshots/lab-07/11.6.png)
![Step 11 verify](../../screenshots/lab-07/11verify.png)
*API reachable, one node Ready, `auth can-i` yes.*

### Step 12: Namespace

Created namespace usms with labels project, tier and lab "07", and made it the context default.

![Step 12 namespace](../../screenshots/lab-07/12.1.png)
![Step 12 default](../../screenshots/lab-07/12.2.png)
![Step 12 verify](../../screenshots/lab-07/12verify.png)
*Namespace Active with three labels and no resources yet.*

### Step 13: The enrolment service

Applied the shared ConfigMap and the enrolment ConfigMap, Deployment (2 replicas, RollingUpdate 0/+1, requests cpu 50m and memory 32Mi, readiness and liveness on /healthz) and ClusterIP Service. The rollout finished with two endpoints, and a busybox pod got JSON back from the service.

![Step 13 configmap](../../screenshots/lab-07/13.1.png)
![Step 13 apply](../../screenshots/lab-07/13.2.png)
![Step 13 fields](../../screenshots/lab-07/13.3.png)
*The manifest applied; key fields including the 50m CPU request.*

![Step 13 verify](../../screenshots/lab-07/13verify.png)
![Step 13 serves](../../screenshots/lab-07/13.4.png)
*2/2 ready, ClusterIP 10.43.131.85 with two endpoints, and a real JSON response.*

### Step 14: The results service

Deployed usms-results with the default strategy (25%) and no liveness probe. One blank line was lost when my terminal driver typed the long heredoc, so I rewrote the file to match the page exactly (14.2).

![Step 14 results](../../screenshots/lab-07/14.png)
![Step 14 rewrite](../../screenshots/lab-07/14.2.png)
![Step 14 verify](../../screenshots/lab-07/14verify.png)
*Both Deployments 2/2; enrolment MAXUNAVAIL 0, results 25%; two endpoints each.*

### Step 15: The gateway

Deployed usms-gateway, which proxies /enrolment/ and /results/ by Service name. Five pods were Running (2 enrolment, 2 results, 1 gateway), with no emerg lines in the gateway log.

![Step 15 verify](../../screenshots/lab-07/15verify.png)
*Five pods Running on node fa729afce942; the gateway log shows only probe requests.*

### Step 16: Service discovery

Both names resolved through CoreDNS (10.43.0.10) to ClusterIPs (10.43.131.85 and 10.43.52.106), the gateway answered on all three routes, and twelve requests were spread 5 and 7 across the two enrolment pods.

![Step 16 DNS](../../screenshots/lab-07/16.1.png)
![Step 16 gateway](../../screenshots/lab-07/16.2.png)
![Step 16 spread](../../screenshots/lab-07/16.3.png)
*Names resolve to ClusterIPs, and traffic reaches more than one pod.*

### Step 16 Your turn: delete a pod

![Step 16 your turn delete](../../screenshots/lab-07/16%28yourturn%29.1.png)
![Step 16 your turn tally](../../screenshots/lab-07/16%28yourturn%29.2.png)
*Replacement pod stgct created by the ReplicaSet; all 12 requests succeeded.*

### Step 17: ConfigMaps and Secrets

Created usms-enrolment-secret from dummy literals and moved the generated manifest to outputs/lab-07-secret.yaml, which is git-ignored. Decoding the value with base64 printed it in plain text, and `kubectl set env --from=secret` delivered both ENROLMENT_* keys to the pods.

![Step 17 create](../../screenshots/lab-07/17.1.png)
![Step 17 move](../../screenshots/lab-07/17.2.png)
![Step 17 decode](../../screenshots/lab-07/17.3.png)
*Base64 is an encoding: one command printed the dummy token.*

![Step 17 consume](../../screenshots/lab-07/17.4.png)
![Step 17 verify](../../screenshots/lab-07/17verify.png)
*Four APP_* and two ENROLMENT_* variables inside the container.*

### Step 18: Roll out and roll back

Changing APP_VERSION to 1.1.0 in the ConfigMap did not change the running pods. The annotate command did not roll either, so I used `kubectl rollout restart`, and the pods then reported 1.1.0 from a new ReplicaSet (revision 3). After `rollout undo` the pod still said 1.1.0 because the ConfigMap was unchanged. I restored 1.0.0 and restarted.

![Step 18 change](../../screenshots/lab-07/18.1.png)
![Step 18 nothing happened](../../screenshots/lab-07/18.2.png)
![Step 18 annotate](../../screenshots/lab-07/18.3.png)
![Step 18 restart](../../screenshots/lab-07/18.4.png)
![Step 18 new version](../../screenshots/lab-07/18.5.png)
*Pods only picked up 1.1.0 after a pod template change.*

![Step 18 history](../../screenshots/lab-07/18.6.png)
![Step 18 undo](../../screenshots/lab-07/18.7.png)
![Step 18 restore](../../screenshots/lab-07/18.8.png)
*Three revisions; undo reverts the template but not the ConfigMap; config restored.*

### Step 18 Your turn: image roll of usms-results

![Step 18 your turn watch](../../screenshots/lab-07/18%28yourturn%29.1.png)
![Step 18 your turn undo](../../screenshots/lab-07/18%28yourturn%29.2.png)
*Peak of three pods during the roll; back on nginx:1.27-alpine with two revisions listed.*

### Step 19: Break pods on purpose

A missing image tag gave ImagePullBackOff while the two old pods kept serving. A 64-CPU request stayed Pending with FailedScheduling (0/1 nodes: Insufficient cpu, Insufficient memory). A container exiting with code 1 restarted repeatedly. All three were cleaned up.

![Step 19 bad image](../../screenshots/lab-07/19.1.png)
![Step 19 events](../../screenshots/lab-07/19.2.png)
![Step 19 undo](../../screenshots/lab-07/19.3.png)
*ImagePullBackOff with the old pods still Running; rollback fixed it.*

![Step 19 too big](../../screenshots/lab-07/19.4.png)
![Step 19 delete too big](../../screenshots/lab-07/19.5.png)
*FailedScheduling for a pod no node can fit.*

![Step 19 crasher](../../screenshots/lab-07/19.6.png)
![Step 19 previous logs](../../screenshots/lab-07/19.7.png)
![Step 19 delete crasher](../../screenshots/lab-07/19.8.png)
![Step 19 events](../../screenshots/lab-07/19.9.png)
*Crash loop: logs show the fatal line, Last State exit code 1; namespace events in time order.*

### Step 20: ECS compared with Kubernetes

With both running, ECS showed usms-enrolment-svc at desired 2, running 2, task definition usms-enrolment:2 and one load balancer, and EKS showed three Deployments and three ClusterIP Services. The filled-in table and my choice are in the notes and in 7.6.

![Step 20 side by side](../../screenshots/lab-07/20.1.png)
![Step 20 table](../../screenshots/lab-07/20.2.png)
*Both platforms side by side, and the comparison table added to the notes.*

### Step 21: IRSA

This build returned an OIDC issuer and accepted create-open-id-connect-provider. However, the cluster has no identity webhook, and the issuer URL itself returned HTTP 404, so IRSA stopped after creating the ServiceAccount.

![Step 21 issuer](../../screenshots/lab-07/21.1.png)
![Step 21 provider](../../screenshots/lab-07/21.2.png)
![Step 21 service account](../../screenshots/lab-07/21.3.png)
![Step 21 webhook](../../screenshots/lab-07/21.4.png)
![Step 21 verify](../../screenshots/lab-07/21verify.png)
*Provider ARN registered; no mutating webhook; usms-enrolment-sa created.*

### Step 22: Restart check

I recorded the cluster, namespace, Deployments and ConfigMaps, stopped and started Floci, then re-derived everything from list calls. The diff printed `PERSISTENCE PROVEN - identical before and after`. The k3s container kept running through the restart.

![Step 22 before](../../screenshots/lab-07/22.1.png)
![Step 22 restart](../../screenshots/lab-07/22.2.png)
![Step 22 after](../../screenshots/lab-07/22.3.png)
![Step 22 containers](../../screenshots/lab-07/22.4.png)
*Identical before and after; Floci restarted, the cluster container stayed up.*

### Step 23: Env file

Wrote configs/lab-07.env with 21 exports. The page's empty-value check and a `grep -E` version both reported all values populated, and lb_ports read 8081,8082.

![Step 23 env file](../../screenshots/lab-07/23.1.png)
![Step 23 values](../../screenshots/lab-07/23.2.png)
![Step 23 verify](../../screenshots/lab-07/23verify.png)
*21 exports, no empty values.*

### Step 24: Commit

`git status` showed nothing under outputs/, and the secret manifest was in outputs/ rather than manifests/. I made the commits myself in small parts (see the repository history).

### Section 8: Verification

Built verify-lab-07.sh exactly from Section 8.1. Its first run gave 29/1: the only failure was "no secret is tracked by git", because the course tracks outputs/.gitkeep. I changed only that line to ignore .gitkeep, and the result was **PASS=30 FAIL=0**. I also wrote the cleanup script (not run) and passed the smoke test.

![Verification first run](../../screenshots/lab-07/verification-first-run.png)
*First run exactly as written: 29/1, failing only the .gitkeep check.*

![Verification](../../screenshots/lab-07/verification.png)
*After the one-line fix: PASS=30 FAIL=0.*

![Cleanup script](../../screenshots/lab-07/cleanup-script.png)
*Cleanup script written and syntax checked, not run.*

![Smoke test](../../screenshots/lab-07/smoke-test.png)
*Three JSON documents and SMOKE TEST PASSED.*

### Exercise 1: A fourth microservice

![Exercise 1 apply](../../screenshots/lab-07/e1.1.png)
![Exercise 1 serve](../../screenshots/lab-07/e1.2.png)
*usms-timetable: four Deployments and Services, and JSON naming its pod.*

### Exercise 2: Route to it

![Exercise 2 roll](../../screenshots/lab-07/e2.1.png)
![Exercise 2 routes](../../screenshots/lab-07/e2.2.png)
*ConfigMap changed, rollout restart made revision 2, and three services answered through the gateway.*

### Exercise 3: Find the misconfiguration

![Exercise 3 symptoms](../../screenshots/lab-07/e3.1.png)
![Exercise 3 probe](../../screenshots/lab-07/e3.2.png)
![Exercise 3 fix](../../screenshots/lab-07/e3.3.png)
![Exercise 3 cleanup](../../screenshots/lab-07/e3.4.png)
*Selector v2 versus pods v1, and a probe returning 404; two one-line fixes gave two endpoints.*

### Exercise 4: Survive a node going away

![Exercise 4 apply](../../screenshots/lab-07/e4.1.png)
![Exercise 4 eviction](../../screenshots/lab-07/e4.2.png)
*Spread constraint and PDB applied; the second eviction was refused by the budget.*

### Exercise 5: Prepare for Lab 08

![Exercise 5 baseline](../../screenshots/lab-07/e5.1.png)
*Metrics API present; enrolment pods at 1m CPU, 2% of the 50m request.*

### Section 15 and 16: Clean up and prepare for Lab 08

Removed the Step 19 and Exercise 3 objects and re-ran verify (30/0). `floci snapshot save` failed with HTTP 400 on this build, so I used the page's fallback: I stopped Floci, archived ~/floci-data to ~/floci-data-lab-07.tar.gz (2.4 MB) and started it again. All the readiness checks passed: 39/0, 30/0, 21 exports, 50m and 8081,8082.

![Clean up](../../screenshots/lab-07/cleanup.png)
![Next lab prep](../../screenshots/lab-07/next-lab-prep.png)
*Clean up, verify 30/0, data archive and Lab 08 readiness checks.*

## 6. Results and Evidence

### 6.1 CLI / SDK Output

All CLI screenshots are shown with their steps in Section 5.

### 6.2 AWS Management Console Verification

Not applicable. The lab asked for no console view, so all verification was done through the AWS CLI and kubectl (Section 5).

## 7. Analysis and Discussion

### 7.1 Outcome

USMS now runs on an EKS cluster as four microservices (gateway, enrolment, results and the Exercise 1 timetable service) in namespace usms, reachable from each other by DNS name. Enrolment has a 50m CPU request, a PodDisruptionBudget and a dummy Secret, and the cluster keeps the `_lb_ports_` tag for Lab 08.

**Support path:** Path A. Floci 1.7.0 implements `aws eks` by running a real k3s container, so everything inside Kubernetes was observed, not simulated.

**Verification:** PASS=30 FAIL=0, after the planned one-line fix to the git hygiene check.

### 7.2 Errors and how they were resolved

1. **Cluster creation (14 Nov):** create-cluster timed out after 120 s while Floci pulled the k3s image, and the first status was FAILED. I retried with `--cli-read-timeout 0`, and describe-cluster then showed ACTIVE.
2. **Duplicate security group rule:** Floci accepted the same tcp/443 rule twice (real AWS returns InvalidPermission.Duplicate). Revoking by rule ID returned True but removed nothing, while revoking by protocol, port and CIDR removed both. I added one rule back. describe-security-group-rules still lists stale rows.
3. **k3s container would not start:** the container had exited on 25 Nov. On start, k3s stopped with "failed to find interface with specified node ip", because the stored node IP (172.17.0.4) no longer matched its new address (172.17.0.2). I copied a k3s config file with `disable-network-policy: true` into the container (templates/lab-07-k3s-config.yaml). No lab here uses NetworkPolicy. Floci still showed the cluster as ACTIVE the whole time.
4. **Protecting the other kubectl context:** update-kubeconfig would have changed the default context in ~/.kube/config, which another project uses, so I pointed KUBECONFIG at ~/.kube/usms-eks.config.
5. **Step 18 annotate:** annotating the Deployment metadata did not roll, as the page warned, so I used `rollout restart`.
6. **Step 19 commands:** `describe pod -l app=usms-results | tail -15` printed a healthy pod, so I described the Pending pod by name. `logs --previous` could not find the old container's log, but plain `logs` showed both lines.
7. **Step 22:** part 1 of the restart check recorded different objects from part 3, so I recorded the same objects (namespace, Deployments, ConfigMaps) on both sides.
8. **Verify script:** the "no secret is tracked by git" check matched outputs/.gitkeep (29/1). I changed only that line.
9. **Screenshots:** a long heredoc was garbled and one blank line was lost while my terminal driver typed it. I fixed the driver, and every manifest was checked against the page with diff. Two later captures reused names and overwrote three Step 8 images (the template, JSON check and assume-role); their real output is shown as code in Step 8.

### 7.3 Observed versus conceptual

**Observed:** IAM roles, policies and the SG; cluster and node group records with tags; the OIDC provider record; everything in Kubernetes (Deployments, ReplicaSets, Services, DNS, rolling updates, rollback, probes, scheduling failures, Secrets, the PDB refusing an eviction, metrics); persistence across a Floci restart.

**Conceptual only:**
- The node group: `usms-eks-nodes` says desired 2 and t3.small, but kubectl shows a single k3s node (fa729afce942) acting as both control plane and worker.
- The version: EKS says 1.30, while the node runs v1.34.1+k3s1.
- Trust policies: Floci never checked them.
- IRSA steps 3, 5 and 6: there is no webhook, and the issuer URL does not resolve.
- The `_lb_ports_` host ports: the k3s container publishes only 6502->6443.
- Spreading pods across nodes, which needs more than one node.

### 7.4 Your turn answers

**Step 3 (EKS versus ECS):** "EKS is just ECS with different names" is false because on EKS I run and patch the EC2 nodes of the data plane myself, while ECS on Fargate runs the data plane for me. It is nearly true because both have an AWS-run control plane I cannot log into, with the data plane billed separately as EC2 or Fargate. The full answer is in notes/lab-07-notes.md.

**Step 9 (version and issuer):** `1.30` and `https://oidc.eks.us-east-1.amazonaws.com/id/C9E15C17C7984E5A8F7E1C221E6E84B5`. The issuer is where the cluster publishes the keys that sign ServiceAccount tokens, so IAM can trust them for IRSA.

**Step 16 (delete a pod):** the ReplicaSet usms-enrolment-6965b8dbbb created the replacement (event SuccessfulCreate), not the Deployment. All twelve requests succeeded (8 and 4 across the two pods), without restarting the gateway.

**Step 18 (image roll):** two revisions were listed afterwards (2 and 3), because undo renumbered revision 1. The peak was three pods. With two replicas the default 25% rounds to surge 1 and unavailable 0, so the roll had the same shape as enrolment's 0/+1. The difference only appears at four or more replicas.

### 7.5 Exercises

**Exercise 1:** usms-timetable in one file with the lab's label scheme and requests; it answered `{"service":"usms-timetable","pod":"usms-timetable-cf6b9c8fb-vgvzs",...}`.

**Exercise 2:** The ConfigMap change applied as "configured" with the Deployment "unchanged". Only `rollout restart` fits when the template has not changed. The gateway moved to ReplicaSet 5f5fbfbf48 (revision 2), and one command fetched all three routes.

**Exercise 3:** Two faults: the Service selected version v2 while the pods were v1 (no endpoints), and the readiness probe hit /healthz, which plain nginx answers with 404 (pods 0/1). I fixed each with one line, which gave two endpoints, then deleted the objects.

**Exercise 4:** An advisory topology spread constraint keeps capacity off a single node where possible, and an enforced PodDisruptionBudget (minAvailable 1) keeps one pod during voluntary disruptions. With one node I showed the budget allowing one eviction and refusing the second ("Cannot evict pod as it would violate the pod's disruption budget"), while the service kept answering. The full reasoning is in labs/lab-07-eks/exercises.md.

**Exercise 5:**
- Baseline: 1m CPU per pod, 2% of the 50m request, from a working metrics API.
- USMSStudentDataReadWrite (on three roles) names arn:aws:s3:::usms-student-data and its `/*` objects, but that bucket does not exist in Floci now, which matters for Lab 10.
- The Lab 08 variables are listed in the notes.

### 7.6 Review questions

1. ACTIVE describes only the control plane; Pending means no node can run the pods. Two configurations cause this: nodes that never join (wrong node role trust or permissions), and requests no node can fit, like usms-toobig's 64 CPUs.
2. Swapped trust policies would make create-cluster fail on real AWS at Step 8 (EKS cannot assume the role), and nodes would fail to join at Step 10. Floci checked neither, so I would only notice on real AWS.
3. Readiness controls Service membership, and liveness controls restarts. A load-sensitive check on liveness restarts every pod during a slowdown. Exercise 3 showed a wrong readiness path leaving a Service with no endpoints.
4. Undo restores the pod template, not the ConfigMap, so the pods kept reading 1.1.0. Rollback is real for images and pod specs but not for configuration. Versioned, immutable ConfigMaps referenced from the template solve this.
5. maxUnavailable 0 keeps full capacity (user-facing enrolment), while the default trades capacity for speed (internal results publishing). At two replicas they behave the same. ECS with minimumHealthyPercent 100 from Lab 04 is closest to maxUnavailable 0.
6. A Secret is base64, not encryption: Step 17 decoded the token with one command. It keeps values out of images and out of describe, and can have its own RBAC. On real EKS I would use KMS envelope encryption, Secrets Manager and IRSA, and never commit the manifest.
7. For USMS I would choose ECS: a small team, one region and seasonal load, with Lab 06's scaling already working. EKS made networking, discovery and pod IAM my job, and its cluster state needed repair after a restart. It did give one portable declarative spec and in-cluster DNS discovery.

## 8. Reflection

1. **What I learned:** Kubernetes separates what I ask for (Deployment, Service) from the controllers that make it true (ReplicaSet, kube-proxy, CoreDNS), and most problems show up in `describe` Events, not in logs.
2. **Challenges:** the cluster container would not start after a long break, and Floci's security group API accepted duplicates. Both had to be diagnosed from logs and raw API output before I could continue.
3. **Real world application:** in-cluster DNS for service-to-service calls, maxUnavailable 0 plus a PodDisruptionBudget for user-facing services, and Secrets kept out of Git.
4. **Further exploration:** a multi-node cluster to test spreading and draining, KMS encryption of Secrets, and EKS Pod Identity as the successor to IRSA.

## 9. Conclusion

The objectives were achieved on Path A. The cluster, node group, roles and four microservices were built, and discovery, rolling updates, rollback and three failure modes were demonstrated. Persistence was proven across a Floci restart, and the verify script ended at **PASS=30 FAIL=0**. Floci's limits were real but narrow: one k3s node stands in for the node group, IRSA stops after the provider record, and the cluster container needed a manual repair after a long break.

I learned how a Kubernetes workload is put together from Deployments, ReplicaSets, Services and probes, why a rollback does not undo configuration, and how to diagnose Pending, ImagePullBackOff and CrashLoopBackOff from Events. I also learned to keep another project's kubectl context safe while working on this one.

Sources: [Amazon EKS User Guide](https://docs.aws.amazon.com/eks/latest/userguide/what-is-eks.html), [Connecting kubectl to EKS (create-kubeconfig)](https://docs.aws.amazon.com/eks/latest/userguide/create-kubeconfig.html), [AWS CLI reference: eks](https://awscli.amazonaws.com/v2/documentation/api/latest/reference/eks/index.html), [IAM roles for service accounts](https://docs.aws.amazon.com/eks/latest/userguide/iam-roles-for-service-accounts.html), [Kubernetes concepts](https://kubernetes.io/docs/concepts/), [Pod disruption budgets](https://kubernetes.io/docs/concepts/workloads/pods/disruptions/), [Official nginx image](https://hub.docker.com/_/nginx), [Lab 07 page](https://norbutlepcha25.github.io/dso303/Lab/Lab-07-EKS.html), [Floci Known Issues](https://norbutlepcha25.github.io/dso303/Lab/known-issues.html).

## 10. Appendix

Files: manifests/lab-07/ (00, 10, 20, 25, 30, 40, 60, 70), policies/trust-eks-*.json and usms-eks-*.json, templates/lab-07-create-cluster.json, lab-07-create-nodegroup.json and lab-07-k3s-config.yaml, configs/lab-07.env, scripts/utilities/verify-lab-07.sh and eks-support-probe.sh, scripts/cleanup/lab-07-cleanup.sh, notes/lab-07-notes.md, labs/lab-07-eks/exercises.md.
