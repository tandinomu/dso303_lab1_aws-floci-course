## Lab 07 support path
Probed on 2026-11-14T11:37:11Z
PATH A  - use aws eks throughout


## Step 3 Your turn: EKS vs ECS comparison

A colleague says "EKS is just ECS with different names". One thing that makes this false is that on EKS you run and patch the EC2 instances in the data plane yourself, whereas ECS with Fargate runs the data plane for you with no instances to patch. One thing that makes it nearly true is that both have a control plane run by AWS that you cannot log into, and both charge per hour for the control plane, with the data plane billed separately as EC2 or Fargate.

