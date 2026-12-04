#!/usr/bin/env bash
# For every CloudWatch alarm whose name begins usms-, print one JSON object with the
# alarm's configuration and what its metric actually did over the last 24 hours, so a
# threshold can be judged against data. Composite alarms have no metric: their metric
# fields are null and their rule is reported instead.
#
# Output: one JSON array on stdout and nothing else. Diagnostics go to stderr.
# Usage:  usms-threshold-report.sh [hours]          (default 24)
# Read-only: it changes nothing.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
# shellcheck disable=SC1091
source "$REPO_ROOT/configs/course.env" >/dev/null 2>&1 || true

HOURS="${1:-24}"
echo "threshold report: alarms named usms-*, last ${HOURS}h" >&2

ALARMS_JSON=$(aws cloudwatch describe-alarms --alarm-name-prefix usms- \
  --alarm-types MetricAlarm CompositeAlarm --output json)

python3 - "$HOURS" "$ALARMS_JSON" << 'PY'
import datetime
import json
import subprocess
import sys

hours = int(sys.argv[1])
found = json.loads(sys.argv[2])
end = datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0)
start = end - datetime.timedelta(hours=hours)


def stats(alarm):
    """min, avg, max and samples of the alarm's own metric over the window."""
    args = ["aws", "cloudwatch", "get-metric-statistics",
            "--namespace", alarm["Namespace"], "--metric-name", alarm["MetricName"],
            "--start-time", start.isoformat(), "--end-time", end.isoformat(),
            "--period", str(hours * 3600),
            "--statistics", "Minimum", "Average", "Maximum", "SampleCount",
            "--output", "json"]
    dims = alarm.get("Dimensions") or []
    if dims:                                   # the alarm's exact dimension set, or none
        args += ["--dimensions"] + ["Name=%s,Value=%s" % (d["Name"], d["Value"]) for d in dims]
    out = subprocess.run(args, capture_output=True, text=True)
    if out.returncode != 0:
        print("  %s: get-metric-statistics failed: %s" % (alarm["AlarmName"], out.stderr.strip()),
              file=sys.stderr)
        return None
    points = json.loads(out.stdout).get("Datapoints", [])
    if not points:
        return {"min": None, "avg": None, "max": None, "samples": 0}
    samples = sum(p["SampleCount"] for p in points)
    return {"min": min(p["Minimum"] for p in points),
            "avg": round(sum(p["Average"] * p["SampleCount"] for p in points) / samples, 3),
            "max": max(p["Maximum"] for p in points),
            "samples": samples}


def breached(alarm, observed):
    """Did any observation cross the threshold, by the alarm's own comparison?"""
    if not observed or observed["samples"] == 0:
        return False
    t, op = alarm["Threshold"], alarm["ComparisonOperator"]
    return {"GreaterThanThreshold": observed["max"] > t,
            "GreaterThanOrEqualToThreshold": observed["max"] >= t,
            "LessThanThreshold": observed["min"] < t,
            "LessThanOrEqualToThreshold": observed["min"] <= t}.get(op, False)


report = []
for alarm in found.get("MetricAlarms") or []:
    if "MetricName" not in alarm:              # metric-math alarms have no single metric
        print("  %s: no single metric, skipped" % alarm["AlarmName"], file=sys.stderr)
        continue
    observed = stats(alarm)
    report.append({
        "alarm": alarm["AlarmName"], "type": "metric",
        "namespace": alarm["Namespace"], "metric": alarm["MetricName"],
        "dimensions": {d["Name"]: d["Value"] for d in alarm.get("Dimensions") or []},
        "statistic": alarm.get("Statistic"), "period": alarm.get("Period"),
        "evaluation_periods": alarm.get("EvaluationPeriods"),
        "datapoints_to_alarm": alarm.get("DatapointsToAlarm"),
        "threshold": alarm.get("Threshold"), "operator": alarm.get("ComparisonOperator"),
        "missing_data": alarm.get("TreatMissingData"),
        "state": alarm.get("StateValue"),
        "observed": observed,
        "threshold_ever_breached": breached(alarm, observed),
    })
for alarm in found.get("CompositeAlarms") or []:
    report.append({
        "alarm": alarm["AlarmName"], "type": "composite", "rule": alarm.get("AlarmRule"),
        "namespace": None, "metric": None, "dimensions": None, "statistic": None,
        "period": None, "evaluation_periods": None, "datapoints_to_alarm": None,
        "threshold": None, "operator": None, "missing_data": None,
        "state": alarm.get("StateValue"), "observed": None, "threshold_ever_breached": None,
    })

print("  %d alarm(s) reported, %d composite" % (
    len(report), sum(r["type"] == "composite" for r in report)), file=sys.stderr)
print(json.dumps(report, indent=2))
PY
