---
id: ADR-0016
title: Quota observations share one cadence
status: accepted
date: 2026-12-09
supersedes: ADR-0011
superseded_by: null
tags: [codex, quota, process, cadence]
---

## Context

[ADR-0011](ADR-0011-limits-are-read-when-someone-is-looking.md) allowed up to
one read per minute for the first five minutes the panel was open. Future quota
alerts need usable observations while the panel is closed and when no sessions
are running. Each read costs a process launch and a request by the user's
Codex. Both the UI and later alert policy can use the same observations.

## Decision

- Launch, the background deadline, a Codex turn ending, panel opening, system
  wake and an advertised reset share one scheduler and a minimum of five minutes
  between attempts. The default targets an observation within ten healthy
  minutes, with a five-second lead for the exchange and scheduler delay. The
  user's interval preference still applies.
- A wake reconciles the current deadline once. A due reset is a reason to take
  a reading within the existing budget. Reset confirmation requires fresh
  data. Only an explicit backend permission describes included-usage recovery.
- An exchange uses the documented local quota read, one short-lived child and
  the bounds in [ADR-0009](ADR-0009-codex-limits-come-from-a-child-that-is-always-killed.md).
  The scheduler keeps the slot until the child exits, including across restart.
  Failures back off from the configured interval, doubling up to the greater
  of one hour and the configured interval.
- The panel shows the time of the last usable reading and its current status.
  Comparison receives each usable observation once and relies on in-memory
  continuity. An observable source or plan change, a gap in freshness or a
  failure requires a new baseline. A same-plan account switch can go undetected
  on the available surface.

## Consequences

Opening the panel may show an older value until the next eligible read.
Continued polling with a closed panel costs background launches when no sessions
are active. A separate panel timer would spend extra reads without improving that
coverage. A permanent App Server is outside ADR-0009, and the notification
contract gives no guarantee of observing work on other clients' connections.
Offline or failing reads have no latency guarantee.
