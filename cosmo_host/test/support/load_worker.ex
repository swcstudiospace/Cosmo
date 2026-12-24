defmodule CosmoHost.LoadWorker do
  @moduledoc """
  A supervised worker under continuous light load (a 10 ms tick loop plus
  synchronous `ticks/0` callers). It exists so W2's supervision proof has
  something real to kill: the supervisor must raise it, under load, and
  service must continue. The test and the proof script start it themselves.
  """

  use GenServer

  @doc "Start the worker under its module name."
  @spec start_link(term()) :: GenServer.on_start()
  def start_link(_arg) do
    GenServer.start_link(__MODULE__, 0, name: __MODULE__)
  end

  @doc "Current tick count — proof the worker is alive and serving."
  @spec ticks() :: non_neg_integer()
  def ticks, do: GenServer.call(__MODULE__, :ticks)

  @impl true
  def init(count) do
    schedule_tick()
    {:ok, count}
  end

  @impl true
  def handle_call(:ticks, _from, count), do: {:reply, count, count}

  @impl true
  def handle_info(:tick, count) do
    schedule_tick()
    {:noreply, count + 1}
  end

  defp schedule_tick, do: Process.send_after(self(), :tick, 10)
end
