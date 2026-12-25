defmodule CosmoHostWeb.ContinuumController do
  @moduledoc """
  The continuum surface of the host (Wave 3): seed evidence receipts,
  drive scenarios through the phase machine under the SPEC §6 driver
  discipline, run the reconciler on demand, and read nodes + the
  held/gated board. This is the surface the conformance kit's adapter
  shim drives — the same scenario JSON shape the kernel's reference
  driver takes.
  """
  use CosmoHostWeb, :controller

  alias CosmoHost.Continuum.{Driver, Ledger, Node, Reconciler}

  require Logger

  def seed_receipt(
        conn,
        %{"receipt_id" => id, "tool" => tool, "outcome" => outcome, "detail" => detail} = params
      ) do
    case Driver.seed_receipt(id, tool, outcome, detail, params["correlation_id"] || "") do
      {:ok, result} -> json(conn, result)
      {:error, reason} -> conn |> put_status(422) |> json(%{error: inspect(reason)})
    end
  end

  def drive(conn, params) do
    scenario = params["scenario"] || params

    case Driver.drive(scenario) do
      {:ok, out} -> json(conn, out)
      {:error, message} -> conn |> put_status(422) |> json(%{error: message})
    end
  end

  def reconcile(conn, params) do
    case Reconciler.reconcile_now(params["prefix"] || "") do
      {:error, reason} ->
        conn |> put_status(500) |> json(%{ok: false, error: inspect(reason)})

      report ->
        json(conn, report)
    end
  end

  def node(conn, %{"node_id" => node_id}) do
    case Node.whereis(node_id) do
      pid when is_pid(pid) ->
        case Node.read(node_id) do
          {:ok, machine} ->
            json(conn, %{
              node_id: node_id,
              state: machine["state"],
              history: machine["context"]["history"],
              source: "process"
            })

          {:error, reason} ->
            unavailable(conn, node_id, reason)
        end

      nil ->
        case Ledger.fetch_snapshot_row(node_id) do
          {:ok, {state, snapshot}} ->
            json(conn, %{
              node_id: node_id,
              state: state,
              history: snapshot["context"]["history"],
              source: "snapshot"
            })

          :none ->
            conn |> put_status(404) |> json(%{error: "no such node: #{node_id}"})

          {:error, reason} ->
            unavailable(conn, node_id, reason)
        end
    end
  end

  # Ledger errors can carry endpoint and response details: log them, never send them.
  defp unavailable(conn, node_id, reason) do
    Logger.warning("continuum node #{inspect(node_id)} unavailable: #{inspect(reason)}")
    conn |> put_status(503) |> json(%{ok: false, error: "node unavailable"})
  end

  def board(conn, params) do
    case Ledger.held_gated(params["prefix"] || "") do
      {:ok, rows} -> json(conn, %{board: rows})
      {:error, reason} -> conn |> put_status(422) |> json(%{error: inspect(reason)})
    end
  end
end
