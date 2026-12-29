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
  """

  @tail_bytes 400

  # `$0` is the command and `$@` its arguments, so nothing is interpolated.
  @all_open_files ~S{ulimit -n "$(ulimit -Hn)"; exec "$0" "$@"}

  @doc """
  Run `cmd` with `args` under a `timeout_s` cap. `:tail_bytes` sets how
  much output a failure keeps and `open_files: :max` raises the child's
  soft open-file limit to the hard one; other options are passed to
  `System.cmd/3` (e.g. `cd: repo_path`). Returns `{:ok, stdout}` or
  `{:error, %{exit: code, output: tail}}`.
  """
  def cmd(cmd, args, timeout_s, opts \\ []) do
    {tail_bytes, opts} = Keyword.pop(opts, :tail_bytes, @tail_bytes)
    {open_files, opts} = Keyword.pop(opts, :open_files)

    command =
      if open_files == :max, do: ["sh", "-c", @all_open_files, cmd | args], else: [cmd | args]

    run("timeout", [Integer.to_string(timeout_s) | command], opts, tail_bytes)
  end

  @doc """
  Run a shell pipeline (`sh -c`) under a `timeout_s` cap. Used only
  where the estate's own seam is a shell pipeline (the Ultrathink
  helper's on-host curl, whose connector key is extracted inside the
  shell and never crosses into this process).

  `script` is fixed text. Anything that varies goes in the `:args`
  option, which the script reads as `"$1"`, `"$2"` and so on: never
  interpolate a value into the script. Other options are passed to
  `System.cmd/3`.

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
      run("timeout", argv, opts, @tail_bytes)
    else
      {:error, %{exit: -1, output: ":args must be a list of strings"}}
    end
  end

  defp run(executable, argv, opts, tail_bytes) do
    case System.cmd(executable, argv, opts) do
      {out, 0} -> {:ok, out}
      {out, code} -> {:error, %{exit: code, output: tail(out, tail_bytes)}}
    end
  rescue
    e -> {:error, %{exit: -1, output: "exec failed: #{Exception.message(e)}"}}
  end

  defp tail(out, limit) when byte_size(out) <= limit, do: String.trim(out)

  defp tail(out, limit) do
    out
    |> binary_part(byte_size(out) - limit, limit)
    |> String.trim()
  end
end
