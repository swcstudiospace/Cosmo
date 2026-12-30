defmodule CosmoHost.ChildProcess do
  @moduledoc """
  What every command the host spawns gets: an environment without the host's
  secrets, and death with its process group when its caller dies.

  The scrub is not a boundary — a child of the same user can still read the
  host's `/proc` entry and files; only a jail closes that.
  """

  @doc """
  A `Port.open/2` `:env` list that unsets every host variable except those in
  `keep` (an entry ending in `_` keeps the whole prefix), then applies `set`,
  where a `nil` value unsets.
  """
  @spec unset([String.t()], [{String.t(), String.t() | nil}]) ::
          [{charlist(), charlist() | false}]
  def unset(keep, set \\ []) do
    unset =
      for {name, _value} <- System.get_env(),
          not kept?(name, keep),
          not List.keymember?(set, name, 0),
          do: {String.to_charlist(name), false}

    named =
      for {name, value} <- set,
          do: {String.to_charlist(name), if(value, do: String.to_charlist(value), else: false)}

    unset ++ named
  end

  defp kept?(name, keep) do
    Enum.any?(keep, fn entry ->
      name == entry or (String.ends_with?(entry, "_") and String.starts_with?(name, entry))
    end)
  end

  @doc """
  Kill the process group `os_pid` leads if the calling process dies before it
  calls `done/1`, so a cancelled caller leaves nothing running.
  """
  @spec reap_on_exit(non_neg_integer()) :: pid()
  def reap_on_exit(os_pid) do
    caller = self()

    # Not linked: it has to outlive a killed caller.
    spawn(fn ->
      ref = Process.monitor(caller)

      receive do
        :done -> :ok
        {:DOWN, ^ref, :process, _pid, _reason} -> kill_group(os_pid)
      end
    end)
  end

  @doc "The caller has seen to the process group itself."
  @spec done(pid()) :: :ok
  def done(reaper) do
    send(reaper, :done)
    :ok
  end

  @doc "SIGKILL the process group `os_pid` leads."
  @spec kill_group(non_neg_integer()) :: :ok
  def kill_group(os_pid) do
    # The shell's own `kill`: not every system has the program.
    args = ["-c", ~S(kill -KILL "-$1"), "sh", "#{os_pid}"]
    _ = System.cmd("/bin/sh", args, stderr_to_stdout: true)
    :ok
  end
end
