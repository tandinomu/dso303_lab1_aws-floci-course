#!/usr/bin/env bash
# Lab 13 Exercise 5: prepare, but do not apply, the alarm actions a future alerting lab
# will attach, and record everything that lab needs to know. Re-runnable; writes only
# to outputs/ (git-ignored):
#   outputs/lab-13-alarm-actions-draft.json   one proposed action per Lab 13 alarm
#   outputs/lab-13-latency-baseline.json      TranscriptLagSeconds observed this session
#   outputs/lab-13-alerting-readiness.txt     the handover summary
# It never calls put-metric-alarm: --alarm-actions is a replace operation.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
# shellcheck disable=SC1091
source "$REPO_ROOT/configs/course.env" >/dev/null
# shellcheck disable=SC1091
source "$REPO_ROOT/configs/lab-01.env" >/dev/null
# shellcheck disable=SC1091
source "$REPO_ROOT/configs/lab-13.env" >/dev/null

: "${USMS_ACCOUNT_ID:?configs/lab-01.env must export USMS_ACCOUNT_ID}"
REGION="${AWS_REGION_COURSE:-us-east-1}"
LAG="$USMS_ALARM_LAG_HIGH"; SILENCE="$USMS_ALARM_NOTIFY_SILENCE"; COMP="$USMS_ALARM_COMPOSITE"
DRAFT=outputs/lab-13-alarm-actions-draft.json
BASELINE=outputs/lab-13-latency-baseline.json
READY=outputs/lab-13-alerting-readiness.txt
SESSION_START="${1:-$(date -u +%Y-%m-%dT00:00:00Z)}"

# --- 1. the draft, built from the account id, never a literal ----------------------
python3 - "$USMS_ACCOUNT_ID" "$REGION" "$LAG" "$SILENCE" "$COMP" > "$DRAFT" << 'PY'
import json, sys
account, region, lag, silence, comp = sys.argv[1:]
topic = lambda name: "arn:aws:sns:%s:%s:usms-%s" % (region, account, name)
print(json.dumps({"apply_in": "a future alerting lab - describe, merge, put; never put with only the action",
  "actions": [
    {"alarm": comp, "meaning": "the transcript pipeline is failing or silent - one incident",
     "urgency": "page", "alarm_actions": [topic("oncall-page")], "ok_actions": [topic("oncall-page")]},
    {"alarm": lag, "meaning": "notification latency above 2 s for 2 of 3 minutes",
     "urgency": "ticket", "alarm_actions": [topic("platform-tickets")], "ok_actions": [],
     "note": "child of the composite: --no-actions-enabled for paging once the composite pages"},
    {"alarm": silence, "meaning": "no transcript notifications for 15 minutes",
     "urgency": "ticket", "alarm_actions": [topic("platform-tickets")], "ok_actions": [],
     "note": "child of the composite: --no-actions-enabled for paging once the composite pages"}]},
  indent=2))
PY

# --- 2. validate it: alarms exist, ARNs well formed; report, do not fix -------------
VALIDATION=$(python3 - "$DRAFT" << 'PY'
import json, re, subprocess, sys
draft = json.load(open(sys.argv[1]))
names = [a["alarm"] for a in draft["actions"]]
found = json.loads(subprocess.run(
    ["aws", "cloudwatch", "describe-alarms", "--alarm-names", *names,
     "--alarm-types", "MetricAlarm", "CompositeAlarm", "--output", "json"],
    capture_output=True, text=True, check=True).stdout)
exist = {a["AlarmName"]: a.get("AlarmActions", [])
         for kind in ("MetricAlarms", "CompositeAlarms") for a in (found.get(kind) or [])}
arn = re.compile(r"arn:aws:sns:[a-z0-9-]+:[0-9]{12}:[A-Za-z0-9_-]+")
for a in draft["actions"]:
    ok_arns = all(arn.fullmatch(x) for x in a["alarm_actions"] + a["ok_actions"])
    if a["alarm"] in exist:
        print("%-32s exists      ARNs %s  current AlarmActions=%s" % (
            a["alarm"], "well formed" if ok_arns else "MALFORMED", json.dumps(exist[a["alarm"]])))
    else:
        print("%-32s MISSING     ARNs %s  (not created on this build - reported, not fixed)" % (
            a["alarm"], "well formed" if ok_arns else "MALFORMED"))
PY
)

# --- 3. latency baseline from this session's real data points ----------------------
aws cloudwatch get-metric-statistics --namespace USMS/Application \
  --metric-name TranscriptLagSeconds --dimensions Name=Stage,Value=notify \
  --start-time "$SESSION_START" --end-time "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  --period 60 --statistics SampleCount Minimum Average Maximum --output json > "$BASELINE"
MAX_LAG=$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1]))["Datapoints"]; print(max((p["Maximum"] for p in d), default="none"))' "$BASELINE")
SAMPLES=$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1]))["Datapoints"]; print(int(sum(p["SampleCount"] for p in d)))' "$BASELINE")

# --- 4. the readiness file -----------------------------------------------------------
{
  echo "Lab 13 alerting readiness - generated $(date -u +%Y-%m-%dT%H:%M:%SZ) by scripts/utilities/usms-alerting-readiness.sh"
  echo
  echo "== alarms and missing-data policy (as stored by this build) =="
  aws cloudwatch describe-alarms --alarm-names "$LAG" "$SILENCE" \
    --query 'MetricAlarms[].[AlarmName,TreatMissingData,StateValue]' --output text
  echo "intended: $LAG notBreaching, $SILENCE breaching (this build does not store TreatMissingData)"
  echo
  echo "== composite =="
  echo "rule (intended): ALARM(\"$LAG\") OR ALARM(\"$SILENCE\")"
  echo "stored: $(aws cloudwatch describe-alarms --alarm-names "$COMP" --alarm-types CompositeAlarm --query 'CompositeAlarms[0].AlarmRule' --output text 2>&1 | tail -1)"
  echo
  echo "== namespace and metrics =="
  echo "namespace: $USMS_METRIC_NAMESPACE"
  echo "metrics:   $USMS_METRIC_NOTIFY_COUNT $USMS_METRIC_ERROR_COUNT $USMS_METRIC_PROCESSED $USMS_METRIC_LAG $USMS_METRIC_EDGE_DENY"
  echo
  echo "== notifier =="
  echo "alias live -> $(aws lambda get-alias --function-name usms-transcript-notifier --name live --query FunctionVersion --output text), tracing $(aws lambda get-function-configuration --function-name usms-transcript-notifier --qualifier live --query TracingConfig.Mode --output text)"
  echo
  echo "== build support =="
  echo "X-Ray: $USMS_XRAY_SUPPORTED   Insights: $USMS_INSIGHTS_SUPPORTED (start-query accepted but ignores filter/parse/stats)"
  echo
  echo "== draft validation ($DRAFT, NOT applied) =="
  echo "$VALIDATION"
  echo
  echo "== latency baseline ($BASELINE) =="
  echo "observations since $SESSION_START: $SAMPLES, observed maximum TranscriptLagSeconds: $MAX_LAG s"
} > "$READY"

cat "$READY"
