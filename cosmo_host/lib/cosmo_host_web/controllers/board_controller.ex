defmodule CosmoHostWeb.BoardController do
  @moduledoc """
  The write API of the host board and the one-way mirror from the
  console Space.

  The connector token only reads unless the operator names a grant in
  `:allow_tools` of `CosmoHost.ConnectorSurface` (env
  `COSMO_CONNECTOR_ALLOW`): `board_write` opens the write routes,
  `board_mirror` the mirror, which can delete every row. Neither implies
  the other. A reply is the operator's and takes the operator token.

  The routes that create a row (task, wave, update, reply, call) honour an
  `Idempotency-Key` header: a retry under one key answers the same id.
  """

  use CosmoHostWeb, :controller

  alias CosmoHost.Board
  alias CosmoHost.Board.{Bridge, Flow, Write}
  alias CosmoHost.SafeText

  @max_mirror_bytes 64 * 1024 * 1024

  @writes [:create_task, :add_wave, :wave_status, :log_update] ++
            [:start_call, :complete_call, :heartbeat]

  @conflicts [:space_is_canonical, :host_is_canonical, :already_completed] ++
               [:import_in_progress, :stale_export]

  plug :require_grant, "board_write" when action in @writes
  plug :require_grant, "board_mirror" when action == :mirror

  def create_task(conn, _params),
    do: respond(conn, Write.create_task(conn.body_params, idempotency_key(conn)))

  def add_wave(conn, %{"id" => id}),
    do: with_id(conn, id, &Write.add_wave(&1, conn.body_params, idempotency_key(conn)))

  def wave_status(conn, %{"id" => id}),
    do: with_id(conn, id, &Write.set_wave_status(&1, body_param(conn, "status")))

  def log_update(conn, %{"id" => id}) do
    with_id(conn, id, &Write.log_update(&1, body_param(conn, "body"), idempotency_key(conn)))
  end

  # `delivered_to` is the session `Board.Bridge` carries the reply to.
  def reply(conn, %{"id" => id}) do
    with_id(conn, id, fn id ->
      with {:ok, result} <-
             Write.post_reply(id, body_param(conn, "body"), idempotency_key(conn)),
           do: {:ok, Map.put(result, :delivered_to, Bridge.linked(id))}
    end)
  end

  def start_call(conn, %{"id" => id}),
    do: with_id(conn, id, &Write.start_call(&1, conn.body_params, idempotency_key(conn)))

  def complete_call(conn, %{"id" => id, "call_id" => call_id}) do
    with_id(conn, id, call_id, &Write.complete_call(&1, &2, conn.body_params))
  end

  def heartbeat(conn, %{"id" => id, "call_id" => call_id}),
    do: with_id(conn, id, call_id, &Write.heartbeat_call/2)

  # The export arrives as application/octet-stream, so `Plug.Parsers` leaves
  # it unread and nothing is buffered before the token and grant checks.
  def mirror(conn, _params) do
    case read_body(conn, length: @max_mirror_bytes) do
      {:ok, body, conn} -> import_body(conn, body)
      {:more, _partial, conn} -> refuse(conn, 413, "export is too large")
      {:error, reason} -> refuse(conn, 400, SafeText.reason(reason))
    end
  end

  defp import_body(conn, body) do
    case Jason.decode(body) do
      {:ok, payload} ->
        result = Board.import_payload(payload)
        # A failed publish is logged by Flow and never fails the import.
        with {:ok, _} <- result, do: Flow.publish(:mirror, :imported, nil)
        respond(conn, result)

      {:error, _} ->
        refuse(conn, 400, "body is not JSON (send the export as application/octet-stream)")
    end
  end

  defp require_grant(conn, grant) do
    allowed =
      :cosmo_host
      |> Application.get_env(CosmoHost.ConnectorSurface, [])
      |> Keyword.get(:allow_tools, [])

    if grant in allowed do
      conn
    else
      error =
        "#{grant} is not in the connector allowlist; " <>
          "the operator opts in with COSMO_CONNECTOR_ALLOW"

      conn |> refuse(403, error) |> halt()
    end
  end

  defp idempotency_key(conn), do: conn |> get_req_header("idempotency-key") |> List.first()

  # `body_params` stays `Plug.Conn.Unfetched`, which has no `[]` access, for
  # a content type no parser reads.
  defp body_param(conn, key), do: Map.get(conn.body_params, key)

  defp with_id(conn, raw, fun) do
    case id(raw) do
      nil -> respond(conn, {:error, :not_found})
      id -> respond(conn, fun.(id))
    end
  end

  defp with_id(conn, raw, other_raw, fun) do
    case {id(raw), id(other_raw)} do
      {id, other} when is_integer(id) and is_integer(other) -> respond(conn, fun.(id, other))
      _ -> respond(conn, {:error, :not_found})
    end
  end

  defp id(raw) do
    case Integer.parse(raw) do
      {id, ""} when id > 0 -> id
      _ -> nil
    end
  end

  defp respond(conn, {:ok, result}), do: json(conn, Map.put(result, :ok, true))

  defp respond(conn, {:error, {:invalid, messages}}),
    do: refuse(conn, 400, Enum.join(messages, "; "))

  defp respond(conn, {:error, :empty_export}), do: refuse(conn, 400, "empty_export")
  defp respond(conn, {:error, :not_found}), do: refuse(conn, 404, "not_found")

  defp respond(conn, {:error, reason}) when reason in @conflicts,
    do: refuse(conn, 409, Atom.to_string(reason))

  # Whatever else the board answers is the ledger's.
  defp respond(conn, {:error, reason}), do: refuse(conn, 503, SafeText.reason(reason))

  defp refuse(conn, status, error),
    do: conn |> put_status(status) |> json(%{ok: false, error: error})
end
