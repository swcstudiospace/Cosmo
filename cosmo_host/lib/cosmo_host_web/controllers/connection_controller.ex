defmodule CosmoHostWeb.ConnectionController do
  @moduledoc """
  The connections surface of the host (Wave 4): list the five
  connection clients with their last probe, run live reads through
  them (recording each outcome in the continuum), and kill a client
  to watch its supervisor raise it again. This is the surface this
  wave's receipts were driven through.
  """

  use CosmoHostWeb, :controller

  alias CosmoHost.Connections
  alias CosmoHost.Connections.Continuum, as: ConnectionsContinuum
  alias CosmoHost.SafeText

  def index(conn, _params) do
    json(conn, %{connections: Connections.status()})
  end

  def probe(conn, params) do
    names =
      case params["name"] do
        nil -> Connections.names()
        name -> [name]
      end

    results =
      Enum.map(names, fn name ->
        case Connections.resolve(name) do
          {:ok, atom} ->
            result = Connections.probe(atom)
            record = ConnectionsContinuum.record(name, result)

            %{
              "name" => name,
              "probe" => Connections.format_result(result),
              "continuum" => format_record(record)
            }

          :error ->
            %{"name" => name, "error" => "unknown connection"}
        end
      end)

    json(conn, %{results: results})
  end

  def kill(conn, %{"name" => name}) do
    case Connections.resolve(name) do
      {:ok, atom} ->
        case Connections.kill(atom) do
          {:ok, pids} -> json(conn, Map.merge(%{"name" => name, "restarted" => true}, pids))
          {:error, reason} -> conn |> put_status(422) |> json(%{error: reason})
        end

      :error ->
        conn |> put_status(404) |> json(%{error: "unknown connection: #{name}"})
    end
  end

  defp format_record({:ok, record}), do: record
  defp format_record({:error, reason}), do: %{"error" => SafeText.reason(reason)}
end
