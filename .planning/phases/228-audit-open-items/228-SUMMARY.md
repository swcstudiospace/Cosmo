# Phase 228 — v23/v24 audit open items

Not yet shipped. 228.2 and 228.5 are done; 228.1, 228.3 and 228.4 wait for the owner
(`228-01-PLAN.md`).

- `output_past_its_limit_is_dropped_and_said_so`: a copier held up past the 2 s output grace
  discarded what was still in the pipes. It now passes that on before it stops. New test
  `output_already_written_survives_a_copier_that_is_held_up` fails without the fix (stderr lost).
  The test harness's hang guard went from 20 s to 120 s; no assertion rests on it.
- `a job killed right after it starts never stays running`: the 5 s wait was too short under load.
  The wait is 60 s against a 300 s sleep, so a leaked process still leaves the job running.
- Evidence: executor lib tests 71/71 (`--test-threads=2`); 128 runs of the `output_` tests under
  load average 80-115, no failure; the jobs test 9 runs of 40 kills, load average over 100, no failure.
- At 8 test threads or more the executor suite stalled in the agent sandbox's syscall notifier
  (`seccomp_do_user_notification` on `openat2`, `renameat`, `unlinkat`); it needs a check in CI.
- Audit dispositions are at the end of the v23 and v24 audits.
