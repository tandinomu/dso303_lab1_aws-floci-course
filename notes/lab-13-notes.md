# Lab 13 notes: centralised logging and monitoring with CloudWatch and X-Ray

**Support on this build (Floci 1.7.0, 5 Dec):**
- **Worked:** log groups, streams, events, retention and tag-resource; custom metrics with dimensions; metric alarms with set-alarm-state; Lambda versions, aliases and TracingConfig.
- **UnsupportedOperation:** test-metric-filter, put/describe-metric-filters, put-composite-alarm, describe-alarm-history, put/get/list-dashboards, and every X-Ray call.
- **Accepted but wrong:** Logs Insights `start-query` is accepted but ignores `filter`, `parse` and `stats`.
- **Not stored:** TreatMissingData, DatapointsToAlarm and Unit on alarms.
- **Versions:** every Lambda qualifier runs `$LATEST`.

I used the Known Issues substitutes for each and labelled them.

## Step 7 Your turn: a line no filter should match

I wrote `health-check ok path=/healthz status=200 latency_ms=3` to the same stream, with a timestamp after the four `USMS_EVENT` lines. `rejectedLogEventsInfo` was `null`. Because my first attempt at the four events failed (the page's shorthand cannot carry JSON messages, so I resent them as a JSON file), the stream holds the health-check line twice: once before the four events and once after. That makes 6 rows, not 5. Neither health-check line contains `USMS_EVENT` or `ERROR`, so no Step 9 filter would count them, and that is the point of sending them.

## Step 8 Your turn: a pattern for the ERROR line

`test-metric-filter` is unsupported here, so I tested patterns with `scripts/utilities/usms-filter-test.py`, which applies the documented text-pattern rules locally, against the four real Step 7 messages.
- `ERROR` matched exactly one of the four (the `transcript.failed` line). It **also matched** the false-positive line `USMS_EVENT {"event":"transcript.processed","reason":"no ERROR here"}`, because a text term matches anywhere in the message, including inside a JSON string value.
- `"ERROR USMS_EVENT"` (a quoted phrase) matched the one ERROR line and not the false positive, because the phrase only occurs when ERROR is the prefix.

**Would I accept the false positive in production?** Not for a paging metric. Any free-text field (a reason, a student-entered note, a file name) containing the word ERROR would raise the error count. I would anchor on the structure, as in the quoted phrase, or better, publish an explicit `"level":"error"` field and use the JSON dialect once the lines are pure JSON.

One caveat I observed: Floci's own `filter-log-events --filter-pattern '"ERROR USMS_EVENT"'` returned 0 events, although the documented semantics say 1. So Floci's server-side pattern engine does not handle a quoted phrase the way the documentation describes, and the page's `ERROR` pattern is the one that works on this build.

## Step 10 Your turn: what defaultValue does

With period 300:
- A 15-minute window ending at `2026-12-04T21:18:49Z`, before my upload, returned **`"Datapoints": []`**.
- A window including the upload returned one point, Sum 2.0, SampleCount 1.0.

An **empty Datapoints list** means nothing was published in that window at all. A **list full of zeroes** means a filter with `defaultValue=0` was running and published 0 for each quiet period. **My build produced the empty list.** No filter exists here (put-metric-filter is unsupported), so `defaultValue` never ran, and the only point is the one I published by hand, labelled as synthetic in the support probe. On real AWS, the filter's `defaultValue=0` would have filled the quiet window with zeroes. That difference is what decides whether Step 19's silence alarm sees "0" or "missing".

## Step 13 Your turn: roll back, confirm, roll forward

I pointed `live` at version 1, invoked through the alias, pointed it back at the instrumented version (3 on this build, because version 2 already existed from Lab 10's drill), and invoked again. `list-versions-by-function` showed `$LATEST`, 1, 2 and 3 throughout, and nothing was deleted.

**The payload did not change shape.** Both invocations returned `trace_id` and `seconds`, and both logged `usms-transcript-notifier v2:` in stream `[$LATEST]`. `get-function --qualifier 1` and `--qualifier 3` both report Version `$LATEST` with the same CodeSha256 and size. Floci does not snapshot code per version; every qualifier runs `$LATEST`. So on this build the rollback moved only the pointer: the alias update itself worked, but the behaviour it is supposed to switch was not observable.

**How long a real rollback takes:** one `update-alias` call. On real AWS the next invocation runs version 1, so the rollback takes seconds, and nothing about the bucket notification or the resource policy changes, because both name the alias. Lab 10 Step 11 described the Lambda@Edge rollback as much slower: a new version has to be associated with the distribution and **replicated to every edge location**, which takes minutes, and old replicas can serve the previous version in the meantime. A regional alias swap is effectively instant; an edge rollback is a distribution deployment.

## Exercises (full answers are in the lab report, section 7.5)

1. `put-metric-filter` with `[marker="USMS_EVENT", payload, seconds]` and `metricValue=$seconds` is unsupported. I changed the emitter to append the seconds as a third token, and `scripts/utilities/usms-log-extract.py` applied that pattern to the real events and published `TranscriptSecondsFromLogs`: values 1.25 and 0.75 for runs 1.25 and 0.75.
2. `scripts/utilities/usms-dashboard-generate.sh` writes the dashboard from `USMS_ACCOUNT_ID` and `AWS_REGION_COURSE` (0 literals in the script), with a sixth widget (CentralErrorCount over 3 hours with a threshold line). Six widgets, no overlaps, checked locally. `put-dashboard` is unsupported. verify-lab-13 now expects 6 widgets.
3. `scripts/utilities/usms-threshold-report.sh`: 3 alarms. Lag-high's threshold was breached (maximum 3.1 > 2). `usms-enrolment-queue-high` had no data at all in 24 hours. There is no composite object, because none can be created here.
4. `notes/lab-13-observability-plan.md` (about 1650 words).
5. `scripts/utilities/usms-alerting-readiness.sh` wrote the draft (not applied), the latency baseline (18 observations, maximum 3.1 s) and the readiness file. Validation reported the composite as MISSING rather than hiding it.

## Section 14 review questions

**1. "We have logs, so we do not need metrics."**
- *Cost of asking:* a metric is a pre-aggregated number, so asking "how many transcripts per minute over the last month" is cheap: CloudWatch reads a few thousand stored data points. Answering it from logs means scanning every event in the month, which costs per GB scanned and takes time. Step 23 showed that the local alternative ships every event across the network.
- *Alarming:* an alarm evaluates a metric every period at almost no cost, and can treat *missing* data as a breach. A log search cannot alarm on something that never happened, because it only finds lines that exist.
- *When they are right:* when the question is about one specific event rather than a rate (who downloaded transcript X), or a question nobody anticipated, where a metric would have to have been designed in advance.

**2. Metric filter versus direct publication.**
- *Retroactivity:* neither is retroactive. A filter only counts events ingested after it exists; direct publication only counts what the code published.
- *Cost:* the filter costs nothing in the code but one billed metric per filter. Direct publication costs an API call per data point from the code.
- *Adding a measurement:* with a filter, change the filter (if the value is already in the log line). With direct publication, change and redeploy the code.
- *Code that is not yours:* a filter is the only option, because it works on whatever the code already logs.
- *My choice:* for "how many transcript downloads happened" I would use a **filter**, because every download already logs a line, and counting lines needs no code change. For "how long the render took" I would publish **directly**, because the timing is measured inside the code with full precision and belongs with that code. Extracting it from a log line (Exercise 1) depends on the line's format staying exactly the same.

**3. notBreaching on lag, breaching on silence.**
- *Breaching on the lag alarm:* every quiet night with no uploads would page someone at 3 a.m. for latency that does not exist.
- *notBreaching on the silence alarm:* it would turn the alarm off at precisely the moment it exists for, because a stopped pipeline publishes nothing, and nothing would count as fine.
- *The incident only the second catches:* the S3 notification is removed (for example, a later `put-bucket-notification-configuration` replaces the document, which Section 3 warns about). Uploads succeed, the notifier is never invoked, no latency is published, the lag alarm stays OK, and only the silence alarm moves to ALARM after 15 minutes.
- *What the dashboard would show:* empty graphs and a green alarm widget for the lag alarm. That is the registrar's "all green because the graphs were empty".

**4. Dimension versus annotation.**
- *What each is:* a metric dimension is part of a metric's identity, used to aggregate and alarm on, and every distinct value creates a new billed metric. Cardinality must stay small, and you can only ask "the number for this value over time". An X-Ray annotation is indexed for *searching traces* (`annotation.x = "y"`), costs nothing extra per distinct value, and returns the individual traces that match.
- *Placing the four examples:*
  - *Faculty:* a **dimension**, because there are about 8 values and we alarm and graph per faculty. It can also be an annotation.
  - *Student id:* an **annotation** (and a log field), never a dimension. At 30 000 values it would create 30 000 metrics, while finding one student's trace is exactly what annotations are for.
  - *Origin HTTP status:* the `http.response.status` field of the downstream segment, which X-Ray classifies as ok, error or fault. For a metric, a status *class* (2xx, 4xx, 5xx) is a sensible dimension with 3 to 5 values.
  - *Renderer name:* an **annotation**, or metadata if nobody will search by it. As a dimension it only makes sense if there are a handful of renderers and we want a per-renderer latency graph.

**5. Version 3 for a configuration change.**
- *Why it needed its own version:* a version freezes code **and** configuration (Lab 10 Step 11). TracingConfig is configuration, so setting it to Active changed only `$LATEST`.
- *If the alias had stayed on version 2:* the bucket notification invokes `live`, so every real invocation would still have run version 2's PassThrough configuration, untraced, while `get-function-configuration` on `$LATEST` reported Active. The configuration would look correct and the traffic would not be traced. Publishing a new version and moving the alias is what made the change reach the traffic.
- *On this build:* every qualifier runs `$LATEST`, so this freezing is not observable here. That is exactly why I trust the documented model, not the emulator, for this answer.

**6. What a forced ALARM proves.**
- *What it proves:* the alarm exists, is addressable by name, accepts a state transition with a reason, and reads the new state back. On a build with history, it also proves the history records it.
- *What it does not prove:* that the metric, statistic, period, dimensions and unit match what is published, or that the threshold would ever be crossed by real data. Floci never evaluates the alarm (my threshold report shows lag-high's metric reached 3.1 > 2 while the alarm stayed OK).
- *The equivalent test on real AWS:* real AWS re-evaluates on the next period, so a forced ALARM that drops back to OK, or a real perturbation (slow transcripts that drive the metric over the threshold), proves the whole chain from metric to state to action.
- *Why test what happens after:* the action (SNS, runbook, on-call phone) is where incidents are actually lost. A command that succeeded is not evidence that the page reached anyone, just as `put-metric-data` returning nothing was not evidence that the data landed (Step 11's verify).
