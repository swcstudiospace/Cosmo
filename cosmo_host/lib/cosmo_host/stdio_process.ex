defmodule CosmoHost.StdioProcess do
  @moduledoc """
  A third-party server spawned for one tool call (`mcp_call`, `dap_stop`).

  It sees `HOME` and `PATH` from the host's environment and nothing else. The
  child leads its own process group, and `with_port/3` kills that group when the
  call is over, so what the server started goes with it.
  """

  @keep ["HOME", "PATH"]

  @doc "Run `fun` with a port on `argv`, then kill the process group."
  @spec with_port([String.t()], list(), (port() -> result)) :: result when result: term()
  def with_port([path | args], port_options, fun) do
    unset =
      for {name, _value} <- System.get_env(), name not in @keep, do: {to_charlist(name), false}

    options = [:binary, :exit_status, :use_stdio, env: unset, args: args] ++ port_options
    port = Port.open({:spawn_executable, path}, options)
    os_pid = Port.info(port, :os_pid)

    try do
      fun.(port)
    after
      kill(os_pid)
    end
  end

  defp kill({:os_pid, pid}) do
    _ = System.cmd("kill", ["-KILL", "--", "-#{pid}"], stderr_to_stdout: true)
    :ok
  end

  defp kill(nil), do: :ok
end
