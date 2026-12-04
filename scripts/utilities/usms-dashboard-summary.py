#!/usr/bin/env python3
"""Terminal summary of a CloudWatch dashboard document.

This Floci build rejects put-dashboard, get-dashboard and list-dashboards
(UnsupportedOperation), so the Known Issues substitute for Lab 13 is a terminal
summary. This script reads the dashboard JSON from disk, runs the same layout
checks as Lab 13 Step 22's verify (widget count, types, grid width, overlap),
then prints each widget with the live values it would show, read from Floci with
the AWS CLI (get-metric-statistics for metric widgets, describe-alarms for alarm
widgets).

It is not CloudWatch rendering: nothing validates the widgets the way the
service does, and the values are a single window, not a refreshing graph.

Usage: usms-dashboard-summary.py [dashboard.json] [minutes]
"""
import datetime
import json
import subprocess
import sys

PATH = sys.argv[1] if len(sys.argv) > 1 else "templates/lab-13-dashboard.json"
MINUTES = int(sys.argv[2]) if len(sys.argv) > 2 else 60


def aws(*args):
    out = subprocess.run(["aws", *args, "--output", "json"], capture_output=True, text=True)
    if out.returncode != 0:
        return None
    return json.loads(out.stdout or "null")


def layout(body):
    widgets = body["widgets"]
    print("widgets     :", len(widgets))
    print("types       :", ", ".join(sorted({w["type"] for w in widgets})))
    print("grid width  :", max(w["x"] + w["width"] for w in widgets))
    boxes = [(w["x"], w["y"], w["x"] + w["width"], w["y"] + w["height"]) for w in widgets]
    overlap = any(a[0] < b[2] and b[0] < a[2] and a[1] < b[3] and b[1] < a[3]
                  for i, a in enumerate(boxes) for b in boxes[i + 1:])
    print("overlapping :", overlap)


def metric_line(spec, default_stat, period, start, end):
    options = spec[-1] if isinstance(spec[-1], dict) else {}
    parts = [p for p in spec if not isinstance(p, dict)]
    namespace, name, dims = parts[0], parts[1], parts[2:]
    stat = options.get("stat", default_stat)
    args = ["cloudwatch", "get-metric-statistics", "--namespace", namespace,
            "--metric-name", name, "--start-time", start, "--end-time", end,
            "--period", str(period), "--statistics", stat]
    if dims:
        args += ["--dimensions"] + ["Name=%s,Value=%s" % (dims[i], dims[i + 1])
                                    for i in range(0, len(dims), 2)]
    result = aws(*args)
    points = sorted((result or {}).get("Datapoints", []), key=lambda d: d["Timestamp"])
    label = options.get("label") or ",".join("%s=%s" % (dims[i], dims[i + 1])
                                             for i in range(0, len(dims), 2)) or "(no dimensions)"
    values = [round(p[stat], 2) for p in points]
    summary = "no data points" if not values else "%d point(s), latest %s, max %s" % (
        len(values), values[-1], max(values))
    print("    %-32s %-8s %s" % ("%s %s" % (name, label), stat, summary))


def main():
    body = json.load(open(PATH))
    now = datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0)
    start = (now - datetime.timedelta(minutes=MINUTES)).strftime("%Y-%m-%dT%H:%M:%SZ")
    end = now.strftime("%Y-%m-%dT%H:%M:%SZ")
    print("dashboard document: %s (terminal summary - put-dashboard unsupported on this build)" % PATH)
    layout(body)
    print("window      : last %d minutes, %s .. %s\n" % (MINUTES, start, end))
    for w in sorted(body["widgets"], key=lambda w: (w["y"], w["x"])):
        p = w["properties"]
        where = "[x=%d y=%d %dx%d]" % (w["x"], w["y"], w["width"], w["height"])
        if w["type"] == "text":
            print("TEXT   %s %s" % (where, p["markdown"].splitlines()[0]))
        elif w["type"] == "metric":
            print("METRIC %s %s (%s)" % (where, p.get("title", ""), p.get("view", "timeSeries")))
            for spec in p["metrics"]:
                metric_line(spec, p.get("stat", "Average"), p.get("period", 300), start, end)
            for h in p.get("annotations", {}).get("horizontal", []):
                print("    threshold line: %s = %s" % (h.get("label", ""), h["value"]))
        elif w["type"] == "alarm":
            print("ALARM  %s %s" % (where, p.get("title", "")))
            names = [a.split(":alarm:")[-1] for a in p["alarms"]]
            found = aws("cloudwatch", "describe-alarms", "--alarm-names", *names) or {}
            states = {a["AlarmName"]: a["StateValue"] for a in found.get("MetricAlarms", [])}
            states.update({a["AlarmName"]: a["StateValue"] for a in found.get("CompositeAlarms") or []})
            for n in names:
                print("    %-32s %s" % (n, states.get(n, "NOT FOUND (not created on this build)")))
        print()


if __name__ == "__main__":
    main()
