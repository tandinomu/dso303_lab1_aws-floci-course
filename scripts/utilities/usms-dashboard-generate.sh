#!/usr/bin/env bash
# Generate templates/lab-13-dashboard.json (the usms-overview dashboard) from the
# account id in configs/lab-01.env and the region in configs/course.env, so the
# document holds no hand-typed account id or region. Re-runnable: it overwrites
# the template every time.
#
# Usage: usms-dashboard-generate.sh            writes the template and validates it
#        usms-dashboard-generate.sh --put      also calls put-dashboard
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
# shellcheck disable=SC1091
source "$REPO_ROOT/configs/course.env" >/dev/null
# shellcheck disable=SC1091
source "$REPO_ROOT/configs/lab-01.env" >/dev/null

: "${USMS_ACCOUNT_ID:?configs/lab-01.env must export USMS_ACCOUNT_ID}"
: "${AWS_REGION_COURSE:?configs/course.env must export AWS_REGION_COURSE}"
OUT=templates/lab-13-dashboard.json
ALARM_ARN="arn:aws:cloudwatch:${AWS_REGION_COURSE}:${USMS_ACCOUNT_ID}:alarm"

# Unquoted heredoc: every ${...} is substituted now, so the file holds values, not commands.
cat > "$OUT" << EOF
{
  "widgets": [
    {
      "type": "text",
      "x": 0, "y": 0, "width": 24, "height": 2,
      "properties": {
        "markdown": "# USMS - transcript delivery\nOwner: platform team · Runbook: notes/lab-13-runbook.md · Alarms page the composite alarm only."
      }
    },
    {
      "type": "metric",
      "x": 0, "y": 2, "width": 12, "height": 6,
      "properties": {
        "title": "Transcripts processed, by faculty",
        "region": "${AWS_REGION_COURSE}",
        "stat": "Sum",
        "period": 300,
        "view": "timeSeries",
        "stacked": false,
        "metrics": [
          [ "USMS/Application", "TranscriptsProcessed", "Faculty", "science", "Stage", "notify" ],
          [ "USMS/Application", "TranscriptsProcessed", "Faculty", "engineering", "Stage", "notify" ]
        ]
      }
    },
    {
      "type": "metric",
      "x": 12, "y": 2, "width": 12, "height": 6,
      "properties": {
        "title": "Notification latency - max and average",
        "region": "${AWS_REGION_COURSE}",
        "period": 60,
        "view": "timeSeries",
        "metrics": [
          [ "USMS/Application", "TranscriptLagSeconds", "Stage", "notify", { "stat": "Maximum", "label": "max" } ],
          [ "USMS/Application", "TranscriptLagSeconds", "Stage", "notify", { "stat": "Average", "label": "avg" } ]
        ],
        "annotations": {
          "horizontal": [
            { "label": "alarm threshold", "value": 2 }
          ]
        }
      }
    },
    {
      "type": "metric",
      "x": 0, "y": 8, "width": 8, "height": 4,
      "properties": {
        "title": "Notifications in the last 5 minutes",
        "region": "${AWS_REGION_COURSE}",
        "stat": "Sum",
        "period": 300,
        "view": "singleValue",
        "metrics": [
          [ "USMS/Application", "NotifyCount" ],
          [ "USMS/Application", "CentralErrorCount" ]
        ]
      }
    },
    {
      "type": "alarm",
      "x": 8, "y": 8, "width": 16, "height": 4,
      "properties": {
        "title": "Pipeline alarms",
        "alarms": [
          "${ALARM_ARN}:usms-transcript-pipeline-down",
          "${ALARM_ARN}:usms-transcript-lag-high",
          "${ALARM_ARN}:usms-notify-silence"
        ]
      }
    },
    {
      "type": "metric",
      "x": 0, "y": 12, "width": 24, "height": 6,
      "properties": {
        "title": "Central application errors - last 3 hours",
        "region": "${AWS_REGION_COURSE}",
        "stat": "Sum",
        "period": 300,
        "start": "-PT3H",
        "end": "P0D",
        "view": "timeSeries",
        "metrics": [
          [ "USMS/Application", "CentralErrorCount", { "label": "ERROR lines per 5 min" } ]
        ],
        "annotations": {
          "horizontal": [
            { "label": "proposed alarm threshold (not yet an alarm)", "value": 5 }
          ]
        }
      }
    }
  ]
}
EOF

python3 -m json.tool "$OUT" > /dev/null && echo "valid JSON: $OUT"

if [ "${1:-}" = "--put" ]; then
  aws cloudwatch put-dashboard --dashboard-name usms-overview \
    --dashboard-body "file://$OUT" --query 'DashboardValidationMessages' --output json
fi
