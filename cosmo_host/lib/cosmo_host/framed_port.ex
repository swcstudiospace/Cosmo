defmodule CosmoHost.FramedPort do
  @moduledoc """
  The wire shared by the host's JSON port programs (`CosmoHost.AgentOs`,
  `CosmoHost.Actors`): one request and one reply per `packet: 4` frame, and
  nothing of the host's environment but `HOME` and what the caller names.
  """

  @doc "Start `binary`, or `nil` when it cannot be run."
  @spec open(String.t(), [String.t()], [{String.t(), String.t()}]) :: port() | nil
  def open(binary, args, env \\ []) do
    unset =
      for {name, _value} <- System.get_env(),
          name != "HOME",
          not List.keymember?(env, name, 0),
          do: {String.to_charlist(name), false}

    named =
      for {name, value} <- env, do: {String.to_charlist(name), String.to_charlist(value)}

    options = [:binary, :exit_status, :use_stdio, packet: 4, env: unset ++ named, args: args]
    Port.open({:spawn_executable, binary}, options)
  rescue
    # A missing or unrunnable binary raises ErlangError, an empty path ArgumentError.
    _ in [ErlangError, ArgumentError] -> nil
  end

  @doc "Send one request frame and wait for its reply frame."
  @spec exchange(port(), binary(), timeout()) :: {:ok, binary()} | :error
  def exchange(port, payload, timeout) do
    Port.command(port, payload)

    receive do
      {^port, {:data, reply}} -> {:ok, reply}
      {^port, {:exit_status, _status}} -> :error
      {:EXIT, ^port, _reason} -> :error
    after
      timeout -> :error
    end
  rescue
    ArgumentError -> :error
  end

  @doc "Read a reply, taking its `\"ok\"` flag as the outcome."
  @spec decode(binary()) :: {:ok, {:ok, map()} | {:error, String.t()}} | :error
  def decode(raw) do
    case Jason.decode(raw) do
      {:ok, %{"ok" => true} = reply} ->
        {:ok, {:ok, Map.delete(reply, "ok")}}

      {:ok, %{"ok" => false, "error" => reason}} when is_binary(reason) ->
        {:ok, {:error, reason}}

      _ ->
        :error
    end
  end

  @doc "Close a port that may already be gone."
  @spec close(port() | nil) :: :ok
  def close(nil), do: :ok

  def close(port) do
    Port.close(port)
    :ok
  rescue
    # It ended by itself.
    ArgumentError -> :ok
  end
end
