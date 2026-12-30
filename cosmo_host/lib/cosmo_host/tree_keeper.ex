defmodule CosmoHost.TreeKeeper do
  @moduledoc """
  Keeps one supervision tree isolated from its parent.

  A crash loop exhausts the tree's restart intensity and ends the
  tree. This process then starts it again after a backoff, so the
  failure never counts against the parent supervisor and cannot
  take down what runs beside it.

  Options: `:name` of the keeper, `:tree_name` of the supervisor it
  keeps, that supervisor's `:children` and `:strategy`, and the
  `:label` it is logged under.
  """

  use GenServer

  require Logger

  @min_backoff_ms 1_000
  @max_backoff_ms 30_000
  @stable_ms 60_000

  def child_spec(opts) do
    %{
      id: Keyword.fetch!(opts, :name),
      start: {__MODULE__, :start_link, [opts]},
      shutdown: :infinity,
      type: :supervisor
    }
  end

  @doc "Start the keeper and, under it, the tree."
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts),
    do: GenServer.start_link(__MODULE__, opts, name: Keyword.fetch!(opts, :name))

  @impl true
  def init(opts) do
    Process.flag(:trap_exit, true)

    state = %{
      children: Keyword.fetch!(opts, :children),
      strategy: Keyword.fetch!(opts, :strategy),
      tree_name: Keyword.fetch!(opts, :tree_name),
      label: Keyword.fetch!(opts, :label),
      tree: nil,
      backoff_ms: @min_backoff_ms,
      started_at: 0
    }

    {:ok, start_tree(state)}
  end

  @impl true
  # A deliberate stop stays stopped. A tree that gave up exits `:shutdown`.
  def handle_info({:EXIT, pid, :normal}, %{tree: pid} = state),
    do: {:noreply, %{state | tree: nil}}

  def handle_info({:EXIT, pid, reason}, %{tree: pid} = state) do
    stable? = System.monotonic_time(:millisecond) - state.started_at > @stable_ms
    backoff_ms = if stable?, do: @min_backoff_ms, else: state.backoff_ms

    Logger.error("#{state.label} stopped (#{inspect(reason)}); restarting in #{backoff_ms}ms")
    Process.send_after(self(), :start, backoff_ms)

    {:noreply, %{state | tree: nil, backoff_ms: min(backoff_ms * 2, @max_backoff_ms)}}
  end

  def handle_info(:start, %{tree: nil} = state), do: {:noreply, start_tree(state)}
  def handle_info(_other, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, %{tree: tree}) do
    if tree, do: Supervisor.stop(tree, :shutdown)
  end

  defp start_tree(state) do
    opts = [strategy: state.strategy, name: state.tree_name]

    case Supervisor.start_link(state.children, opts) do
      {:ok, tree} ->
        %{state | tree: tree, started_at: System.monotonic_time(:millisecond)}

      {:error, reason} ->
        Logger.error("#{state.label} failed to start: #{inspect(reason)}")
        Process.send_after(self(), :start, state.backoff_ms)
        %{state | backoff_ms: min(state.backoff_ms * 2, @max_backoff_ms)}
    end
  end
end
