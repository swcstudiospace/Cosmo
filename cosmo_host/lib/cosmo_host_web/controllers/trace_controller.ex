defmodule CosmoHostWeb.TraceController do
  @moduledoc """
  `GET /agent/sessions/:id/trace`: the spans `CosmoHost.Tracing` still holds
  for one session, oldest first. Behind the operator bearer pipeline.
  """

  use CosmoHostWeb, :controller

  alias CosmoHost.{Agent, Tracing}

  @session_id ~r/\Aagt-[0-9a-f]{16}\z/

  def show(conn, %{"id" => id}) do
    with true <- Regex.match?(@session_id, id),
         {:ok, _status} <- Agent.status(id) do
      json(conn, %{ok: true, spans: Tracing.recent(id <> "/")})
    else
      {:error, reason} when reason != :not_found ->
        conn |> put_status(422) |> json(%{ok: false, error: inspect(reason)})

      _ ->
        conn |> put_status(404) |> json(%{ok: false, error: "no such session"})
    end
  end
end
