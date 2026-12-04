## Lab 07 support path
Probed on 2026-11-14T11:37:11Z
PATH A  - use aws eks throughout


## Step 3 Your turn: EKS vs ECS comparison

A colleague says "EKS is just ECS with different names". One thing that makes this false is that on EKS you run and patch the EC2 instances in the data plane yourself, whereas ECS with Fargate runs the data plane for you with no instances to patch. One thing that makes it nearly true is that both have a control plane run by AWS that you cannot log into, and both charge per hour for the control plane, with the data plane billed separately as EC2 or Fargate.


## Step 9 Your turn: version and OIDC issuer

One command printed `1.30` and `https://oidc.eks.us-east-1.amazonaws.com/id/C9E15C17C7984E5A8F7E1C221E6E84B5`, so this build does publish an issuer URL, which is more than the lab expected. The OIDC issuer is the URL where the cluster publishes the public keys that sign its ServiceAccount tokens, so IAM can trust those tokens for IRSA.

## Step 16 Your turn: who replaced the pod

I deleted usms-enrolment-6965b8dbbb-r85d9. Three seconds later usms-enrolment-6965b8dbbb-stgct existed. Twelve requests through the gateway's /enrolment/ route all succeeded (8 sr8s6, 4 stgct) without restarting the gateway. The replacement was created by the ReplicaSet usms-enrolment-6965b8dbbb: the event `SuccessfulCreate replicaset/usms-enrolment-6965b8dbbb Created pod: usms-enrolment-6965b8dbbb-stgct` names it. The Deployment only owns the ReplicaSet and did nothing here.

## Step 18 Your turn: image roll and rollback of usms-results

`kubectl set image deployment/usms-results results=nginx:1.27` created ReplicaSet df545fcf. `kubectl rollout undo --to-revision=1` put the Deployment back on nginx:1.27-alpine (ReplicaSet 7fc784c47f again). Afterwards `kubectl rollout history` listed two revisions, 2 and 3: the undo re-numbered revision 1 as 3 instead of adding a fourth. The watch peaked at three pods (two old plus one new), and each old pod was only terminated after a new one was 1/1 Ready. With two replicas the default 25% rounds to maxSurge 1 and maxUnavailable 0, so in practice the shape matched usms-enrolment's explicit 0/+1. The difference only shows at four or more replicas, where 25% allows one pod to be unavailable.

## Step 20 - ECS and Kubernetes, compared with both running

| Question | ECS answer | Kubernetes answer |
| --- | --- | --- |
| What holds the container spec? | The task definition (usms-enrolment:2), a numbered, immutable revision | The pod template inside the Deployment (manifests/lab-07/20-enrolment.yaml) |
| What keeps N copies alive? | The ECS service scheduler (desired 2, running 2) | The ReplicaSet, owned by the Deployment (Step 16 showed it recreating a deleted pod) |
| What gives it a stable name? | The ALB target group and DNS name from Lab 05 (LB = 1) | The Service: a ClusterIP (10.43.131.85) plus the DNS name usms-enrolment.usms.svc.cluster.local |
| How does another service find it? | Through the load balancer's DNS name or listener rules | Through cluster DNS (CoreDNS at 10.43.0.10); kube-proxy spreads traffic to the endpoints |
| What does a rolling update create? | A new ECS deployment that points at a new task definition revision | A new ReplicaSet with a new pod-template hash (6965b8dbbb, then 7d8557c58d, then 558bbdff5c) |
| Where does rollback state live? | Older task definition revisions; I roll back by updating the service to one | Old ReplicaSets scaled to 0, kept up to revisionHistoryLimit 5, used by kubectl rollout undo |
| Which IAM role does the app code use? | The task role (usms-ecs-task-role) given to each task | The node role usms-eks-node-role for every pod on the node, unless IRSA maps a ServiceAccount to its own role |
| What would I have to change to move to another cloud? | Almost everything: task definitions, the service, the ALB and IAM are all ECS/AWS APIs | The manifests are portable; the IAM roles, VPC and subnets, node group and any load balancer annotations are not |

Two sentences: which one would I choose for USMS, and why.

For USMS as it is now (three small stateless services and a small team), I would choose ECS, because it needs no control plane to run or upgrade and Labs 04 to 06 already give it a load balancer and scaling. I would move to EKS only if USMS grew to many services or needed to be portable across clouds, where the shared Kubernetes manifests and tooling are worth the extra operating cost.

## Step 21: IRSA, which of the six steps this build completed

1. Issuer published: yes, as metadata only. describe-cluster returned https://oidc.eks.us-east-1.amazonaws.com/id/C9E15C17C7984E5A8F7E1C221E6E84B5, but the discovery document at that URL returned HTTP 404 because it is a Floci-made ID on the real AWS domain. STS could never fetch it.
2. Provider registered in IAM: yes. create-open-id-connect-provider returned arn:aws:iam::000000000000:oidc-provider/oidc.eks.us-east-1.amazonaws.com/id/C9E15C17C7984E5A8F7E1C221E6E84B5, and list-open-id-connect-providers shows it.
3. Web-identity role: not created; the lab stops before this.
4. ServiceAccount: usms-enrolment-sa created in usms, with no role annotation.
5. Webhook injection: not possible. `kubectl get mutatingwebhookconfigurations` printed "No resources found", so the k3s cluster has no pod identity webhook.
6. AssumeRoleWithWebIdentity from a pod: not possible without 5.

So steps 1 and 2 are Observed as API records, step 4 is Observed, and steps 3, 5 and 6 are Conceptual / Real AWS. For now, pods get AWS access only through the node role, which every pod on the node shares.

## Exercise 5 Part 3: what Lab 08 needs from configs/lab-07.env

- USMS_EKS_CLUSTER: names the cluster in every `aws eks` call and in the kubeconfig context.
- USMS_EKS_NODEGROUP: Lab 08 Step 10 changes this node group's scaling config, the data-plane half of scaling.
- USMS_EKS_NAMESPACE: every kubectl call targets `usms`.
- USMS_EKS_LB_PORTS: 8081,8082. Without the tag, Step 15 has no host port for a LoadBalancer Service. On this Floci 1.7.0 build the k3s container does not publish these ports (only 6502->6443), so Step 15 needs checking.
- USMS_EKS_ENDPOINT: https://localhost:6502, to confirm kubectl points at the right cluster after a restart.
- USMS_K8S_DEPLOY_ENROLMENT: the Deployment the HorizontalPodAutoscaler targets.
- USMS_K8S_DEPLOY_GATEWAY: the Deployment whose Service becomes a NodePort and then a LoadBalancer.
- USMS_K8S_CPU_REQUEST: 50m, to check the HPA's percentage arithmetic by hand (the baseline was 1m, 2%).
- USMS_K8S_SVC_GATEWAY: the Service Lab 08 changes from ClusterIP to NodePort or LoadBalancer.

The other twelve (ARNs, role and policy ARNs, the SG, status, version and the remaining names) are for checking and cleanup, not for scaling. Not in the env file: kubectl needs `export KUBECONFIG=~/.kube/usms-eks.config`, because I kept the EKS context out of ~/.kube/config to protect the other project's context.

## Section 14: Review questions

1. ACTIVE but every pod Pending. ACTIVE describes only the control plane: the API server, etcd and scheduler answer. Pending means the data plane has nowhere to run the pods. Both can be true together. Two configurations that cause it: a node group whose nodes never joined (wrong node role trust, or a node role missing the CNI and ECR permissions so the kubelet cannot register), and pods whose requests no node can fit (Step 19's usms-toobig asked for 64 CPUs and got FailedScheduling: 0/1 nodes are available: Insufficient cpu, Insufficient memory). A nodeSelector or taint with no matching node does the same.
2. Swapping the trust policies would make the cluster role trust ec2.amazonaws.com and the node role trust eks.amazonaws.com. On real AWS, Step 8's create-cluster fails at once, because EKS cannot assume a role that does not trust eks.amazonaws.com. If that were fixed, Step 10's nodes would launch but fail to join, so the node group would never become ACTIVE. Floci did not check trust at all (Step 6 and Step 10 returned ACTIVE regardless), so I would only have noticed on real AWS.
3. Readiness versus liveness. Readiness decides whether a pod is in the Service's endpoints; liveness decides whether the kubelet kills and restarts the container. If a check that depends on a database or on load is wired to liveness, a slow database makes every pod restart at the same moment, turning a slowdown into an outage. Exercise 3 showed the other half: a readiness probe on a path the image does not serve (/healthz on plain nginx, HTTP 404) left both pods Running but 0/1, so the Service had no endpoints even after the selector was fixed.
4. After the rollback the pod still said 1.1.0 because `rollout undo` restores only the pod template. APP_VERSION came from the ConfigMap usms-app-config, which was still at 1.1.0. So "Kubernetes rollback is not really a rollback" is fair for configuration and wrong for the image and pod spec, which did revert. The fix is to version configuration with the workload: give each ConfigMap a new name per release (or a hash suffix, as kustomize's configMapGenerator does) and reference it from the template, so rolling the template back also rolls back the configuration.
5. With two replicas, maxUnavailable 0 / maxSurge 1 (usms-enrolment) always keeps two ready pods and adds a third during the roll. The default 25%/25% rounds to surge 1 / unavailable 0 at two replicas, so my Step 18 watch showed the same three-pod peak. The difference appears at four or more replicas, where 25% lets one pod go away. maxUnavailable 0 suits a user-facing API such as enrolment during registration week. The default suits a batch-like or internal service such as results publishing, where a brief dip is acceptable and faster rolls matter. Lab 04's ECS service used minimumHealthyPercent 100 / maximumPercent 200, which is the same idea as maxUnavailable 0.
6. A Secret is base64-encoded, not encrypted: in Step 17 one `kubectl get secret ... | base64 -d` printed floci-dummy-token-not-a-real-secret. A Secret keeps the value out of the image and out of `kubectl describe`, and can have separate RBAC. It gives no confidentiality in Git or, without etcd encryption, at rest. I moved the generated manifest to outputs/ (git-ignored) instead of committing it. On real EKS I would turn on KMS envelope encryption for Secrets, keep the values in Secrets Manager or SSM Parameter Store, and fetch them with IRSA or Pod Identity (or the Secrets Store CSI driver), so no manifest ever holds the value.
7. For USMS I would choose ECS. It is a small team in one region, quiet for eight months and busy for two, so there is no control plane to run or upgrade, and Lab 06 already scales it with Application Auto Scaling. This lab made several things harder than Lab 04: networking and discovery became my job (DNS names, Services, proxy_pass ordering), the cluster's runtime state lived in a container that had to be repaired after a restart, and IAM for pods (IRSA) stopped at step 4 of 6. Kubernetes did give me something ECS could not: one portable, declarative spec for all four services, plus in-cluster DNS service discovery without a load balancer per service.
