<!-- openwiki:v1 {"module":"cosmo_host/native/cosmo_executor/src (2/2)","sourcesHash":"dba6f12b20cecb4fe356c1c753fd6910a934900f5bd1e2e9b501d6fe249017c8","sourceSha":"b1947a4830e8d44cd68308721d55a4344c60a860","sources":["cosmo_host/native/cosmo_executor/src/sys.rs"]} -->
# cosmo_host/native/cosmo_executor/src (2/2)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase provides low-level Linux file-descriptor, filesystem, polling, process, and randomness operations for the crate in `cosmo_host/native/cosmo_executor/src/sys.rs`.

## Interface

All items are `pub(crate)`; no public exports are shown.

- `RESOLVE_NO_XDEV`: resolve flag passed by callers into `openat2_call`.
- `open_beneath(dir, path, flags)` and `open_on_mount(dir, path, flags)`: open a path relative to `dir`; the latter additionally requests no mount crossing. Both call the private `open_resolved`.
- `openat2_call(dir, path, flags, resolve)`: direct `openat2` wrapper.
- `open_walked(dir, path, flags, one_mount)`: component-by-component fallback implementation used by `open_resolved`.
- `open_at(dir, name, flags, mode)`, `mkdir_at`, `unlink_at`, `link_in`, `rename_in`, and `rename_at`: `openat`, `mkdirat`, `unlinkat`, `linkat`, and `renameat` wrappers. `link_in` and `rename_in` operate within one directory.
- `fstat(fd)` and `lstat_at(dir, name)`: return `libc::stat`; `lstat_at` uses `AT_SYMLINK_NOFOLLOW`.
- `event()`, `buffered(fd)`, `signal_event(fd)`: create a nonblocking close-on-exec eventfd, query readable bytes with `FIONREAD`, and write `1u64` to an eventfd.
- `pidfd(pid)`, `pollfd(fd)`, `poll(fds, deadline)`, and `kill(pid, signal)`: process-descriptor, polling, and signal wrappers.
- `fill(into, source)`, `random::<​N>()`, and `hex(bytes)`: repeatedly fill a buffer, obtain kernel random bytes, and produce lowercase hexadecimal.

Callers outside this file are not shown.

## Contracts

- Negative `libc::c_int` results become `io::Error::last_os_error()`. Byte strings containing an interior NUL become `EINVAL` before a syscall is made.
- `openat2_call` always adds `O_CLOEXEC`, uses mode `0`, and combines the caller’s resolve value with `RESOLVE_BENEATH` and `RESOLVE_NO_MAGICLINKS`. It retries `EAGAIN` while its counter is below 128.
- `open_resolved` falls back to `open_walked` only when `openat2` returns `ENOSYS`; other errors are returned directly. Under `#[cfg(test)]`, `openat2` also returns `ENOSYS` when `COSMO_TEST_NO_OPENAT2` is set, but `openat2_call` itself does not check that variable.
- `open_walked` returns `ENOENT` for an empty path, `EXDEV` for a leading `/`, an escaping `..`, an absolute link target, or—when `one_mount` is true—a differing mount ID. It returns `ENOTDIR` for a non-directory intermediate component and `ELOOP` after more than 40 link traversals.
- In `open_walked`, intermediate components are opened with `O_PATH | O_NOFOLLOW` and inspected before descent. A final symlink is followed unless `O_NOFOLLOW` was requested; if the final open race exposes a symlink, that component is pushed back and walked again.
- `mount_id` requires the `STATX_MNT_ID` mask bit and returns `ENOSYS` when it is absent. `read_link` returns `ENOENT` for a zero-length result and `ENAMETOOLONG` when the target fills its `PATH_MAX` buffer.
- `open_at` always adds `O_CLOEXEC`. `unlink_at` selects `AT_REMOVEDIR` only when `directory` is true.
- `poll` retries interruption, rounds a remaining deadline up to whole milliseconds, caps the timeout at `i32::MAX`, returns `true` when descriptors are ready, and returns `false` only after the supplied deadline has passed. With no deadline it passes timeout `-1`.
- `fill` retries interruption, advances by partial reads, and returns `UnexpectedEof` on a zero-length read. `signal_event` ignores the result of its write and returns nothing.

## Connections

The file depends only on `std` and `libc` as shown. It uses `CString`, borrowed and owned file descriptors, `Instant`/`Duration`, and direct syscalls for `openat2`, `statx`, and `pidfd_open`, alongside `libc` calls for filesystem operations, `eventfd`, `ioctl`, `poll`, `kill`, `write`, and `getrandom`.

## Review notes

Check that every successful raw descriptor is converted to `OwnedFd` exactly once and that failed results are not converted. Review changes to `OpenHow` and `Statx` layout, the size passed to `openat2`, and the mount-ID offset. Compare any `open_walked` change against `openat2` behaviour for `..`, relative and absolute symlinks, trailing slashes, mount boundaries, `O_NOFOLLOW`, and replacement between inspection and final open. Also verify the `EAGAIN` retry bound and that polling deadline rounding does not busy-wait or wait past the intended cap.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/cosmo_executor/src/sys.rs`
