defmodule CosmoHost.Agent.Core.Nif do
  @moduledoc "The turn kernel twin inside the BEAM, through `CosmoHost.Native`."

  @behaviour CosmoHost.Agent.Core

  alias CosmoHost.Native

  @impl true
  def open(_run_id) do
    {:ok, Native.turn_new()}
  rescue
    _ -> {:error, :native_unavailable}
  catch
    _, _ -> {:error, :native_unavailable}
  end

  @impl true
  def frame(turn, payload) do
    case Native.turn_frame(turn, payload) do
      {:fatal, frames} -> {:fatal, frames}
      {_tag, frames} -> {:ok, frames}
    end
  rescue
    _ -> {:error, :native_unavailable}
  catch
    _, _ -> {:error, :native_unavailable}
  end

  # The turn is freed with its last reference.
  @impl true
  def close(_turn), do: :ok
end
