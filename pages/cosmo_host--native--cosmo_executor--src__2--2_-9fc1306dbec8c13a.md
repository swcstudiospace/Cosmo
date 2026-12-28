<!-- openwiki:v1 {"module":"cosmo_host/native/cosmo_executor/src (2/2)","sourcesHash":"9599972c31382bb09245c9a657b21c33ca69238dce31f19b57ed02c61988c727","sourceSha":"3ae1fa0ccd2d24d314d10f3df7900edb2ecda76e","sources":["cosmo_host/native/cosmo_executor/src/sys.rs"]} -->
# cosmo_host/native/cosmo_executor/src (2/2)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase provides crate-internal Linux system-call helpers for path resolution below a directory, filesystem operations, process signalling, polling, and random bytes in `cosmo_host/native/cosmo_executor/src/sys.rs`.

## Interface

All exports in `cosmo_host/native/cosmo_executor/src/sys.rs` are `pub(crate)`; callers outside the file are not shown in the given source.

- Path opening: `RESOLVE_NO_XDEV`, `open_beneath`, `open_on_mount`, `openat2_call`, and `open_walked`. Internally, `open_beneath` and `open_on_mount` call `open_resolved`; `open_resolved` calls `openat2`, falling back to `open_walked`; `openat2` calls `openat2_call`.
- Filesystem operations: `open_at`, `fstat`, `lstat_at`, `mkdir_at`, `unlink_at`, `link_in`, `rename_in`, and `rename_at`. `rename_in` delegates to `rename_at` with the same directory for both sides.
- Process and descriptor helpers: `event`, `signal_event`, `pidfd`, `pollfd`, `poll`, and `kill`.
- Byte helpers: `fill`, `random`, and `hex`.

Private helpers include `checked`, `owned`, `c`, `open_resolved`, `openat2`, `push_components`, `read_link`, and `mount_id`.

## Contracts

- `checked` converts a negative `libc::c_int` result into `io::Error::last_os_error()`. `c` converts byte strings to `CString` and maps an interior NUL byte to `EINVAL`.
- `openat2_call` always adds `O_CLOEXEC`, uses mode `0`, and always sets `RESOLVE_BENEATH | RESOLVE_NO_MAGICLINKS`, plus any caller-supplied resolve flag. It retries `EAGAIN` while `tries <​ 128`. Under `#[cfg(test)]`, `openat2` returns `ENOSYS` when `COSMO_TEST_NO_OPENAT2` is set.
- `open_resolved` falls back to `open_walked` only on `ENOSYS`; other errors are returned unchanged. `open_on_mount` adds `RESOLVE_NO_XDEV`; `open_beneath` does not.
- `open_walked` rejects an empty path with `ENOENT` and a leading `/` with `EXDEV`. It walks one component at a time using `O_PATH | O_NOFOLLOW`, reads symlinks itself via `read_link`, and pushes their targets back onto the work stack. A `..` that would leave the entered directories, or an absolute symlink target, fails with `EXDEV`. More than 40 followed links fails with `ELOOP`. A non-directory intermediate component fails with `ENOTDIR`. A trailing `/` is treated as a final `.` component.
- In `open_walked`, when `one_mount` is set, `mount_id` of the starting directory is captured and every entered directory and the final opened descriptor is checked against it; a mismatch fails with `EXDEV`. `mount_id` uses `statx` with `STATX_MNT_ID` and returns `ENOSYS` if the mask does not report a mount ID.
- The final component in `open_walked` is opened with the caller's flags plus `O_NOFOLLOW`; if it has become a symlink since the earlier check and `O_NOFOLLOW` was not requested, it is pushed back and followed instead of returned. `O_NOFOLLOW` from the caller suppresses that.
- `read_link` uses a `PATH_MAX` buffer; a zero-length result fails with `ENOENT`, and a result filling the whole buffer fails with `ENAMETOOLONG`.
- `open_at` always adds `O_CLOEXEC`. `lstat_at` uses `AT_SYMLINK_NOFOLLOW`. `unlink_at` uses `AT_REMOVEDIR` only when `directory` is true. `link_in` links within a single directory with flags `0`.
- `event` creates an `eventfd` with `EFD_CLOEXEC | EFD_NONBLOCK`. `signal_event` writes one `u64` value of `1` and discards the result.
- `poll` returns `true` when any descriptor is ready and `false` only when the deadline has passed; with no deadline it waits indefinitely. It loops on `Interrupted`, rounds the remaining timeout up to whole milliseconds, and caps it at `i32::MAX`.
- `fill` loops over partial reads, retries on `Interrupted`, and returns `UnexpectedEof` on a zero-length read. `random` fills its array through `fill` using `getrandom` with flags `0`. `hex` emits two lowercase hex digits per byte.

## Connections

`cosmo_host/native/cosmo_executor/src/sys.rs` depends on `std::ffi::CString`, `std::io`, `std::os::fd`, and `std::time`, and on `libc` for `openat2`, `statx`, `openat`, `fstat`, `fstatat`, `mkdirat`, `unlinkat`, `linkat`, `renameat`, `readlinkat`, `eventfd`, `write`, `pidfd_open`, `poll`, `kill`, and `getrandom`.

## Review notes

- Check that `O_CLOEXEC` is preserved on every descriptor-creating path, including the `open_walked` fallback and its intermediate `O_PATH` opens.
- Check parity between the `openat2` path and `open_walked` for `EXDEV`, `ELOOP`, `ENOTDIR`, `ENOENT`, `O_NOFOLLOW`, trailing-slash, and cross-mount behaviour, since the fallback is exercised through the `COSMO_TEST_NO_OPENAT2` test hook.
- Check the `OpenHow` and `Statx` struct layouts against the sizes and offsets the syscalls expect, and that the mount-ID mask check is not weakened.
- Check the race handling between the `O_PATH` inspection and the final open in `open_walked`, including the relink detection via `fstat`, `ELOOP`/`ENOTDIR`, and `lstat_at`.
- Check that symlink counting still bounds total followed links, that `..` cannot escape the entered-directory stack, and that failed opens do not leak the `O_PATH` descriptors held in `entered`.
- Check error propagation from `mount_id` and `fstat` inside `open_walked`, the `EAGAIN` retry bound in `openat2_call`, and deadline rounding in `poll`.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/cosmo_executor/src/sys.rs`
