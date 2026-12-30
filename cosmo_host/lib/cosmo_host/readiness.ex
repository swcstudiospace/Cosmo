defmodule CosmoHost.Readiness do
  @moduledoc """
  Whether the host can serve: one status word per dependency. A dependency
  disabled by configuration reports `"disabled"` and does not fail readiness.
  No check calls a model or probes an estate system, and each is bounded.

  `GET /ready` is public, so the report is made by this one process and kept for
  a second (`:readiness_ttl_ms`): any number of requests costs one set of checks.
  """

  use GenServer

  alias CosmoHost.Agent.{Core, Journal, Provider}
  alias CosmoHost.BootCheck
  alias CosmoHost.Connections
  alias CosmoHost.Connections.Client
  alias CosmoHost.Continuum.{Flow, Ledger}
  alias CosmoHost.SessionProvider

  @timeout_ms 2_000
  @ttl_ms 1_000
  @agent_processes [
    CosmoHost.Agent.Supervisor,
    CosmoHost.Agent.Registry,
    CosmoHost.Agent.TaskSupervisor,
    CosmoHost.Agent.SessionSupervisor,
    CosmoHost.Agent.Reviver
  ]

  @spec start_link(term()) :: GenServer.on_start()
  def start_link(arg), do: GenServer.start_link(__MODULE__, arg, name: __MODULE__)

  @doc "`%{ready: boolean, checks: %{name => \"ok\" | \"down\" | \"disabled\"}}`."
  @spec report() :: %{ready: boolean(), checks: %{String.t() => String.t()}}
  def report, do: GenServer.call(__MODULE__, :report)

  @impl true
  def init(_arg), do: {:ok, nil}

  @impl true
  def handle_call(:report, _from, cached) do
    ttl = Application.get_env(:cosmo_host, :readiness_ttl_ms, @ttl_ms)

    case cached do
      {at, report} ->
        if now() - at < ttl, do: {:reply, report, cached}, else: refresh()

      nil ->
        refresh()
    end
  end

  defp refresh do
    report = checks()
    {:reply, report, {now(), report}}
  end

  # The checks run side by side, so one deadline bounds them all.
  defp checks do
    checks =
      [
        {"agent_supervisor", &agent/0},
        {"agent_between_turns", &between_turns/0},
        {"journal", &journal/0},
        {"turn_core", &turn_core/0},
        {"provider", &provider/0},
        {"ledger", &ledger/0},
        {"nats_flow", &flow/0},
        {"connections", &connections/0}
      ]
      |> Enum.map(fn {name, fun} -> {name, Task.async(fn -> bounded(fun, "down") end)} end)
      |> Map.new(fn {name, task} -> {name, Task.await(task, :infinity)} end)

    %{ready: Enum.all?(Map.values(checks), &(&1 != "down")), checks: checks}
  end

  defp now, do: System.monotonic_time(:millisecond)

  @doc """
  Run `fun` in its own process for at most two seconds, giving `default` when
  it raises, exits or takes longer.
  """
  @spec bounded((-> result), result) :: result when result: var
  def bounded(fun, default) do
    task =
      Task.async(fn ->
        try do
          fun.()
        rescue
          _ -> default
        catch
          _, _ -> default
        end
      end)

    case Task.yield(task, @timeout_ms) || Task.shutdown(task, :brutal_kill) do
      {:ok, result} -> result
      _ -> default
    end
  end

  defp agent, do: word(Enum.all?(@agent_processes, &Process.whereis/1))

  defp between_turns, do: word(is_pid(Process.whereis(CosmoHost.Agent.BetweenTurns)))

  defp journal do
    if Journal.default() in [Journal.File, Journal.Tee],
      do: word(journal_writable?()),
      else: "disabled"
  end

  # A full or read-only disk shows only on a synced write to the journal's root.
  defp journal_writable? do
    root =
      Application.get_env(:cosmo_host, :agent_journal_dir) ||
        Path.expand("~/.omega-host/journal")

    probe = Path.join(root, ".ready-probe")

    with :ok <- File.mkdir_p(root),
         :ok <- File.write(probe, :binary.copy(<<0>>, 4096), [:sync]) do
      File.rm(probe) == :ok
    else
      _ -> false
    end
  end

  # Opening starts the port, or the fallback when the port cannot be started.
  defp turn_core do
    case Core.open("ready") do
      {:ok, core} -> word(Core.close(core) == :ok)
      {:error, _reason} -> "down"
    end
  end

  defp provider do
    case Provider.default() do
      Provider.Muse -> token(:muse)
      Provider.GrokBot -> token(:grokbot)
      _other -> "disabled"
    end
  end

  defp token(provider), do: word(BootCheck.readable?(SessionProvider.token_path(provider)))

  defp ledger do
    if Ledger.enabled?(),
      do: word(match?({:ok, _}, Ledger.query("SELECT 1"))),
      else: "disabled"
  end

  defp flow do
    enabled? = :cosmo_host |> Application.get_env(Flow, []) |> Keyword.get(:enabled, true)
    if enabled?, do: word(Flow.connected?()), else: "disabled"
  end

  defp connections do
    if Connections.enabled?(),
      do: word(Enum.all?(Connections.clients(), fn {name, _} -> Client.whereis(name) end)),
      else: "disabled"
  end

  defp word(true), do: "ok"
  defp word(false), do: "down"
end
