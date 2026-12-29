# 214-01 summary: guest executor protocol v1 in Rust

## What changed

- New crate `cosmo_host/native/cosmo_executor` (lib + `cosmo-executor` binary; Origin: wanda). Protocol v1: hello, exec, kill, read, write (`expect_hash` CAS), stat, list, search, job_start/wait/kill; `--root`, `--token-frame`, `--sole`, `--wipe`, `--end`, `--hold`; Wanda's frame, output, held-request and job limits.
- `.github/workflows/host-ci.yml`: `cargo test`, `cargo fmt --check` and clippy `-D warnings` for the crate.
- `cosmo_host/lib/cosmo_host/kept_tools.ex`: crate added to `@crates`; `qua_gates_run` result gains `cargo_test_executor`.

Static binary (run inside the crate directory, so that `.cargo/config.toml` applies):
`cargo build --release --target x86_64-unknown-linux-musl`

## Commands and results

- `cargo test`: 58 passed (6 consecutive debug runs before the timeout change below; one debug and one `--release` run after it).
- `cargo clippy --all-targets -- -D warnings`, `cargo fmt --check`: clean.
- musl release build: `ldd` says `not a dynamic executable` (2.4 MB); hello + exec smoke over stdio passed.
- `mix test` on kept_tools, kept_tools_followups, gate_receipt, structured_output, bounded_surface: 97 passed (after `source /data/dev/env.sh`; `/usr/bin/mix` alone cannot load Hex here).
- The first `cargo test` run had two failures: a wrong glob expectation in a case I added (fixed), and a job with a 2 s timeout printed nothing before it ended (load [INFERENCE]). The three 2 s timeouts in the ported tests (two exec, one job) are now 5 s; assertions unchanged.

## Deviations from Wanda

- Names: binary and holder `cosmo-executor`, token `COSMO_EXECUTOR_TOKEN`, command mark `COSMO_REQUEST`, staging files `.cosmo-<24 hex>.tmp`. Phase 219 must use these. The wire is unchanged.
- Confinement is `openat2(RESOLVE_BENEATH)` instead of Go's `os.Root`, and commands are watched with `pidfd`. Without openat2 (Asterinas) the walk below stands in.
- Search uses the Rust `regex` crate. `\d \w \s \b` are rewritten to RE2's ASCII meaning; other dialect differences (e.g. `\Q...\E` is refused) remain.
- A request with a duplicated field name is `bad_request` (Go took the last value).
- `docs/EXECUTOR.md` was not copied; Wanda's remains the reference.

## What omp-sandbox already covers

`omp-sandbox` isolates a whole omp agent (tiers openshell-podman, openshell MicroVM, bwrap; default-deny egress, auth-broker relay) and is driven by signed Anda calls: `up`, `run_gsd_stage`, `answer_question`, `sandbox_status`, `abort`, `run_check` (allowlisted binaries with receipts), `export_commits`, `down`, `poll_events`. So containment, lifecycle, running a check and getting commits out exist there. It offers no per-call protocol for a host-run agent loop: no arbitrary exec with streamed output, read/CAS write, stat, list, search, jobs or kill. This crate is that protocol and contains nothing by itself: the guest (Phase 219) is the sandbox.

## Remaining

- Nothing in the host talks to the executor yet (later phases).
- The guest image must build and ship the musl binary (Phase 219). Host CI does not build it.
- `--sole`/`--hold`/`--end` are tested against a fake `/proc` only, as in Wanda; not yet in a real guest.

## PR #295 review fixes (Muse)

| Finding | Fix | Test |
|---|---|---|
| F-7 wipe followed a link at the root | The root is opened `O_PATH|O_NOFOLLOW|O_DIRECTORY` (trailing `/` and `/.` dropped first); modes are changed and entries removed through held descriptors only | `wipe_refuses_a_root_that_is_a_link` |
| F-9 no deadline after `kill_all` | 5 s, kill again, 5 s, then the request answers `internal` and a thread reaps the process whenever it ends | `a_command_that_does_not_end_is_killed_again_and_then_given_up` |
| F-5 `getrandom` short read or `EINTR` | Loops until filled | `short_and_interrupted_random_reads_are_finished` |
| F-6 `Signals` had no teardown | Drop restores the replaced actions and clears the wake descriptor | `signals_that_are_let_go_have_their_handlers_back` |
| F-8 slashed glob on a named file | Reverted after F-67: a named file is matched by its own name, as in Go `search.go:195` | `a_search_finds_lines_and_says_what_it_left_out` |
| F-10 fork-count fast path | Removed: `/proc` is scanned after every command | `a_child_whose_name_holds_spaces_and_brackets_is_killed` (guards the `stat` parsing; it did not fail before) |

The Go test `TheKernelsForkCountIsRead` no longer has a counterpart: the fork count is not read. After these fixes: `cargo test` 62 passed (debug and release), clippy `-D warnings` and fmt clean, musl binary `not a dynamic executable`.

## PR #295 full review (54 findings)

Further fixes (F-5 to F-10 are in the table above):

- F-14/20/47/50/65: search and the startup sweep enter at most 128 directories below their start (search says `truncated`; Go has no cap). Wipe no longer recurses: a directory's subdirectories are moved up to the root before it is removed, so any depth is emptied. A mount point inside the tree is reported as a failure.
- F-21: an interrupted wait for signals is retried.
- F-26: a token frame longer than 256 bytes is refused from its length.
- F-34: a dead (`X`) process is not counted as running.
- F-37: a command given up as unkillable still has its session and mark swept.

66 tests passed (debug and release), clippy and fmt clean, musl binary `not a dynamic executable`, `test/agent/guests_test.exs` 15 passed. The other findings are Wanda parity or not defects.

- F-66: a wipe enters no mount below the root (`openat2` `RESOLVE_NO_XDEV`; Go's `RemoveAll` does). `a_wipe_does_not_enter_a_mount` checks the open, as a test cannot make a mount.

## Asterinas guests (no `openat2`)

Asterinas answers `openat2` with `ENOSYS`, so the executor did not start there. It was the only missing call found (`pidfd_open`, `statx` mount ids, `/proc` and `eventfd` work). `sys::open_walked` now stands in for it: one component at a time with `O_NOFOLLOW`, links read and walked by the executor (absolute ones refused), `..` back through the directories already entered, and `statx` mount ids for `RESOLVE_NO_XDEV`.

- `a_walk_opens_what_openat2_opens` compares both on links, `..`, loops and a mount.
- `COSMO_TEST_NO_OPENAT2=1 cargo test` (test builds only) runs the whole suite on the walk; host CI runs both. 68 passed each way.
- After `deploy/guests/install.sh`, `mix test --only guests_live` passes on both kernels (2 passed).
- By hand in both guests: `--sole --wipe` with a host directory mounted in the tree empties the rest, reports `EXDEV` and leaves the mount's files.

The walk was checked against `openat2` on every path of up to four links, names and `..` (kept at three in the test, for time), and the suite's binary was run inside an Asterinas guest. There, link walking and the mount refusal pass; the failures are the kernel's (no `mkfifo`, non-UTF-8 names arrive as U+FFFD), the harness's (`CARGO_MANIFEST_DIR`) or its speed (slow `fork` on one CPU: the deep-nest, held-frames and race tests do not finish in time).

## Go test mapping

| Go test | Rust counterpart or reason |
|---|---|
| `server_test.go` `AHostWithTheWrongTokenOrVersionIsRefused` | `protocol.rs::a_host_with_the_wrong_token_or_version_is_refused` |
| `server_test.go` `FilesAreWrittenOnlyOverWhatTheCallerExpects` | `files.rs::files_are_written_only_over_what_the_caller_expects` |
| `server_test.go` `ReadStatAndList` | `files.rs::read_stat_and_list` |
| `server_test.go` `NothingLeavesTheWorkTree` | `files.rs::nothing_leaves_the_work_tree` |
| `server_test.go` `ACommandRunsInTheTreeWithAnEnvironmentOfItsOwn` | `protocol.rs::a_command_runs_in_the_tree_with_an_environment_of_its_own` |
| `server_test.go` `OutputStreamsWhileTheCommandRuns` | `protocol.rs::output_streams_while_the_command_runs` |
| `server_test.go` `OutputPastItsLimitIsDroppedAndSaidSo` | `protocol.rs::output_past_its_limit_is_dropped_and_said_so` |
| `server_test.go` `NothingThatACommandStartedIsLeftBehind` | `protocol.rs::nothing_that_a_command_started_is_left_behind` |
| `server_test.go` `AHostThatGoesAwayTakesTheCommandsWithIt` | `protocol.rs::a_host_that_goes_away_takes_the_commands_with_it` |
| `server_test.go` `ARequestThatCannotBeTakenIsAnsweredOrEndsTheConnection` | `protocol.rs::a_request_that_cannot_be_taken_is_answered_or_ends_the_connection` |
| `server_test.go` `RequestsPastThoseThatRunWaitTheirTurn` | `protocol.rs::requests_past_those_that_run_wait_their_turn` |
| `server_test.go` `AKilledWriteLeavesTheFileAsItWas` | `files.rs::a_killed_write_leaves_the_file_as_it_was` |
| `server_test.go` `AnIdThatIsInUseEndsTheConnection` | `protocol.rs::an_id_that_is_in_use_ends_the_connection` |
| `server_test.go` `AFrameThatIsTooLongEndsTheConnection` | `protocol.rs::a_frame_that_is_too_long_ends_the_connection` |
| `server_test.go` `AStalledHostDoesNotHoldUpAKillOrAShutdown` | `protocol.rs::a_stalled_host_does_not_hold_up_a_kill_or_a_shutdown` |
| `server_test.go` `ARequestPastThoseThatAreHeldIsRefusedAsBusy` | `protocol.rs::a_request_past_those_that_are_held_is_refused_as_busy` |
| `server_test.go` `HeldFramesAreBoundedInBytes` | `protocol.rs::held_frames_are_bounded_in_bytes` |
| `server_test.go` `AnIdIsFreeOnceItsAnswerIsSeen` | `protocol.rs::an_id_is_free_once_its_answer_is_seen` |
| `server_test.go` `AHelloMaySayMore` | `protocol.rs::a_hello_may_say_more` |
| `server_test.go` `ARequestsIdAndOpAreFoundAmongItsOtherFields` | `protocol.rs::a_requests_id_and_op_are_found_among_its_other_fields` |
| `server_test.go` `AFrameThatIsNoRequestEndsTheConnection` | `protocol.rs::a_frame_that_is_no_request_ends_the_connection` |
| `server_test.go` `AFrameThatIsCutShortEndsTheConnection` | `protocol.rs::a_frame_that_is_cut_short_ends_the_connection` |
| `server_test.go` `TheExecutorNeedsProc` | `units.rs::the_executor_needs_proc` |
| `tools_test.go` `AReadByLinesGivesWholeLines` | `files.rs::a_read_by_lines_gives_whole_lines` |
| `tools_test.go` `AWriteDoesNotGoThroughALinkedDirectory` | `files.rs::a_write_does_not_go_through_a_linked_directory` |
| `tools_test.go` `ASearchFindsLinesAndSaysWhatItLeftOut` | `files.rs::a_search_finds_lines_and_says_what_it_left_out` |
| `tools_test.go` `AWriteThatHappenedIsAnsweredThoughItsDirectoryIsNotSynced` | `files.rs::a_write_that_happened_is_answered_though_its_directory_is_not_synced` |
| `tools_test.go` `AReplacedFileKeepsItsModeButNoSetIDBit` | `files.rs::a_replaced_file_keeps_its_mode_but_no_set_id_bit` |
| `tools_test.go` `APathThatNamesADirectoryIsNotWrittenAsAFile` | `files.rs::a_path_that_names_a_directory_is_not_written_as_a_file` |
| `tools_test.go` `APathIsNotTakenForTheReasonItFailed` | `files.rs::a_path_is_not_taken_for_the_reason_it_failed` |
| `tools_test.go` `AListThatIsCutGivesTheFirstNames` | `files.rs::a_list_that_is_cut_gives_the_first_names` |
| `tools_test.go` `ANameThatIsNotUTF8IsLeftOutAndCounted` | `files.rs::a_name_that_is_not_utf8_is_left_out_and_counted` |
| `tools_test.go` `ASearchOfAGitDirectoryLooksInIt` | `files.rs::a_search_of_a_git_directory_looks_in_it` |
| `tools_test.go` `ASearchPassesOnlySoManyEntries` | `files.rs::a_search_passes_only_so_many_entries` |
| `tools_test.go` `StagingFilesThatWereLeftAreSwept` | `files.rs::staging_files_that_were_left_are_swept` |
| `tools_test.go` `AJobRunsOnAfterItsStartAndIsReadInPieces` | `protocol.rs::a_job_runs_on_after_its_start_and_is_read_in_pieces` |
| `tools_test.go` `AJobThatRunsOutOfTimeOrIsKilledLeavesNothing` | `protocol.rs::a_job_that_runs_out_of_time_or_is_killed_leaves_nothing` |
| `tools_test.go` `KillingAWaitLeavesTheJobAndAHostThatGoesTakesIt` | `protocol.rs::killing_a_wait_leaves_the_job_and_a_host_that_goes_takes_it` |
| `tools_test.go` `AWaitEndsWhenAnAnswerIsFull` | `protocol.rs::a_wait_ends_when_an_answer_is_full` |
| `tools_test.go` `AJobIsItsOwnersAlone` | `protocol.rs::a_job_is_its_owners_alone` |
| `tools_test.go` `OnlySoManyWaitAtOnce` | `protocol.rs::only_so_many_wait_at_once` |
| `tools_test.go` `OldOutputAndOldJobsAreLetGo` | `protocol.rs::old_output_and_old_jobs_are_let_go` |
| `tools_test.go` `AWriteStaysInTheDirectoryThatItOpened` | `files.rs::a_write_stays_in_the_directory_that_it_opened` |
| `exec_test.go` `WhatAnEndedCommandLeftInItsGroupOrSessionIsKilled` | `protocol.rs::what_an_ended_command_left_in_its_group_or_session_is_killed` |
| `exec_test.go` `NothingIsKilledOnceACommandIsReaped` | none: unreachable by construction. `Running::wait` consumes the command; it is the only signaller and reaps last (no cancel callback holds the pid). |
| `exec_test.go` `TheKernelsForkCountIsRead` | none: the fork count is no longer read (F-10). |
| `exec_test.go` `OutputThatCannotBeSentStopsTheCopy` | `units.rs::output_that_cannot_be_sent_stops_the_copy` |
| `exec_test.go` `AJobThatEndsBeforeItStartsWasKilledAndDidNotFail` | `units.rs::a_job_that_ends_before_it_starts_was_killed_and_did_not_fail` |
| `exec_test.go` `AJobThatNobodyWatchesMakesNoChannelAndAWatcherIsWoken` | none: there is no channel; a job has one condvar. The wake is covered by the job_wait tests. |
| `exec_test.go` `OnlySoManyJobsRunAndAreRemembered` | `units.rs::only_so_many_jobs_run_and_are_remembered` |
| `exec_test.go` `OneWriteLargerThanTheRingKeepsItsEnd` | `units.rs::one_write_larger_than_the_ring_keeps_its_end` |
| `guest_test.go` `TheTokenFrameIsReadAndNothingAfterIt` | `units.rs::the_token_frame_is_read_and_nothing_after_it` |
| `guest_test.go` `AnEmptyOrLongTokenIsRefused` | `units.rs::an_empty_or_long_token_is_refused` |
| `guest_test.go` `AHeldGuestIsToldApart` | `units.rs::a_held_guest_is_told_apart` |
| `guest_test.go` `OnlyAHeldGuestIsCleared` | `units.rs::only_a_held_guest_is_cleared` |
| `guest_test.go` `EveryProcessIsStoppedBeforeAnyIsKilled` | `units.rs::every_process_is_stopped_before_any_is_killed` |
| `guest_test.go` `AProcessThatWillNotEndIsReported` | `units.rs::a_process_that_will_not_end_is_reported` |
| `guest_test.go` `WipeEmptiesTheTreeAndFollowsNoLink` | `units.rs::wipe_empties_the_tree_and_follows_no_link` |
| `format_test.go` `TheSourcesAreFormattedAsGofmtWould` | `cargo fmt --check` step in host-ci.yml. |

Added: `a_relative_link_inside_the_tree_is_followed`, `a_searchs_perl_classes_are_ascii`.

## Phase 227 dispositions (2026-12-28)

Against `main` `62fb624c`; full census: `.planning/phases/227-code-quality-census/227-SUMMARY.md`.

- CQ227-40 Nothing talks to the executor; guest image must ship the musl binary: **fixed** — 3ae1fa0c (#320): `agent/guests/`, `deploy/guests/Dockerfile` builds the musl binary.
- CQ227-41 `--sole`/`--hold`/`--end` tested only against a fake /proc: **fixed** — run in real guests: the job runs `--hold`, `install.sh` runs `--sole --wipe/--end`, `guests_live` 2/2 (v24 audit 219.4).
