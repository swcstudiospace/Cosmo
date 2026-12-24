defmodule CosmoHostWeb.ConnectorController do
  @moduledoc """
  The connector surface of the host (repoint serving leg): exactly the
  kept-tool surface of `CosmoHost.KeptTools`, exposed for the
  `custom.omega-prime` connector's staged helper behind
  `CosmoHostWeb.Plugs.ConnectorAuth`. Nothing beyond the kept surface
  is reachable here — an archived tool name is refused by KeptTools
  itself, and the refusal is the answer (the rewrite archived those
  tools deliberately; they do not come back by being asked for).
  """

  use CosmoHostWeb, :controller

  require Logger

  alias CosmoHost.KeptTools
  alias CosmoHost.SafeText

  def tools(conn, _params) do
    json(conn, %{"surface" => "omega-host-connector/1.0.0", "tools" => KeptTools.tools()})
  end

  def run_tool(conn, %{"tool" => tool} = params) do
    respond(conn, KeptTools.run(tool, params["args"] || %{}))
  end

  # Tool results arrive already enveloped and JSON-shaped by the
  # structured-output hook in KeptTools.run/2 (W4): render the
  # envelope directly. A plain-binary error is a refusal of a name
  # outside the served surface and keeps the refusal shape.
  # jsonable/1 even here: a caller bypassing KeptTools (mock,
  # future internal path) must not crash Jason on pid/tuple/
  # atom-keyed maps instead of getting a rendered response.
  # A non-envelope {:ok, value} is NOT wrapped unshaped: it falls
  # through to the unexpected-shape 500 below (enveloped or errored,
  # never unshaped).
  defp respond(conn, {:ok, %{"tool" => _, "xml" => _} = envelope}) do
    json(conn, KeptTools.jsonable(envelope))
  end

  defp respond(conn, {:error, %{"tool" => _, "xml" => _} = envelope}) do
    conn |> put_status(422) |> json(KeptTools.jsonable(envelope))
  end

  # Compat shim (pre-W4 contract): a non-envelope {:ok, value}
  # keeps the legacy %{ok: true, result: ...} wrapper instead of
  # falling through to the unexpected-shape 500. Envelope success
  # above already carries the same ok/result keys additively.
  defp respond(conn, {:ok, value}) do
    json(conn, %{ok: true, result: KeptTools.jsonable(value)})
  end

  defp respond(conn, {:refused, why}) do
    conn |> put_status(422) |> json(%{ok: false, error: SafeText.reason(why)})
  end

  defp respond(conn, {:error, reason}) do
    conn |> put_status(422) |> json(%{ok: false, error: SafeText.reason(reason)})
  end

  defp respond(conn, other) do
    Logger.warning("connector: unexpected KeptTools result shape: #{SafeText.bounded_inspect(other)}")
    conn |> put_status(500) |> json(%{ok: false, error: "tool error: unexpected result shape"})
  end
end
