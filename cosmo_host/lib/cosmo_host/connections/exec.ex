defmodule CosmoHost.Connections.Exec do
  @moduledoc """
  The command runner for the connection transports (Wave 4).

  Every estate connector helper runs its on-host command under the
  system `timeout` binary with a hard cap (the helpers' own discipline:
  `timeout 60 python3 …`, `curl -m 120`, …). The transports here do the
  same: `cmd/4` runs an argv under `timeout`, `shell/2` runs a shell
  pipeline under `timeout`. Output is returned whole on exit 0; on any
  other exit the tail of the output rides the error — a transport
  failure is data for the caller, never a raise. The tail is 400 bytes
  unless `cmd/4` is given `:tail_bytes`.

  The child sees only the host variables in `@keep`, the caller's `env:` and
  the prefixes or names in `keep:` — no host secret. Past the cap it is sent
  TERM, then KILL five seconds later, and it dies with its process group when
  the caller does.
  """

  alias CosmoHost.ChildProcess

  @tail_bytes 400

  # What a shell and the toolchains need of the host's environment.
  @keep ~w(HOME PATH USER LOGNAME LANG LC_ TERM TMPDIR XDG_ SSL_CERT_FILE DEV
           MIX_HOME HEX_HOME RUSTUP_HOME CARGO_HOME CARGO_TARGET_DIR GOPATH
           BUN_INSTALL NPM_CONFIG_PREFIX PNPM_HOME UV_PYTHON_INSTALL_DIR
           ELIXIR_ERL_OPTIONS)

  # `$0` is the command and `$@` its arguments, so nothing is interpolated.
  @all_open_files ~S{ulimit -n "$(ulimit -Hn)"; exec "$0" "$@"}

  @doc """
  Run `cmd` with `args` under a `timeout_s` cap. `:tail_bytes` sets how
  much output a failure keeps and `open_files: :max` raises the child's
  soft open-file limit to the hard one. The other options are `:cd`, `:env`,
  `:stderr_to_stdout` and `:keep`. Returns `{:ok, stdout}` or
  `{:error, %{exit: code, output: tail}}`.
  """
  def cmd(cmd, args, timeout_s, opts \\ []) do
    {tail_bytes, opts} = Keyword.pop(opts, :tail_bytes, @tail_bytes)
    {open_files, opts} = Keyword.pop(opts, :open_files)

    command =
      if open_files == :max, do: ["sh", "-c", @all_open_files, cmd | args], else: [cmd | args]

    run([Integer.to_string(timeout_s) | command], opts, tail_bytes)
  end

  @doc """
  Run a shell pipeline (`sh -c`) under a `timeout_s` cap. Used only
  where the estate's own seam is a shell pipeline (the Ultrathink
  helper's on-host curl, whose connector key is extracted inside the
  shell and never crosses into this process).

  `script` is fixed text. Anything that varies goes in the `:args`
  option, which the script reads as `"$1"`, `"$2"` and so on: never
  interpolate a value into the script. The other options are those of
  `cmd/4`.

  The first `:args` element is `"$1"`. `$0` is `sh`, as it is for any
  `sh -c` call, so a call without `:args` runs exactly as it did before
  the option existed.

  Warning: `:args` values are argv entries of both `timeout` and
  `sh -c`, so any local user can read them from `ps` or
  `/proc/<pid>/cmdline` while the command runs. Never pass a secret
  through `:args`; deliver it via stdin, a `0600` file, or extract it
  inside the script (as the Ultrathink helper does).
  """
  def shell(script, timeout_s, opts \\ []) do
    {args, opts} = Keyword.pop(opts, :args, [])

    if is_list(args) and Enum.all?(args, &is_binary/1) do
      argv = [Integer.to_string(timeout_s), "sh", "-c", script, "sh" | args]
      run(argv, opts, @tail_bytes)
    else
      {:error, %{exit: -1, output: ":args must be a list of strings"}}
    end
  end

  defp run(argv, opts, tail_bytes) do
    opts = Keyword.validate!(opts, [:cd, :env, :keep, stderr_to_stdout: false])
    env = ChildProcess.unset(@keep ++ Keyword.get(opts, :keep, []), Keyword.get(opts, :env, []))

    port_options =
      [:binary, :exit_status, :use_stdio, :hide, args: ["--kill-after=5" | argv], env: env] ++
        Keyword.take(opts, [:cd]) ++
        if(opts[:stderr_to_stdout], do: [:stderr_to_stdout], else: [])

    port = Port.open({:spawn_executable, System.find_executable("timeout")}, port_options)

    # `timeout` leads the command's process group.
    reaper =
      case Port.info(port, :os_pid) do
        {:os_pid, pid} -> ChildProcess.reap_on_exit(pid)
        nil -> nil
      end

    {out, code} = collect(port, [])
    if reaper, do: ChildProcess.done(reaper)

    case code do
      0 -> {:ok, out}
      _ -> {:error, %{exit: code, output: tail(out, tail_bytes)}}
    end
  rescue
    e -> {:error, %{exit: -1, output: "exec failed: #{Exception.message(e)}"}}
  end

  defp collect(port, acc) do
    receive do
      {^port, {:data, data}} -> collect(port, [acc, data])
      {^port, {:exit_status, code}} -> {IO.iodata_to_binary(acc), code}
    end
  end

  defp tail(out, limit) when byte_size(out) <= limit, do: String.trim(out)

  defp tail(out, limit) do
    out
    |> binary_part(byte_size(out) - limit, limit)
    |> String.trim()
  end
end
