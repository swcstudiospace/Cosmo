# Phase 158 Summary — Wave 36: Data plane — TimescaleDB, Databend, AutoMQ, GreptimeDB

**Legacy wave:** Agent Tasks Harness Wave 36 · **Evidence:** Agent Tasks Space task 14, wave record id 103 (position 36 of 76).
**Status:** Landed.

## Record

The wave landed as part of the Agent Tasks Harness programme. Its recorded scope: Deploy on THIS VM as containers with hard resource caps, data under ~/workspace: TimescaleDB (bus events/telemetry time-series), Databend (analytics rollups), AutoMQ (high-volume raw event log), GreptimeDB (harness metrics), alongside W27 JetStream. HARD CONSTRAINT: ~6GB RAM / ~1.5 shared CPUs — measure before/after each service, cap each container; if the VM cannot carry all stores at once, stage them (Timescale + Greptime first; Databend/AutoMQ only if headroom proves out) and report measured reality with the split-to-VPS fallback costed. Never OOM the host. Each store's health appears on the W26 health page. Loopback/Tailscale only — nothing public-facing..

## Evidence

- Agent Tasks Space task 14 wave list, retrieved 2026-12-18 (task status line at retrieval: "RUNNING — 74 of 76 waves ticked").
- The wave is ticked done in the Space record; 74 of 76 legacy waves were ticked at recording.
