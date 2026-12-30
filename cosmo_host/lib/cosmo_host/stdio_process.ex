defmodule CosmoHost.StdioProcess do
  @moduledoc """
  A third-party server spawned for one tool call (`mcp_call`, `dap_stop`).

  It sees `HOME` and `PATH` from the host's environment and nothing else. The
  child leads its own process group, and `with_port/3` kills that group when the
  call is over or the caller dies, so what the server started goes with it.
  """

  alias CosmoHost.ChildProcess

  @keep ["HOME", "PATH"]

  @doc "Run `fun` with a port on `argv`, then kill the process group."
  @spec with_port([String.t()], list(), (port() -> result)) :: result when result: term()
  def with_port([path | args], port_options, fun) do
    env = ChildProcess.unset(@keep)
    options = [:binary, :exit_status, :use_stdio, env: env, args: args] ++ port_options
    port = Port.open({:spawn_executable, path}, options)

    case Port.info(port, :os_pid) do
      {:os_pid, pid} ->
        reaper = ChildProcess.reap_on_exit(pid)

        try do
          fun.(port)
        after
          ChildProcess.kill_group(pid)
          ChildProcess.done(reaper)
        end

      nil ->
        fun.(port)
    end
  end
end
