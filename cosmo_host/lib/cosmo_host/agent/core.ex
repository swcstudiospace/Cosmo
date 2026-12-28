defmodule CosmoHost.Agent.Core do
  @moduledoc """
  The proved turn kernel behind one interface: a core is opened for a turn,
  answers one protocol frame at a time and is closed when the turn ends.

  `:agent_core` names the implementation, by default `CosmoHost.Agent.Core.Port`,
  an OS process of its own whose fault cannot take down the BEAM.
  `:agent_core_fallback`, by default `CosmoHost.Agent.Core.Nif`, is used when
  that one cannot be started (nil: there is no fallback).

  An implementation whose process ends on its own sends the process that opened
  it `{:agent_core_down, handle}`, and answers `{:error, :lost}` from then on.
  """

  alias CosmoHost.Agent.Core.{Nif, Port}

  require Logger

  @opaque t :: {module(), term()}

  @typedoc "The core's frames in order; after `:fatal` the turn cannot go on."
  @type answer :: {:ok | :fatal, [binary()]} | {:error, term()}

  @callback open(run_id :: String.t()) :: {:ok, term()} | {:error, term()}
  @callback frame(handle :: term(), payload :: binary()) :: answer()
  @callback close(handle :: term()) :: :ok

  @spec open(String.t()) :: {:ok, t()} | {:error, term()}
  def open(run_id) do
    core = Application.get_env(:cosmo_host, :agent_core, Port)

    case core.open(run_id) do
      {:ok, handle} ->
        {:ok, {core, handle}}

      {:error, reason} ->
        fallback(
          Application.get_env(:cosmo_host, :agent_core_fallback, Nif),
          core,
          reason,
          run_id
        )
    end
  end

  defp fallback(nil, _core, reason, _run_id), do: {:error, reason}
  defp fallback(core, core, reason, _run_id), do: {:error, reason}

  defp fallback(fallback, core, reason, run_id) do
    Logger.warning(
      "agent core #{inspect(core)} did not start (#{inspect(reason)}); using #{inspect(fallback)}"
    )

    with {:ok, handle} <- fallback.open(run_id), do: {:ok, {fallback, handle}}
  end

  @spec frame(t(), binary()) :: answer()
  def frame({core, handle}, payload), do: core.frame(handle, payload)

  @spec close(t() | nil) :: :ok
  def close(nil), do: :ok
  def close({core, handle}), do: core.close(handle)

  @doc "Whether `handle`, as named in `{:agent_core_down, handle}`, is this core."
  @spec handle?(t() | nil, term()) :: boolean()
  def handle?({_core, handle}, handle), do: true
  def handle?(_core, _handle), do: false
end
