# Lab 07 Exercises

## Exercise 1: a fourth microservice (usms-timetable)

File: `manifests/lab-07/70-timetable.yaml` (ConfigMap, Deployment, Service in one file; labels app, project, tier; requests cpu 50m, memory 32Mi; readiness probe on /healthz; ClusterIP on port 80).

```
$ kubectl apply --dry-run=client -f manifests/lab-07/70-timetable.yaml
configmap/usms-timetable-conf created (dry run)
deployment.apps/usms-timetable created (dry run)
service/usms-timetable created (dry run)
$ kubectl apply -f manifests/lab-07/70-timetable.yaml
...
deployment "usms-timetable" successfully rolled out
$ kubectl run usms-curl --rm -it --restart=Never --image=busybox:1.36 -- wget -qO- http://usms-timetable.usms.svc.cluster.local/
{"service":"usms-timetable","pod":"usms-timetable-cf6b9c8fb-vgvzs","campus":"rtc","version":"1.0.0"}
```

`kubectl get deploy,svc -n usms` listed four Deployments and four Services.

## Exercise 2: route /timetable/ through the gateway

I added a `location /timetable/` block (proxy_pass to usms-timetable.usms.svc.cluster.local/) to the ConfigMap in `manifests/lab-07/40-gateway.yaml`, and added "/timetable/" to the root route list. `kubectl apply` reported `configmap/usms-gateway-conf configured` and `deployment.apps/usms-gateway unchanged`. The pod template had not changed, so I used `kubectl rollout restart deployment/usms-gateway`: the gateway moved from ReplicaSet 58854c9ffd to 5f5fbfbf48, and the rollout history went from revision 1 to revisions 1 and 2. A single busybox command fetched /enrolment/, /results/ and /timetable/ through the gateway and got three JSON answers from three different services.

## Exercise 3: find the misconfiguration

Commands in order, and what each showed:

1. `kubectl get endpoints usms-broken` → `<none>`: the Service had no endpoints.
2. `kubectl get pods -l app=usms-broken --show-labels` → both pods `0/1 Running`, labels `app=usms-broken,version=v1`.
3. `kubectl get svc usms-broken -o jsonpath='{.spec.selector}'` → `{"app":"usms-broken","version":"v2"}`. **Fault 1:** the Service selects version v2, but the pods are v1.
4. `kubectl describe pod <pod>` Events → `Readiness probe failed: HTTP probe failed with statuscode: 404`, and `wget` to the pod IP's /healthz → `HTTP/1.1 404 Not Found`. **Fault 2:** plain nginx serves nothing at /healthz, so the pods never become Ready and could not be endpoints even with the right selector.

Diagnosis: the Service selector asks for a label the pods do not have, and the readiness probe checks a path the image does not serve. Fix: one line each, `version: v2` → `version: v1` in the Service and `path: /healthz` → `path: /` in the probe (diff showed exactly lines 25 and 37). After re-applying: `usms-broken   10.42.0.44:80,10.42.0.45:80`. I then deleted usms-broken.

## Exercise 4: survive a node going away

Changes: a `topologySpreadConstraints` entry in `manifests/lab-07/20-enrolment.yaml` (maxSkew 1, topologyKey kubernetes.io/hostname, whenUnsatisfiable ScheduleAnyway), and a new object `manifests/lab-07/25-enrolment-pdb.yaml` (PodDisruptionBudget usms-enrolment-pdb, minAvailable 1).

Justification:

1. **Not all capacity on one node:** the topology spread constraint asks the scheduler to keep the difference in usms-enrolment pods between nodes at no more than 1. I chose ScheduleAnyway (advisory) rather than DoNotSchedule because on a cluster that is short of nodes a pod should still run somewhere; an unschedulable replica protects nothing. podAntiAffinity (required) would be the stricter alternative, but it would leave a replica Pending on this one-node cluster.
2. **Never below one healthy pod during a voluntary disruption:** the PodDisruptionBudget with minAvailable 1 is enforced by the eviction API, which `kubectl drain` uses. With two ready pods it allows one disruption at a time; the second has to wait until the replacement is Ready.
3. **Which node each pod is on, from the cluster:** `kubectl get pods -l app=usms-enrolment -o wide` (NODE column), and the pod itself reports `"node":"${NODE_NAME}"` through the downward API.

This cluster has only one schedulable node (fa729afce942), so I could not spread pods or drain a node without taking the whole service down. On a two-node cluster I would have run the Section 8.1 smoke test in a loop while running `kubectl drain <node> --ignore-daemonsets`, and shown the pods landing on the other node with no failed request. What the cluster did allow, I demonstrated with the eviction API directly: evicting the first pod was allowed, and evicting the second right after was refused with `Error from server (TooManyRequests): Cannot evict pod as it would violate the pod's disruption budget.` (ALLOWED DISRUPTIONS 0). The service kept answering throughout, and 15 seconds later two pods were Ready again.

## Exercise 5: prepare what Lab 08 needs

Part 1 (`outputs/lab-07-cpu-baseline.txt`): the metrics API exists (`kubectl get --raw /apis/metrics.k8s.io/v1beta1` returned an APIResourceList), and `kubectl top` worked:

```
usms-enrolment-7cb7979bb-47f94  cpu=1m  = 2% of 50m  mem=8Mi
usms-enrolment-7cb7979bb-vqlh6  cpu=1m  = 2% of 50m  mem=8Mi
```

Part 2 (`outputs/lab-07-lab06-readiness.txt`, copied to `outputs/lab-07-lab08-readiness.txt`), read from the policy document:

```
policy ARN: arn:aws:iam::000000000000:policy/USMSStudentDataReadWrite
roles carrying it: usms-ec2-app-role  usms-ecs-task-role  usms-eks-node-role
default version: v1
resource: arn:aws:s3:::usms-student-data
resource: arn:aws:s3:::usms-student-data/*
bucket ARN: arn:aws:s3:::usms-student-data
bucket usms-student-data exists: NO
```

The bucket ARN (for ListBucket) and the object ARN `/*` (for Get/PutObject) are separate entries. The bucket named in the policy does not exist in Floci now, which Lab 10 will need to deal with.

Part 3 is in `notes/lab-07-notes.md` under "Exercise 5 Part 3". Both outputs files are git-ignored (`.gitignore:8:outputs/*`).
