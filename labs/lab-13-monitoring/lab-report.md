# Lab 13: Centralised Logging and Monitoring with CloudWatch and X-Ray on Floci

## 1. Aim / Objective

To give USMS one telemetry pipeline in three layers over the system built in Labs 01 to 12. The aims were:
- inventory the logs and alarms that already existed and set retention on every USMS log group;
- write structured log events, test and deploy metric filters, and publish custom metrics with dimensions;
- grant telemetry permissions, instrument and trace `usms-transcript-notifier`, and build X-Ray segments, subsegments, annotations and a sampling rule by hand;
- create a threshold alarm, an absence alarm and a composite alarm, prove one fires, and build the `usms-overview` dashboard;
- prove everything survives a restart, and record honestly which features I observed and which I only recorded.

## 2. Introduction

**CloudWatch Logs** stores timestamped events in log streams inside log groups. A group is the unit of retention and access control. **CloudWatch metrics** are numeric time series identified by namespace, name and the complete set of dimensions. A **metric filter** turns matching log lines into metric data points, and an **alarm** watches a metric and holds a state (OK, ALARM or INSUFFICIENT_DATA). Its missing-data setting decides whether silence counts as healthy or as a breach. A **composite alarm** combines alarms into one incident, and a **dashboard** is a JSON document of widgets. **X-Ray** joins the segments of one request by trace id, so a trace can say where inside a request the time went.

On Floci 1.7.0 this was the lab where the emulator did least. What worked:
- log groups, retention, events and tagging;
- custom metrics with dimensions;
- metric alarms and forced state changes;
- Lambda versions, aliases and TracingConfig.

What did not:
- metric filters, `test-metric-filter`, composite alarms, alarm history and dashboards all returned `UnsupportedOperation`;
- every X-Ray call was an unknown operation;
- Logs Insights accepted queries but ignored their filter, parse and stats clauses;
- alarms did not store their missing-data setting.

I followed the Known Issues page's substitute for each feature and labelled every substitute as such.

## 3. Use Case

1. The registrar should find out in minutes, not hours, that transcripts have stopped being delivered. That needs an alarm on an *absence*.
2. When a transcript is slow, the platform team should see which hop (S3, render, metric call) took the time.
3. Every structured application event from any tier should land in one log group, kept for a known time instead of forever.
4. A future alerting lab should be able to attach notifications to named alarms without redesigning them.

## 4. System Architecture / Design

```
 usms-student-data (Lab 10) --ObjectCreated--> usms-transcript-notifier:live -> 4 (v3 instrumented, v4 + Active tracing)
                                                        | print() USMS_NOTIFY / USMS_SUMMARY     | put_metric_data
   usms-emit-telemetry.sh  (log + metric + trace id)    v                                        v
 LOGS  /usms/central/application 30d (NEW)   /usms/ecs/enrolment 30d   /aws/lambda/usms-* 14d     (never-expire before)
   |  metric filters usms-notify-count / usms-central-errors -> UnsupportedOperation; substitute: published directly
   v
 METRICS  USMS/Application: NotifyCount, CentralErrorCount, TranscriptsProcessed {Faculty,Stage} + total {},
          TranscriptLagSeconds {Stage}, EdgeDenyCount {Stage}, TranscriptSecondsFromLogs (Exercise 1)
   |                                   |
 usms-transcript-lag-high (Max > 2)   usms-notify-silence (Sum < 1, missing = breaching)
   +-------------- OR ----------------+--> usms-transcript-pipeline-down: unsupported; evaluated locally
 usms-overview dashboard: unsupported; templates/lab-13-dashboard.json + terminal summary
 TRACES  templates/lab-13-segment-{parent,subsegments,downstream}.json + sampling rule: X-Ray unavailable; validated locally
 USMSObservabilityWrite (logs on /usms/* and /aws/lambda/usms-*:*, PutMetricData in USMS/Application only, xray:Put*)
   attached to usms-lambda-exec-role and usms-ec2-app-role
```

**Data flow:**
- An upload under `transcripts/` invokes the notifier through `live`.
- The notifier writes a `USMS_NOTIFY` line and a `USMS_SUMMARY` line carrying a trace id, and publishes `TranscriptsProcessed` and `TranscriptLagSeconds` into `USMS/Application`.
- The two alarms watch those metrics, and the composite would turn either of them into one page.
- A trace id carried in every log line is the join key between the three signals.

## 5. Implementation Procedure, with Results and Evidence

I ran every step on 5 Dec on Floci 1.7.0. The instrumented handler lives in `labs/lab-13-cloudwatch-xray/transcript-notifier-v2/` as the page says. This report is the lab's whole write-up: I created no README or exercises file in that folder. Every unsupported feature and its substitute is listed in `outputs/lab-13-support-probe.txt`.

### Step 1: Start the environment and prove a new terminal can find it

Floci was up and `verify-lab-10.sh` gave **PASS=51 FAIL=0**. This repository's `floci-storage-check.sh` prints no PASS total; all of its checks were `[ok]` with no `[FAIL]` (Compose project `floci-course`, `FLOCI_STORAGE_MODE=hybrid`, bind mount `~/floci-data`).

```
==> Floci is up at http://localhost:4566
PASS=51  FAIL=0
```
*Floci up, and Lab 10's verification still clean before this lab changes the notifier.*

### Step 2: Source every lab environment file that exists

All twelve env files were sourced, and whoami confirmed account 000000000000.

```
bucket       : usms-student-data
notifier     : usms-transcript-notifier
notifier log : /aws/lambda/usms-transcript-notifier
lambda role  : arn:aws:iam::000000000000:role/usms-lambda-exec-role
account id   : 000000000000
```
*The five values the lab needs. The role variable holds an ARN, which mattered in Step 12.*

### Step 3: Create this lab's directories

```
labs/lab-13-cloudwatch-xray/transcript-notifier-v2/
project/checkpoint-01/
source tree ready
```
*The handler directory and the project checkpoint directory.*

### Step 4: Find out what this Floci build supports

| Supported | Unsupported |
|---|---|
| describe-log-groups | the metric-filter API |
| list-metrics | Insights (`describe-queries`) |
| describe-alarms | dashboards |
| Lambda | both X-Ray calls |

This decided the path for Steps 9, 15 to 18, 22 and 23.

![Step 4](../../screenshots/lab-13/4.png)
*The support probe, saved to outputs/lab-13-support-probe.txt.*

### Step 5: Inventory the monitoring I already had

There were 10 log groups, all with 0 stored bytes on this build:
- every USMS group except `/usms/ecs/enrolment` was on never-expire (`None`); that group was already on 7 days;
- groups I never created by hand: Lambda's own, CodeBuild's, `/ecs/usms-enrolment` and `/aws/ecr/registry`;
- a `/aws/lambda/wine-inference-dev` group that is not USMS and that I left alone.

There were five alarms (Lab 06's `usms-enrolment-queue-high`, OK, and four target-tracking alarms from Lab 06), three namespaces (`USMS/Enrolment` and two probe namespaces), and `list-dashboards` was unsupported.

![Step 5](../../screenshots/lab-13/5.png)
*Log groups with retention None, the alarms from Lab 06, the namespaces, and dashboards unsupported.*

### Step 6: Create the central log group and set retention on everything

`/usms/central/application` was created with 30 days. The `set_retention` function then set:
- 30 days on `/usms/ecs/enrolment`;
- 14 days on the notifier and both edge groups (both edge groups exist on this build).

`tag-resource` succeeded. No group starting `/usms/` or `/aws/lambda/usms-` is left on None.

![Step 6](../../screenshots/lab-13/6.png)
*Retention set on five USMS groups; the remaining None rows belong to CodeBuild, ECR, the Floci UI and a non-USMS function.*

### Step 7: Write log events, with millisecond timestamps

The page's `put-log-events` failed **client-side**: AWS CLI v2's shorthand parser stops at the double quote inside a JSON message (`ParamValidation: Expected: ',', received: '"'`). I wrote the same four messages, with the same millisecond offsets, to `outputs/lab-13-log-events.json` and sent them with `file://`. `rejectedLogEventsInfo` was `null`, and `filter-log-events` returned them in timestamp order with the payloads intact.

![Step 7](../../screenshots/lab-13/7.png)
*The page's shorthand form rejected by the CLI before any request was sent.*

![Step 7, events](../../screenshots/lab-13/7.2.png)
*The same four events sent as JSON: null rejected, read back in order (the health-check line above them is my first Your-turn attempt).*

### Step 7 Your turn: a line no filter should match

I wrote `health-check ok path=/healthz status=200 latency_ms=3` after the four events: `null` again, and the group now holds 6 rows (the health-check line twice, because I first sent it before fixing Step 7).

![Step 7 Your turn](../../screenshots/lab-13/7%28yourturn%29.png)
*Six rows: four USMS_EVENT lines between two non-matching health-check lines.*

### Step 8: Test a filter pattern before deploying it

`test-metric-filter` returned `UnsupportedOperation`. As a local substitute I wrote `scripts/utilities/usms-filter-test.py`, which applies the documented text-pattern rules (case-sensitive terms, quoted phrases, `?` and `-`). Against Lab 10's four real line shapes, `USMS_NOTIFY` matched exactly message 1, and `usms_notify` matched nothing.

![Step 8](../../screenshots/lab-13/8.png)
*test-metric-filter unsupported on this build.*

![Step 8, substitute](../../screenshots/lab-13/8.2.png)
*The local tester: one match, message 1; the lower-case pattern matches nothing.*

### Step 8 Your turn: a pattern for the ERROR line

Against my four Step 7 messages:
- `ERROR` matched only the `transcript.failed` line, but it also matched the false positive `... "reason":"no ERROR here"`;
- `"ERROR USMS_EVENT"` matched the ERROR line and not the false positive.

![Step 8 Your turn](../../screenshots/lab-13/8%28yourturn%29.png)
*ERROR catches the false positive; the quoted phrase does not.*

### Step 9: Deploy two metric filters

Both `put-metric-filter` calls and `describe-metric-filters` returned `UnsupportedOperation` (Known Issue). Server-side `filter-log-events` with the same patterns found the ERROR line (1). The quoted phrase found 0 on Floci, although the documented semantics give 1.

![Step 9](../../screenshots/lab-13/9.png)
*Metric filters unsupported; the patterns tried directly against the central group.*

### Step 10: Prove the filter end to end

`templates/lab-10-s3-event.json` did not exist, because Lab 10's S3 delivery worked and its fallback was never needed. I wrote it from Lab 10 Step 21's own text first. The upload invoked the notifier through S3, and the direct invoke returned `FunctionError` None. Two `USMS_NOTIFY` lines appeared (the probe object and the synthetic key), but `NotifyCount` had **no data points**, since no filter exists. Following the page's limitation box, I published `NotifyCount=2` by hand, recorded it as synthetic in the support probe, and read back Sum 2.0.

![Step 10](../../screenshots/lab-13/10.png)
*Upload and invoke; the USMS_NOTIFY line written; get-metric-statistics empty.*

![Step 10, substitute](../../screenshots/lab-13/10.2.png)
*Two USMS_NOTIFY lines, 0 filter data points, then the labelled manual value read back.*

### Step 10 Your turn: what defaultValue does

With period 300, a window ending before the upload returned `"Datapoints": []`, and a window including it returned one point (Sum 2.0).

![Step 10 Your turn](../../screenshots/lab-13/10%28yourturn%29.png)
*An empty list before the upload, one point after it.*

### Step 11: Publish custom metrics, and meet dimensions

I published one point with dimensions `{Faculty, Stage}`, one with none (the total), and a JSON batch of four. `list-metrics` shows `TranscriptsProcessed` both with `Faculty,Stage` and with `(none)`. The two `TranscriptLagSeconds` observations aggregated to **SampleCount 2.0, Sum 2.33, Average 1.165, Maximum 1.91**, exactly the page's numbers. I recomputed the window first, because Step 10's had ended before the publish.

![Step 11](../../screenshots/lab-13/11.png)
*Five metrics, the total published separately, and two observations aggregated in one period.*

### Step 12: Give the roles permission to emit telemetry

`USMSObservabilityWrite` was created with three statements:
- WriteApplicationLogs, on `/usms/*:*` and `/aws/lambda/usms-*:*`;
- PublishCustomMetricsInOurNamespaceOnly, with a `cloudwatch:namespace` condition;
- SendTraces.

The page's attach loop failed with `NoSuchEntity`, because `configs/lab-01.env` and `lab-10.env` export the roles as **ARNs** and the loop passes them as `--role-name`. I re-ran it with `${role##*/}`, and the policy is now attached beside `USMSLambdaBasic` and `USMSStudentDataReadWrite`.

![Step 12](../../screenshots/lab-13/12.png)
*Policy v1 with three statements; the attach loop rejected because it passes ARNs.*

![Step 12, attached](../../screenshots/lab-13/12.2.png)
*Attached to both roles using the role names.*

### Step 13: Instrument the notifier and repoint the alias

`notifier.py` (v2) compiled and was zipped (4744 bytes), and `update-function-code` and the environment update succeeded. `publish-version` returned **3**, not 2, because version 2 already existed from Lab 10's roll-forward drill. `live` now points to 3. The invocation returned `trace_id` and `seconds`. `LogResult` was `None` (as in Lab 10, so the base64 decode printed garbage), so I read the `USMS_SUMMARY` line from the log group instead. The trace id is the request id, because there is no `_X_AMZN_TRACE_ID` locally.

![Step 13](../../screenshots/lab-13/13.png)
*v2 code deployed, version 3 published, live moved to 3.*

![Step 13, invoke](../../screenshots/lab-13/13.2.png)
*The payload carries trace_id and seconds; LogResult is None on this build.*

![Step 13, log](../../screenshots/lab-13/13.3.png)
*live -> 3, and the v2 handler's lines in the log group, each carrying its trace id.*

### Step 13 Your turn: roll back, confirm, roll forward

`live` moved 3 → 1 → 3 and the alias ARN never changed. However, **both invocations returned the v2 payload**, and both logged `v2:` in stream `[$LATEST]`. `get-function` for qualifiers 1 and 3 reports Version `$LATEST` with the same CodeSha256. Floci does not keep code per version; every qualifier runs `$LATEST`. The rollback moved the pointer correctly, but its effect could not be observed.

![Step 13 Your turn](../../screenshots/lab-13/13%28yourturn%29.png)
*Alias moved back and forward; both payloads still have trace_id; versions $LATEST, 1, 2 and 3 kept.*

![Step 13 Your turn, cause](../../screenshots/lab-13/13%28yourturn%29.2.png)
*Versions 1 and 3 report the same code hash; every invocation ran in [$LATEST].*

### Step 14: Turn on active tracing

TracingConfig became Active, version **4** was published, and `live` moved to 4. The page's verify passes the role ARN as `--role-name` again; with the role name it prints 1 (the policy is attached).

![Step 14](../../screenshots/lab-13/14.png)
*Active tracing, version 4, live -> 4, and the observability policy present on the Lambda role.*

### Step 15: The X-Ray data model, and the first segment

The parent segment document is valid: name `usms-transcript-notifier`, a 16-hex id, trace id `1-6b132fe4-…` with the epoch second embedded, 120 ms, four annotations and metadata. The ids were appended to `outputs/lab-13-trace-ids.txt`. `put-trace-segments` failed with `UnknownOperationException: POST /TraceSegments`: no X-Ray on this build (Known Issue).

![Step 15](../../screenshots/lab-13/15.png)
*The segment document and its ids; X-Ray rejects the call.*

### Step 16: Subsegments, a downstream service, and reading a trace back

Both documents are valid JSON. Sending them, `get-trace-summaries` and `batch-get-traces` all failed as unknown operations. The page's structural validation printed **10 ok and an empty errors list**: one trace id, 16-hex ids, a shared segment id, the downstream naming the parent, ordered times, three subsegments inside the parent's window, scalar annotations, and an http status.

![Step 16](../../screenshots/lab-13/16.png)
*Three documents built; sending and reading back are unknown operations.*

![Step 16, validation](../../screenshots/lab-13/16.2.png)
*Structural validation: ten checks ok, no errors.*

### Step 17: Search by annotation, the service graph, and the emitter

Both annotation searches and `get-service-graph` were unknown operations. The emitter **as written** produced no log line and wrote its metrics to the wrong namespace:
- its shorthand `--log-events` hit the same ParamValidation error as Step 7;
- `NAMESPACE="${USMS_METRIC_NAMESPACE:-USMS/Application}"` picked up `USMS/Enrolment` from `configs/lab-06.env`, which uses the same variable name.

I fixed both in the script (events as JSON, namespace set explicitly) and re-ran the three runs. Each now printed log ok, metric ok `USMS/Application` and trace SKIPPED. The last trace id appears both in the log line and in the IDs file, which is the join.

![Step 17](../../screenshots/lab-13/17.png)
*Annotation search and service graph unsupported.*

![Step 17, emitter as written](../../screenshots/lab-13/17.2.png)
*The page's emitter: log rejected by the CLI, metrics sent to USMS/Enrolment.*

![Step 17, fixed emitter](../../screenshots/lab-13/17.3.png)
*After the fix: log and metric ok, trace skipped; 7 ID lines and 7 USMS_EVENT events; the trace id joins the log line and the IDs file.*

### Step 18: Decide what gets traced

`templates/lab-13-sampling-rule.json` is valid (priority 1000, reservoir 2, rate 0.10, every required field). `create-sampling-rule` and `get-sampling-rules` were unknown operations, so the document is the deliverable.

![Step 18](../../screenshots/lab-13/18.png)
*The sampling rule document validated; X-Ray unavailable.*

### Step 19: Two alarms, one watching for an absence

Both alarms were created and are INSUFFICIENT_DATA, with Maximum > 2.0 and Sum < 1.0. The **Missing column reads None for both**: Floci does not store `TreatMissingData`, `DatapointsToAlarm` or `Unit`. So the step's key point, notBreaching against breaching, exists only in my commands.

![Step 19](../../screenshots/lab-13/19.png)
*Both alarms stored; missing-data policy not stored by this build.*

### Step 20: Prove an alarm by making it fire

`set-alarm-state` moved `usms-transcript-lag-high` to ALARM with my reason, and back to OK. `describe-alarm-history` was unsupported, so I used the Known Issues substitute, successive `describe-alarms` snapshots:

```
2026-12-04T21:31:34 OK
2026-12-04T21:31:35 ALARM
2026-12-04T21:31:37 OK
```

![Step 20](../../screenshots/lab-13/20.png)
*ALARM with the reason read back; alarm history unsupported; restored to OK.*

![Step 20, snapshots](../../screenshots/lab-13/20.2.png)
*Snapshot substitute for history: OK, ALARM, OK, saved to outputs/lab-13-alarm-history.json.*

### Step 21: Combine them into one incident

`put-composite-alarm` was unsupported, and `describe-alarms --alarm-types CompositeAlarm` returned null. As Known Issues directs, I evaluated the exact rule string locally against the two real child states read from `describe-alarms`:

| Children | Composite |
|---|---|
| both OK | OK |
| `usms-notify-silence` forced to ALARM | ALARM |
| silence restored | OK |

`student-fallback-demo.py observability` printed `lag_high=True, OR=True` on its own sample.

![Step 21](../../screenshots/lab-13/21.png)
*Composite alarms unsupported on this build.*

![Step 21, local evaluation](../../screenshots/lab-13/21.2.png)
*The rule evaluated against real child states, OK -> ALARM -> OK, and the course demo.*

### Step 22: Build the dashboard

`templates/lab-13-dashboard.json` is valid JSON. `put-dashboard`, `list-dashboards` and `get-dashboard` were unsupported. (My first capture showed a Python traceback from piping the empty `get-dashboard` into the overlap check, which hid the errors, so I retook it.) The Known Issues substitute is a terminal summary, so I wrote `scripts/utilities/usms-dashboard-summary.py`:
- **5 widgets**, types alarm, metric and text, grid width 24, no overlap;
- every widget filled with live values.

The summary shows `TranscriptLagSeconds` max 3.1, above the threshold line at 2, while `usms-transcript-lag-high` is OK: Floci never evaluates alarms.

![Step 22](../../screenshots/lab-13/22.png)
*Valid document; put, list and get dashboard unsupported.*

![Step 22, terminal summary](../../screenshots/lab-13/22.2.png)
*The dashboard as a terminal summary: layout checks, then each widget's real values.*

### Step 23: Query the logs

Step 4's probe said Insights was unsupported, but `start-query` was accepted. `get-query-results` returned status Complete with **9 rows: every event in the group**, including the health-check lines, with only `@timestamp`, `@message` and `@ptr`. The filter, parse and stats were ignored, so the by-faculty table was None/None. The page's `filter-log-events` path counted **science 4, engineering 3**: the Step 7 lines plus the three emitter runs.

![Step 23](../../screenshots/lab-13/23.png)
*The local aggregation path: science 4, engineering 3; retention 30.*

![Step 23, Insights](../../screenshots/lab-13/23.2.png)
*Insights on this build: Complete, 9 rows, fields only @timestamp/@message/@ptr, so the stats table is empty.*

### Step 24: Restart Floci and read everything back

The page's inventory (log groups and retention, metrics, alarms and states, notifier) was **identical** before and after `floci-down.sh` and `floci-up.sh` ("CONFIGURATION IDENTICAL"). TranscriptsProcessed data points read before=1, after=1. My extra checks were also identical:
- alias `live` -> 4;
- 9 central events;
- both role attachments;
- policy v1;
- the lag alarm's definition.

I archived the data to `~/floci-data-lab-13.tar.gz` (48 MB) while Floci was stopped (`floci snapshot` is not available), and repeated the archive at the end of the lab.

![Restart](../../screenshots/lab-13/restart.png)
*The inventory before the restart (unsupported sections print errors to the terminal, not to the file).*

![Restart, after](../../screenshots/lab-13/restart.2.png)
*CONFIGURATION IDENTICAL, metric data points 1 and 1, and the extra checks identical.*

### Step 25: Write configs/lab-13.env

```
28
all values populated
sources cleanly
export USMS_NOTIFIER_VERSION_INSTRUMENTED=3
export USMS_NOTIFIER_VERSION_TRACED=4
export USMS_NOTIFIER_ALIAS_VERSION=4
export USMS_NOTIFIER_TRACING_MODE=Active
export USMS_XRAY_SUPPORTED=no
export USMS_XRAY_LAST_TRACE_ID=1-6b1330c3-0cf6609a145ea57bef4887d2
export USMS_INSIGHTS_SUPPORTED=no
```
*28 exports, none empty; the capability flags record what this build supported.*

### Step 26: Check what Git sees

`git status --short` showed the expected Lab 13 files, and no outputs/ path, zip or root `.env`. `outputs/lab-13-notifier-v2.zip` is ignored by `.gitignore:8:outputs/*`. The `__pycache__` that `py_compile` created stays out of the commit, because I add `notifier.py` by name. I did not commit; the commit commands are given separately.

### Section 8: Verification

I wrote `verify-lab-13.sh` exactly as the page gives it. It scored **PASS=34 FAIL=15**. Three failures were script bugs, which I fixed (one line each):
- `metric_dims`'s `|| NONE` applied to the whole projection instead of each metric. The total exists (`list-metrics` shows `Dimensions []`), so I moved the `||` inside a per-element list.
- `role_has_obs` passed the role ARNs from the env files as `--role-name`; it now uses `${1##*/}`.
- "no secret is tracked" matched `outputs/.gitkeep`, the same bug as in Labs 09 to 12.

Final score: **PASS=38 FAIL=11**. All 11 failures are Known Issues:
- 3 metric-filter checks;
- 2 TreatMissingData checks (not stored);
- 2 composite-alarm checks;
- 4 dashboard checks.

The cleanup script was written and not run.

![Verification, first run](../../screenshots/lab-13/verification-first-run.png)
*As written: 34/15.*

![Verification](../../screenshots/lab-13/verification.png)
*After the three script fixes: environment, log layer, metric filters, metrics and IAM.*

![Verification, continued](../../screenshots/lab-13/verification.2.png)
*Notifier, alarms, dashboard, X-Ray documents and Git hygiene: PASS=38 FAIL=11.*

### Exercise 1: Extract a value instead of counting events

`put-metric-filter` with the text-dialect pattern `[marker="USMS_EVENT", payload, seconds]` and `metricValue=$seconds` was unsupported. I changed the emitter to append the seconds as a third space-delimited token after the compact JSON. Then `scripts/utilities/usms-log-extract.py` applied that pattern to the real events and published `TranscriptSecondsFromLogs` at each event's timestamp. Two fresh runs (1.25 and 0.75) gave 2 of 9 matches with exactly those values, read back as SampleCount 2, Min 0.75, Max 1.25.

![Exercise 1](../../screenshots/lab-13/e1.png)
*Filter unsupported; positional extraction applied locally; the published values match the command line.*

### Exercise 2: Make the dashboard portable and add a widget

`scripts/utilities/usms-dashboard-generate.sh` writes the template from `USMS_ACCOUNT_ID` and `AWS_REGION_COURSE` with an unquoted heredoc. The script contains 0 literal account ids or regions. It adds a sixth widget (CentralErrorCount over the last 3 hours with a threshold line). The summary shows 6 widgets and no overlap. `put-dashboard` was unsupported, and I changed verify-lab-13 to expect 6 widgets.

![Exercise 2](../../screenshots/lab-13/e2.png)
*Generated, valid, 6 widgets, no overlaps; put-dashboard unsupported, so the dashboard checks still fail.*

### Exercise 3: Are these thresholds defensible?

`scripts/utilities/usms-threshold-report.sh`, run from `/tmp`, printed valid JSON for the 3 `usms-` alarms, with diagnostics on stderr:
- lag-high breached (maximum 3.1 > 2, 12 samples);
- `usms-notify-silence` never breached (minimum 2.0);
- `usms-enrolment-queue-high` had **no data at all** in 24 hours.

![Exercise 3](../../screenshots/lab-13/e3.png)
*Three alarms; one breached, one never approached, one with no data.*

### Exercise 4: Design the USMS observability plan

I wrote `notes/lab-13-observability-plan.md` (1656 words): the layer for each complaint, a log taxonomy including a 7-year audit group, three SLIs, the alarm list with missing-data policies, a cost and cardinality estimate, and what I would not build yet.

![Exercise 4](../../screenshots/lab-13/e4.png)
*The plan's sections and its two key conclusions.*

### Exercise 5: Leave an alarm the next alerting lab can attach to

The emitter ran six times with mixed faculties and latencies. AlarmActions is still `[]` on both alarms, and all three outputs are git-ignored. `scripts/utilities/usms-alerting-readiness.sh` wrote:
- the draft, with ARNs built from the account id and **not applied**;
- the latency baseline: 18 observations, maximum 3.1 s;
- the readiness file.

Its validation reports `usms-transcript-pipeline-down` as **MISSING** instead of hiding it.

![Exercise 5](../../screenshots/lab-13/e5.png)
*Six emitter runs, AlarmActions still empty, outputs ignored by git.*

![Exercise 5, readiness](../../screenshots/lab-13/e5.2.png)
*The generated readiness file and the draft's three proposed actions.*

### Section 15 and 16: Keep, and prepare for the next lab

I kept everything:
- alias on 4;
- both alarms OK;
- AlarmActions `[]`;
- the Lab 10 bucket notification unchanged (still `...:live`, `transcripts/`, `.json`);
- versions $LATEST, 1 to 4;
- verify-lab-10 51/0, verify-lab-13 38/11, and 28 exports.

![Next lab](../../screenshots/lab-13/next-lab-prep.png)
*The five pre-session checks plus the alarm states, the bucket notification and the notifier versions.*

## 6. Results and Evidence

### 6.1 CLI / SDK Output

All CLI screenshots are shown with their steps in Section 5.

### 6.2 AWS Management Console Verification

Not applicable. The lab asked for no console view, and the dashboard (the closest thing to one) cannot be stored on this build, so I used the terminal summary (Step 22).

## 7. Analysis and Discussion

### 7.1 Outcome

USMS now has:
- a central log group with 30-day retention, and retention on every USMS log group;
- structured, trace-id-carrying events;
- five custom metrics (plus one from Exercise 1) in `USMS/Application`, with a deliberately small set of dimensions;
- a telemetry policy scoped by namespace and attached to both compute roles;
- an instrumented and actively traced notifier behind `live`;
- a latency alarm and a silence alarm.

All of it survived a restart. What this build could not hold, I kept as reviewed documents (dashboard, composite rule, segments, sampling rule) and demonstrated with Known Issues substitutes: direct publication, local extraction, local OR evaluation, alarm snapshots, a terminal summary and structural validation.

**Verification:** PASS=38 FAIL=11, every failure a Known Issue.

### 7.2 Errors and how they were resolved

1. **Shorthand log events (Step 7, emitter):** the AWS CLI rejects JSON messages in `--log-events` shorthand. I sent them as JSON (file or inline) and fixed the emitter.
2. **Metric filters, test-metric-filter (Steps 8 to 10; Known Issue):** I used a local pattern tester and direct publication, labelled synthetic.
3. **Missing Lab 10 fallback file (Step 10):** I wrote it from Lab 10 Step 21's own text.
4. **Role ARNs as role names (Steps 12 and 14, verify):** I used `${role##*/}`.
5. **LogResult None (Step 13):** I read the log group instead.
6. **Every qualifier runs $LATEST (Step 13 Your turn):** the rollback was recorded but not observable.
7. **X-Ray absent (Steps 15 to 18; Known Issue):** I used the structural validation the page gives and the emitter's SKIPPED line.
8. **Emitter namespace collision (Step 17):** `USMS_METRIC_NAMESPACE` means `USMS/Enrolment` in `lab-06.env` and `USMS/Application` in `lab-13.env`. Six stray points went to `USMS/Enrolment` (CloudWatch data cannot be deleted, and no alarm watches those names there). I fixed the script.
9. **Alarm fields not stored (Step 19):** TreatMissingData, DatapointsToAlarm and Unit are absent. I recorded this; nothing I can change.
10. **Alarm history, composite, dashboards (Steps 20 to 22; Known Issue):** I used snapshots, local OR evaluation and the terminal summary.
11. **Insights accepted but ignoring clauses (Step 23):** I used the filter-log-events path.
12. **verify-lab-13:** 34/15 as written, 38/11 after fixing three script lines.

### 7.3 Observed versus conceptual

**Observed:**
- log groups, streams, events, retention and tagging, persisted;
- millisecond timestamps and event ordering;
- custom metrics with and without dimensions, aggregated per period (SampleCount 2, Maximum 1.91);
- the notifier writing structured lines with a trace id;
- alias moves and TracingConfig stored;
- alarms stored, transitioned by hand, and readable;
- the restart.

**Conceptual or substituted:**
- metric filters and `defaultValue`;
- missing-data treatment;
- alarm evaluation and actions;
- composite alarms;
- alarm history;
- dashboards;
- every X-Ray behaviour (segments, merging, annotation search, the service graph, sampling);
- Insights queries;
- per-version code in Lambda;
- IAM enforcement of the new policy.

### 7.4 Your turn answers

**Step 7 (a non-matching line):** I sent `health-check ok path=/healthz status=200 latency_ms=3`, which contains neither `USMS_EVENT` nor `ERROR`, with a later timestamp. It was accepted (`null`). The group shows 6 rows instead of 5, because the line was also sent once before I fixed the four events; both copies are negative cases for Step 9.

**Step 8 (a pattern for the ERROR line):** using the local tester (test-metric-filter is unsupported), `ERROR` matched exactly one of my four Step 7 lines. It also matched the false-positive line `USMS_EVENT {"event":"transcript.processed","reason":"no ERROR here"}`, because a text term matches anywhere in the message, including inside a JSON value. `"ERROR USMS_EVENT"` matched the ERROR line and not the false positive.

I would not accept `ERROR` alone for a paging metric: any free-text field that contains the word would raise the count. I would anchor on the line's structure, or better, emit an explicit level field and use the JSON dialect. Floci's own `filter-log-events` returned 0 for the quoted phrase, against a documented 1, so on this build only the page's plain `ERROR` pattern works server-side.

**Step 10 (what defaultValue does):** a 15-minute window ending before the upload returned `"Datapoints": []`, and the window including it returned one point (Sum 2.0). An **empty list** means nothing was published at all. A **list of zeroes** means a filter with `defaultValue=0` published 0 for each quiet period. My build produced the empty list, because no filter exists here and the only point is my labelled manual value. On real AWS the filter would have filled the quiet window with zeroes, which is exactly what decides whether Step 19's silence alarm sees "0" or "missing".

**Step 13 (roll back, confirm, roll forward):** the alias moved 3 → 1 → 3 and versions $LATEST, 1, 2 and 3 stayed throughout. However, both invocations of the same alias returned the v2 payload with `trace_id`, because Floci runs `$LATEST` for every qualifier (versions 1 and 3 report the same code hash). The rollback mechanism worked; its effect was not observable here.

On real AWS a rollback is one `update-alias` call, and the next invocation runs version 1: seconds, with the bucket notification and resource policy untouched because both name the alias. Lab 10 Step 11 described a Lambda@Edge rollback as a distribution change that must replicate to every edge location, taking minutes, with old replicas serving in the meantime. The regional alias swap is effectively instant.

### 7.5 Exercises

**Exercise 1 (extract a value):**
- *Choice:* positional extraction in the text dialect. Because of the `USMS_EVENT` prefix the line is not pure JSON, so `$.seconds` is unavailable. I changed what the emitter writes: the compact JSON (no spaces) stays one token, and the seconds value is repeated as a third token, so `[marker="USMS_EVENT", payload, seconds]` extracts it as `$seconds`.
- *What it cost:* the line format is an interface, and it changed:
  - the value is now stored twice;
  - any strict parser that does `json.loads` on everything after the marker (such as the Known Issues snippet) now fails on the trailing token, while the page's Step 23 regex parser still works;
  - older lines (2 tokens) and the Step 7 lines do not match.
- *Result:* the filter itself was unsupported, so `usms-log-extract.py` applied it to the real events and published `TranscriptSecondsFromLogs`. 2 of 9 events matched with values 1.25 and 0.75, read back as Min 0.75 and Max 1.25.
- *Two routes to the same quantity:* this metric and Step 11's `TranscriptLagSeconds` measure the same thing in two ways. One is published by the code that measured it; the other is recovered from a log line after the fact. I would keep `TranscriptLagSeconds`: it is exact, does not depend on a text format, and has a dimension. The log-derived metric is the right tool only when the emitting code is not ours to change.

**Exercise 2 (portable dashboard):**
- *The generator:* `usms-dashboard-generate.sh` sources the account id and region and writes the document with an unquoted heredoc, so the file holds values, not commands; the script contains no literal account or region.
- *The sixth widget:* CentralErrorCount over `-PT3H`, at y=12, full width. Its threshold line is labelled "proposed (not yet an alarm)", because no error alarm exists; 5 errors per 5 minutes is a judgement, not a measurement.
- *Local check:* 6 widgets, no overlap. `put-dashboard` is unsupported, so "empty DashboardValidationMessages" and "FAIL=0" cannot be reached on this build; the dashboard checks fail before the count is ever read.
- *Hard-coded widget count:* I updated verify to expect 6. The count is useful because it catches a widget silently dropped by a bad merge, which no JSON validator would notice. It is annoying because every legitimate addition breaks the check until someone edits it, so the check also needs maintaining.

**Exercise 3 (threshold report):**
- *The script:* it works from any directory, reads `usms-*` alarms of both types, passes each alarm's exact dimension set to `get-metric-statistics`, survives empty dimensions and empty data, prints only JSON on stdout, and gives composites null metric fields. No composite exists here, so that branch could not be exercised.
- *usms-transcript-lag-high:* breached (maximum 3.1 > 2, 12 samples). On this data it would have fired, and only Floci's lack of evaluation kept it OK.
- *usms-notify-silence:* minimum 2.0 against a threshold of 1, so it never breached while data existed. Its real job is the empty periods, which this report cannot show.
- *usms-enrolment-queue-high (Lab 06):* **no data in 24 hours**, the finding the exercise exists for. Its threshold of 100 has never been tested against real queue depth since Lab 06, so whether it is defensible is unknown.
- *Missing-data policy:* null for every alarm, because the build does not store it.

**Exercise 4 (observability plan):** in `notes/lab-13-observability-plan.md`. The key decisions:
- the "where did it fail" complaint is answered only by **traces**;
- the six-hour outage would have been caught only by **`usms-notify-silence`** with missing data as breaching, because a value alarm cannot breach on a value that is never published;
- the audit question needs a separate log group (7 years, a placeholder to confirm with the registrar) that application roles can write to and only the audit office can read;
- the bill is driven by cardinality (a `StudentId` dimension would be ~30 000 metrics) and missing retention;
- I would not build saved Insights queries until a question is asked twice.

I would measure upload rates and real latency before fixing the 15-minute window and the 2 s threshold, which my own 18 observations already exceed.

**Exercise 5 (alerting handover):**
- *The draft:* `outputs/lab-13-alarm-actions-draft.json` proposes a page for the composite and tickets for the two children (with the note to disable their paging once the composite pages). SNS ARNs are built from `USMS_ACCOUNT_ID`. It is **not applied**: AlarmActions is still `[]`, because `put-metric-alarm` would replace the alarm and drop Step 19's settings.
- *Validation:* all ARNs are well formed. The composite is reported **MISSING**, because it cannot be created on this build; I reported that rather than removing it from the draft.
- *Baseline:* six emitter runs (0.38 to 2.85 s) brought `outputs/lab-13-latency-baseline.json` to 18 real observations with a maximum of 3.1 s.
- *Readiness file:* generated by the script, so it is reproducible, and git-ignored.
- *Verify:* verify-lab-13 is still 38/11, unchanged by the exercise.

### 7.6 Review questions

1. **"We have logs, so we do not need metrics."**
   - *Asking:* a metric is pre-aggregated, so "transcripts per minute last month" reads a few thousand stored points. From logs it means scanning (and paying for) every event, as Step 23's local path showed.
   - *Alarming:* only a metric can alarm cheaply every period and treat missing data as a breach. A log search cannot find an event that never happened.
   - *When the colleague is right:* questions about one specific event (who downloaded transcript X) or questions nobody anticipated.
2. **Filter versus direct publication.**
   - *Retroactivity:* neither is retroactive.
   - *Cost:* a filter costs no code change and one metric; direct publication costs an API call per point from the code.
   - *Adding a measurement:* with a filter you change the filter, provided the value is already logged. With direct publication you redeploy the code.
   - *Code that is not ours:* only a filter works.
   - *Downloads:* I would use a filter, because every download already logs a line.
   - *Render time:* I would publish directly, because it is measured precisely inside the code, and extracting it from text (Exercise 1) ties the metric to a line format.
3. **notBreaching versus breaching.**
   - *Breaching on the lag alarm:* every quiet night would page someone for latency that does not exist.
   - *notBreaching on the silence alarm:* it would disable that alarm at exactly the moment it is for.
   - *The incident only the silence alarm catches:* the bucket notification is replaced by a later `put-bucket-notification-configuration`. Uploads succeed, the notifier never runs, no latency is published, and lag-high stays OK. Only the silence alarm fires after 15 minutes.
   - *The dashboard meanwhile:* empty graphs and a green alarm tile, the registrar's six hours.
4. **Dimension versus annotation.**
   - *Dimension:* part of a metric's identity, used to aggregate and alarm on. Every distinct value is a new billed metric, so cardinality must stay small, and you can ask only "the number for this value".
   - *Annotation:* indexed for searching traces, with no per-value cost, and returns the matching requests.
   - *Faculty:* a dimension (about 8 values), and possibly also an annotation.
   - *Student id:* an annotation and a log field, never a dimension (30 000 metrics).
   - *Origin HTTP status:* the downstream segment's `http.response.status`, which X-Ray classifies; a status *class* is a fine metric dimension.
   - *Renderer name:* an annotation, or a dimension only if there are a handful and we graph latency per renderer.
5. **A version for a configuration change.**
   - *Why:* a version freezes code and configuration (Lab 10 Step 11), and TracingConfig is configuration, so Active existed only on `$LATEST`.
   - *If the alias had stayed on the previous version:* every real invocation through `live` would have run untraced while `$LATEST` reported Active. The configuration would look right and the traffic would not be traced.
   - *On this build:* every qualifier runs `$LATEST`, so the freeze is not observable here. That is why this answer rests on the documented model.
6. **A forced ALARM.**
   - *What it proves:* the alarm exists, is addressable, accepts a transition with a reason, and reads it back.
   - *What it does not prove:* that the metric, statistic, dimensions and unit match what is published, or that real data would cross the threshold. Floci never evaluates: lag-high stayed OK with a maximum of 3.1 > 2.
   - *On real AWS:* the next evaluation, or a real perturbation, tests the whole chain from metric to action.
   - *Why test what happens after it fires:* that is where incidents are lost. A command that returns success is not evidence the page reached anyone, just as `put-metric-data` printing nothing was not evidence the data landed (Step 11's verify).

## 8. Reflection

1. **What I learned:** "nothing happened" is the hardest thing to monitor, and it needs a deliberate choice (missing data is breaching) rather than a threshold. I also learned to be suspicious of a green dashboard, because the most dangerous state is an empty one.
2. **Challenges:** this build supported less of the lab than any earlier one. Twelve features needed a substitute, and I had to keep each one labelled so that a local evaluation never reads as CloudWatch's. Three of my problems were not Floci at all:
   - the CLI's shorthand parser;
   - role ARNs used as role names;
   - one variable name meaning two namespaces in two env files.

   Each of those would have happened on real AWS too.
3. **Real world application:** retention set deliberately on every group, a namespace-scoped PutMetricData policy, low-cardinality dimensions, a trace id on every log line, a silence alarm next to every latency alarm, and a composite so one incident pages once.
4. **Further exploration:** the same lab on real AWS, to see filters with `defaultValue`, alarm evaluation and history, composites, a rendered dashboard and real X-Ray traces with a service graph. On Floci, a newer build that the Known Issues page says accepts dashboards and metric filters.

## 9. Conclusion

The objectives were achieved where this Floci build allowed, and substituted honestly where it did not. Built for real:
- the central log group with retention on every USMS group;
- structured events;
- the USMS/Application metrics with dimensions;
- the observability policy on both roles;
- the instrumented, actively traced notifier on `live`;
- both alarms, with a forced transition proven by snapshots.

These survived a restart. The metric filters, composite alarm, dashboard, sampling rule and trace documents are reviewed and validated documents, demonstrated with the Known Issues substitutes rather than by the services, which this build does not provide.

The verify script ended at **PASS=38 FAIL=11** (34/15 as written, before fixing three script bugs). The eleven remaining failures are the Known Issues: metric filters, missing-data policy not stored, composite alarms and dashboards.

Sources: [CloudWatch Logs concepts](https://docs.aws.amazon.com/AmazonCloudWatch/latest/logs/CloudWatchLogsConcepts.html), [Filter and pattern syntax](https://docs.aws.amazon.com/AmazonCloudWatch/latest/logs/FilterAndPatternSyntax.html), [Metric filters](https://docs.aws.amazon.com/AmazonCloudWatch/latest/logs/MonitoringLogData.html), [CloudWatch concepts: metrics and dimensions](https://docs.aws.amazon.com/AmazonCloudWatch/latest/monitoring/cloudwatch_concepts.html), [Configuring how alarms treat missing data](https://docs.aws.amazon.com/AmazonCloudWatch/latest/monitoring/AlarmThatSendsEmail.html#alarms-and-missing-data), [Composite alarms](https://docs.aws.amazon.com/AmazonCloudWatch/latest/monitoring/Create_Composite_Alarm.html), [Dashboard body structure](https://docs.aws.amazon.com/AmazonCloudWatch/latest/APIReference/CloudWatch-Dashboard-Body-Structure.html), [X-Ray segment documents](https://docs.aws.amazon.com/xray/latest/devguide/xray-api-segmentdocuments.html), [X-Ray sampling](https://docs.aws.amazon.com/xray/latest/devguide/xray-console-sampling.html), [Lambda active tracing](https://docs.aws.amazon.com/lambda/latest/dg/services-xray.html), [Lab 13 page](https://norbutlepcha25.github.io/dso303/Lab/Lab-13-monitoring.html), [Known Issues](https://norbutlepcha25.github.io/dso303/Lab/known-issues.html).

## 10. Appendix

Files:
- labs/lab-13-cloudwatch-xray/transcript-notifier-v2/notifier.py (the instrumented handler)
- policies/usms-observability-write-policy.json
- templates/: lab-13-metric-data.json, lab-13-segment-parent.json, lab-13-segment-subsegments.json, lab-13-segment-downstream.json, lab-13-sampling-rule.json, lab-13-dashboard.json (generated, 6 widgets), lab-10-s3-event.json (Lab 10 Step 21's synthetic event, written for Step 10)
- configs/lab-13.env (28 exports)
- scripts/utilities/: usms-emit-telemetry.sh (two fixes, plus the Exercise 1 token), verify-lab-13.sh (three script fixes, 6 widgets), usms-filter-test.py (Step 8 substitute), usms-dashboard-summary.py (Step 22 substitute), usms-log-extract.py (Exercise 1), usms-dashboard-generate.sh (Exercise 2), usms-threshold-report.sh (Exercise 3), usms-alerting-readiness.sh (Exercise 5)
- scripts/cleanup/lab-13-cleanup.sh (not run)
- notes/lab-13-notes.md, notes/lab-13-observability-plan.md

Git-ignored outputs: the support probe (with every substitute listed), telemetry inventory, log events file, filter test, metric readback, notifier probes, trace ids, trace summaries (structural validation), alarm snapshots and history, threshold report, alarm-actions draft, latency baseline, alerting readiness, before/after restart inventories, and the errors log.
