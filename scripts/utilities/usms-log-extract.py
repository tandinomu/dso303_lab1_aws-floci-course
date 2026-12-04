#!/usr/bin/env python3
"""Apply a space-delimited metric filter to real log events, locally.

Lab 13 Exercise 1 asks for a metric filter whose metricValue is a value taken from
the log line. This Floci build rejects put-metric-filter and test-metric-filter
(UnsupportedOperation), so, as Known Issues directs, the extraction is done
explicitly: this script reads the events from the log group with filter-log-events,
applies the space-delimited pattern the filter would use, and prints the value
CloudWatch would have published for each matching event. With --publish it then
publishes those values with put-metric-data, each at its event's timestamp.

Pattern support (the subset this exercise needs):
  [name1="literal", name2, name3]   fields split on single spaces; a field with
                                    ="literal" must equal it; the event must have
                                    exactly as many fields as the pattern.

Usage:
  usms-log-extract.py <log-group> '<pattern>' <value-field> [--publish METRIC]
"""
import json
import re
import subprocess
import sys


def aws(*args):
    out = subprocess.run(["aws", *args, "--output", "json"], capture_output=True, text=True)
    if out.returncode != 0:
        sys.exit(out.stderr.strip())
    return json.loads(out.stdout or "null")


def parse_pattern(pattern):
    body = pattern.strip()
    if not (body.startswith("[") and body.endswith("]")):
        sys.exit("only space-delimited patterns [a, b=\"x\", ...] are supported")
    fields = []
    for part in body[1:-1].split(","):
        m = re.fullmatch(r'\s*([A-Za-z_][A-Za-z0-9_]*)\s*(?:=\s*"([^"]*)")?\s*', part)
        if not m:
            sys.exit("cannot parse pattern field: %r" % part)
        fields.append((m.group(1), m.group(2)))
    return fields


def match(fields, message):
    tokens = message.split(" ")
    if len(tokens) != len(fields):
        return None
    values = {}
    for (name, literal), token in zip(fields, tokens):
        if literal is not None and token != literal:
            return None
        values[name] = token
    return values


def main():
    args = sys.argv[1:]
    publish = None
    if "--publish" in args:
        i = args.index("--publish")
        publish = args[i + 1]
        del args[i:i + 2]
    if len(args) != 3:
        sys.exit(__doc__)
    group, pattern, value_field = args
    fields = parse_pattern(pattern)
    if value_field not in {f for f, _ in fields}:
        sys.exit("value field %r is not in the pattern" % value_field)

    events = aws("logs", "filter-log-events", "--log-group-name", group,
                 "--filter-pattern", "USMS_EVENT")["events"]
    hits = []
    for e in events:
        values = match(fields, e["message"])
        if values is None:
            continue
        try:
            value = float(values[value_field])
        except ValueError:
            continue
        hits.append((e["timestamp"], value))

    print("pattern %s on %s: %d of %d USMS_EVENT events match (local extraction, not an installed filter)"
          % (pattern, group, len(hits), len(events)))
    for ts, value in hits:
        print("  %d  $%s = %s" % (ts, value_field, value))

    if publish and hits:
        data = [{"MetricName": publish, "Value": v, "Unit": "Seconds",
                 "Timestamp": ts / 1000.0} for ts, v in hits]
        subprocess.run(["aws", "cloudwatch", "put-metric-data", "--namespace", "USMS/Application",
                        "--metric-data", json.dumps(data)], check=True)
        print("published %d data point(s) as USMS/Application %s" % (len(data), publish))


if __name__ == "__main__":
    main()
