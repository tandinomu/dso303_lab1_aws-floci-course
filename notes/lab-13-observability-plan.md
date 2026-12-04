# USMS observability plan (Lab 13 Exercise 4)

A design for the registrar's four complaints. There are no commands here. Every number says where it came from; where the honest source is "a judgement I have not yet tested", I say so.

## 1. The four complaints, and the layer that answers each

| Complaint | Right layer | Why not the other two |
|---|---|---|
| Nobody noticed for six hours that transcripts had stopped; the dashboard was green because the graphs were empty | **Metrics**, with an alarm on an *absence* | Logs record what happened, not what failed to happen: a silent pipeline writes no log line to search for. A trace only exists for a request that ran. Only a metric evaluated every period, with missing data treated as breaching, turns "nothing happened" into a signal. |
| We could not tell whether it was the upload, the function or the bucket | **Traces** | This is the one with only one right answer. A metric says "eleven transcripts were slow"; it cannot say where inside one request the time went. Logs from three components can in principle be joined, but only if every line carries the same id, and that join is exactly what a trace is. Segments for the upload, subsegments for `s3-head-object` and `render-pdf`, and a downstream segment for the bucket show which hop failed (Lab 13 Steps 15 and 16 built this shape). |
| Who downloaded a particular transcript in March? | **Logs**, in a separate audit group with long retention | Metrics are aggregates: "412 downloads in March" cannot name a person. Traces are sampled (Step 18: two a second plus 10 %) and kept 30 days, so most downloads are never traced and March is gone anyway. An audit question needs every event, unsampled, kept for years: a log. |
| Monitoring costs more than the system | **Metrics** (cardinality) and **logs** (retention and ingestion) | Traces are sampled, so their cost is already bounded by the sampling rule. The bill comes from a dimension with too many values (every distinct combination is a billed custom metric) and from log groups that never expire. Both appear in the Lab 13 inventory: every log group was on "never expire" before Step 6. |

## 2. Log group taxonomy and retention

A log group is a unit of retention and access control (Step 6), so the groups follow "who may read it and how long must it exist", not "which component wrote it".

| Group | Holds | Retention | Readers | Where the number comes from |
|---|---|---|---|---|
| `/usms/central/application` | structured `USMS_EVENT` lines from every tier | 30 days | platform team | Long enough to answer "what happened last month", the longest question an on-call engineer asks. This is Step 6's number, and it is a judgement. |
| `/usms/ecs/enrolment` | enrolment container stdout/stderr | 30 days | platform team | Same class of data as the central group, so the same answer. |
| `/aws/lambda/usms-*` | function runtime output (START/END/REPORT, prints) | 14 days | platform team | Debugging data: if nobody looked in two weeks, nobody will. **Shortest**, because it is the noisiest and the least unique (anything important is also in the central group). |
| `/usms/audit/transcript-access` | one line per transcript download or view: who, which transcript, when, from where | **7 years** (2557 days, an allowed value) | the university audit office and the data protection officer only; **not** the platform team | **Longest**, and the only group that exists for one question. Seven years is a placeholder I would verify with the registrar against the university's records-retention schedule before committing. It must not be guessed, because both too short (the March question again) and too long (keeping personal data without a reason) are failures. |

The audit group has its own IAM policy: write-only for the application roles (`logs:PutLogEvents` on that group only, no read), and read-only for an audit role. The application can add records but cannot read or alter them. A KMS key with its own key policy separates it further. I would also export it to an S3 bucket with Object Lock for tamper-evidence; I would verify that CloudWatch Logs' export to S3 supports a bucket with Object Lock enabled before relying on it.

## 3. Three service level indicators for transcript delivery

An SLI is something a student would notice. "CPU utilisation" is not one.

| SLI | Target (SLO) | Alarm or graph | Source of the number |
|---|---|---|---|
| **Delivery success**: share of uploaded transcripts that produce a notification within 15 minutes | 99.5 % per 30 days | **Alarm**, through the silence alarm and a ratio alarm | A judgement: one failed delivery in 200. I would measure the current rate for a month before fixing the target, because a target set above what the system already achieves just produces noise. |
| **Delivery latency**: time from upload to notification, p95 | p95 under 2 s | **Alarm** on the maximum (Step 19), graph the p95 | 2 s comes from Step 19's threshold. My session baseline (18 observations in `outputs/lab-13-latency-baseline.json`, emitter-generated) had a maximum of 3.1 s, so on that data the alarm *would* fire. That is a reason to measure real traffic before trusting 2 s, not to raise it blindly. |
| **Render success**: share of PDFs rendered without error | 99.9 % | **Graph only** | A failed render is retried and is already visible to the delivery SLI. Alarming on both pages twice for one incident (the reason Step 21 builds a composite). |

An un-alarmed SLI is not wasted. It is what an engineer reads *after* the page, to tell "renders are failing" from "uploads stopped". It shows slow drift that never crosses a threshold. And it is the evidence for next quarter's targets.

## 4. Alarms and missing-data policy

| Alarm | Watches | Missing data | Why |
|---|---|---|---|
| `usms-transcript-lag-high` | `TranscriptLagSeconds` Maximum > 2 s, 2 of 3 × 60 s | `notBreaching` | No transcripts at 3 a.m. means no latency data, and that is normal. |
| `usms-notify-silence` | `NotifyCount` Sum < 1 per 5 min, 3 of 3 | **`breaching`** | Here the absence *is* the incident. |
| `usms-transcript-error-ratio` (new) | metric math: failures ÷ uploads > 0.5 % over 30 min | `notBreaching` | A ratio of nothing to nothing is not an error. |
| `usms-transcript-pipeline-down` | composite: any of the above | n/a | One incident, one page; the children have actions disabled. |
| `usms-audit-write-gap` (new) | audit group `IncomingLogEvents` Sum < 1 per hour during term | `breaching` | An audit trail that silently stops is worse than none, because people will rely on it. |

**The alarm that would have caught the six-hour outage is `usms-notify-silence`**, within 15 minutes. A threshold alarm on a value could not: when the pipeline stops, `TranscriptLagSeconds` stops being published. A "latency > 2 s" alarm sees no data, and with `notBreaching` (correct for that alarm) it stays OK for six hours, exactly like the all-green dashboard. A value cannot breach a threshold if the value does not exist. Only an alarm told that *missing means breaching* turns an absence into ALARM.

On the window: 15 minutes is too sensitive overnight and in the holidays, when there may be no uploads for hours. I would measure uploads per hour across a term and either switch the alarm off outside business hours or set the window from the quietest *normal* hour. I would not invent it.

## 5. Where the monitoring bill goes

Order of magnitude only, using public CloudWatch prices that I would re-check on the pricing page for the region before presenting them: about USD 0.30 per custom metric per month, about USD 0.50 per GB ingested into logs, and about USD 0.03 per GB-month stored.

| Item | Cardinality / volume | Rough monthly cost |
|---|---|---|
| `TranscriptsProcessed` by `Faculty` × `Stage` | about 8 faculties × 3 stages = **24** metrics, plus 1 total | about USD 8 |
| `TranscriptLagSeconds` by `Stage` | **3** | about USD 1 |
| `NotifyCount`, `CentralErrorCount`, `EdgeDenyCount` | **1** each (no dimensions) | about USD 1 |
| A dimension on `StudentId` (the mistake) | **30 000** students | about USD 9 000: this is how monitoring overtakes the system |
| Logs ingested | a few GB per month at current scale | tens of dollars |
| Logs stored with no retention | grows without limit | the slow leak |

**The two changes with the largest effect:**
1. No high-cardinality dimensions. The student id goes into a log field and an X-Ray annotation, never a metric dimension, and the notifier's `faculty_of()` guard (letters only, at most 20 characters) keeps a crafted path from creating new metrics.
2. Retention on every group (Step 6), plus 14 days for the noisiest Lambda groups.

Proposed dimensions and their cardinality: `Faculty` ~8, `Stage` 3 (`notify`, `render`, `origin`), and no others.

## 6. What I would not build yet

**Logs Insights dashboards and saved queries for every report the office might want.** Until someone has asked the same question twice, a filter run by hand when needed is cheaper, and on this course's emulator Insights ignores the query anyway.

**What would change my mind:** the same ad-hoc question (for example "downloads per faculty last week") asked twice in one month. That is the point at which a saved query, or a metric, pays for itself.

## Measure before committing

1. Uploads per hour over a full term (sets the silence window).
2. Real p95 and maximum notification latency over a month (sets the 2 s threshold, which my 18 synthetic observations already exceed).
3. Current monthly log volume per group (checks the cost estimate's biggest unknown).
