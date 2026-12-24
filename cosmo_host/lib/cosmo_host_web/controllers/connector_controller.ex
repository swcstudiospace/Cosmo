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
  defp respond(conn, {:ok, envelope}) do
    if KeptTools.ok_envelope?(envelope) do
      json(conn, KeptTools.jsonable(envelope))
    else
      # A generated envelope that fails strict accounting (near
      # budget/depth) re-walks bounded instead of 500ing; only a
      # walked value passing ok_envelope?/1 renders. Walk once
      # (F-30): a second jsonable/1 call re-walks and churns the
      # truncated flag.
      walked = KeptTools.jsonable(envelope)

      # Render the walked value when the original was
      # envelope-shaped: the walker already bounded/sanitized it
      # against the shared budget. Requiring ok_envelope?/1 on
      # the walked value re-charges tool+xml+result, double-
      # charging generation's separate result walk (16M) and xml
      # render (16M), and 500s legitimate near-budget generated
      # envelopes whose twins approach the cap (F-33). A
      # non-envelope {:ok, value} still fails envelope_shaped?/1
      # here and 500s below — never wrapped unshaped.
      if envelope_shaped?(envelope) and walked_envelope?(walked) do
        json(conn, walked)
      else
        unexpected_shape(conn, {:ok, envelope})
      end
    end
  end

  defp respond(conn, {:error, %{} = envelope}) do
    if KeptTools.error_envelope?(envelope) do
      conn |> put_status(422) |> json(KeptTools.jsonable(envelope))
    else
      # Pre-W4 compat (F-4): a non-envelope map error renders 422
      # with its safe diagnostic, not a 500 shape breach.
      conn |> put_status(422) |> json(%{ok: false, error: SafeText.reason(envelope)})
    end
  end

  # No {:ok, value} compat shim: a non-envelope success falls
  # through to the unexpected-shape 500 below — enveloped or
  # errored, never unshaped (the W4 invariant).
  defp respond(conn, {:refused, why}) do
    conn |> put_status(422) |> json(%{ok: false, error: SafeText.reason(why)})
  end

  defp respond(conn, {:error, reason}) do
    conn |> put_status(422) |> json(%{ok: false, error: SafeText.reason(reason)})
  end

  defp respond(conn, other), do: unexpected_shape(conn, other)

  defp envelope_shaped?(%{"tool" => tool, "ok" => true, "result" => result, "xml" => xml} = e)
       when is_binary(tool) and is_binary(xml) and is_map(result) do
    map_size(e) == 4 and
      CosmoHost.Dispatch.tool_envelope_xml?(xml, tool, Map.delete(e, "xml"))
  end

  defp envelope_shaped?(_other), do: false

  # Shape only (keys/types): the walked value is bounded and
  # JSON-safe by construction, so strict ok_envelope?/1 byte
  # accounting must not be re-applied to it (F-33).
  defp walked_envelope?(%{"tool" => tool, "ok" => true, "result" => result, "xml" => xml} = e)
       when is_binary(tool) and is_binary(xml) and is_map(result),
       do: map_size(e) == 4

  defp walked_envelope?(_other), do: false

  defp event_xml_for_tool?(xml, tool) do
    # Match only the opening tag, mirroring KeptTools.event_xml_for_tool?/2
    # (F-9): running the regex over a whole near-budget xml raises
    # SystemLimitError instead of returning false.
    case opening_tag(xml) do
      nil ->
        false

      opening ->
        case Regex.run(~r/^<event\b[^>]*\bclass="([^"]*)"/, opening) do
          [_, klass] -> klass == xml_attr_escape(tool)
          _other -> false
        end
    end
  end

  defp opening_tag(xml) do
    head = binary_part(xml, 0, min(byte_size(xml), 4096))

    case :binary.match(head, ">") do
      {idx, 1} -> binary_part(xml, 0, idx + 1)
      :nomatch -> nil
    end
  end

  defp xml_attr_escape(s) do
    s
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
    |> String.replace("\"", "&quot;")
  end

  defp unexpected_shape(conn, other) do
    Logger.warning("connector: unexpected KeptTools result shape: #{SafeText.bounded_inspect(other)}")
    conn |> put_status(500) |> json(%{ok: false, error: "tool error: unexpected result shape"})
  end
end
