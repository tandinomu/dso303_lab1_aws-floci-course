#!/usr/bin/env bash
# Trace one release from the source archive to the running service, for an auditor.
# Every value in the output document comes from a command shown beside its output.
# Usage: usms-release-evidence.sh <pipeline-execution-id> [tag] [output.md]
# Read-only: it changes nothing in Floci, the registry or the repository.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
# shellcheck disable=SC1091
source "$REPO_ROOT/configs/course.env" >/dev/null 2>&1 || true

EXEC_ID="${1:?usage: usms-release-evidence.sh <pipeline-execution-id> [tag] [output.md]}"
TAG="${2:-r7}"
OUT="${3:-outputs/lab-12-release-evidence.md}"
PIPELINE="usms-enrolment-pipeline"
CLUSTER="usms-ecs-cluster"
SERVICE="usms-enrolment-svc"
REPO="usms-enrolment"
REGISTRY_API="http://localhost:5100"   # Floci's registry: ECR metadata does not see pushed images (Known Issue)

# run "<title>" "<command>": append the command and its real output to the document
run() {
  { printf '\n### %s\n\n```\n$ %s\n' "$1" "$2"; bash -c "$2" 2>&1; printf '```\n'; } >> "$OUT"
}

{
  echo "# Release evidence: enrolment service, tag $TAG"
  echo
  echo "Generated $(date -u +%Y-%m-%dT%H:%M:%SZ) by scripts/utilities/usms-release-evidence.sh. Every value below is the output of the command shown with it."
} > "$OUT"

run "1. S3 version ID of the source archive the execution fetched" \
  "aws codepipeline get-pipeline-execution --pipeline-name $PIPELINE --pipeline-execution-id $EXEC_ID --query 'pipelineExecution.artifactRevisions[0].[revisionSummary,revisionId]' --output text"
run "2. Pipeline execution ID and its result" \
  "aws codepipeline get-pipeline-execution --pipeline-name $PIPELINE --pipeline-execution-id $EXEC_ID --query 'pipelineExecution.[pipelineExecutionId,status,statusSummary]' --output text"
run "3. Build ID recorded by the Build action" \
  "aws codepipeline list-action-executions --pipeline-name $PIPELINE --filter pipelineExecutionId=$EXEC_ID --query 'actionExecutionDetails[].[stageName,actionName,status,output.executionResult.externalExecutionId]' --output text"
run "4. Image digest the tag resolves to in the registry, now" \
  "curl -sI -H 'Accept: application/vnd.docker.distribution.manifest.v2+json' $REGISTRY_API/v2/$REPO/manifests/$TAG | grep -i docker-content-digest"
run "4b. Digest ledger for this tag (outputs/lab-12-image-digest.txt)" \
  "grep '^$TAG ' outputs/lab-12-image-digest.txt"
run "5. Task definition revision that names the tag" \
  "aws ecs list-task-definitions --family-prefix usms-enrolment --query 'taskDefinitionArns[]' --output text | tr '\t' '\n' | while read -r a; do printf '%s  %s\n' \"\$a\" \"\$(aws ecs describe-task-definition --task-definition \"\$a\" --query 'taskDefinition.containerDefinitions[0].image' --output text)\"; done | grep ':$TAG\$'"
run "6. The service's current task definition" \
  "aws ecs describe-services --cluster $CLUSTER --services $SERVICE --query 'services[0].[taskDefinition,desiredCount,runningCount]' --output text"
run "7. Bytes actually running: image ID of each enrolment-api container, and the release it serves" \
  "for c in \$(docker ps --filter label=floci_namespace=floci-course --format '{{.Names}}' | grep enrolment-api); do printf '%s  %s  %s\n' \"\${c#floci-floci-course-ecs-}\" \"\$(docker inspect \"\$c\" --format '{{.Image}}')\" \"\$(docker exec \"\$c\" wget -qO- http://localhost/build-metadata.json | tr -d '\n ' | cut -c1-70)\"; done"
run "8. Registry digest of the image ID the containers run (repo digests of that local image)" \
  "for i in \$(docker ps --filter label=floci_namespace=floci-course --format '{{.Names}}' | grep enrolment-api | xargs -n1 docker inspect --format '{{.Image}}' | sort -u); do docker image inspect \"\$i\" --format '{{.Id}} {{join .RepoDigests \" \"}}'; done"

echo "written: $OUT ($(grep -c '^### ' "$OUT") evidence blocks)"
