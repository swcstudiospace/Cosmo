defmodule CosmoHostWeb.ConnectorController do
  @moduledoc """
  The connector surface of the host (repoint serving leg): the kept
  tools of `CosmoHost.KeptTools`, exposed for the `custom.omega-prime`
  connector's staged helper behind `CosmoHostWeb.Plugs.ConnectorAuth`.
  Nothing beyond the kept surface is reachable here — an archived tool
  name is refused by KeptTools itself, and the refusal is the answer
  (the rewrite archived those tools deliberately; they do not come back
  by being asked for).

  The connector token holds only `KeptTools.read_tools/0`. A sensitive
  read (`KeptTools.sensitive_tools/0`), a tool that writes, executes or
  reaches outside, and any promoted forged tool are each a 403 unless the operator names it in `:allow_tools` of
  `CosmoHost.ConnectorSurface` (env `COSMO_CONNECTOR_ALLOW`).
  """

  use CosmoHostWeb, :controller

  require Logger

  alias CosmoHost.KeptTools
  alias CosmoHost.SafeText

  def tools(conn, _params) do
    granted = granted()
    held = Enum.filter(KeptTools.tools(), &(&1 in KeptTools.read_tools() or &1 in granted))
    json(conn, %{"surface" => "omega-host-connector/1.0.0", "tools" => held})
  end

  def run_tool(conn, %{"tool" => tool} = params) do
    case KeptTools.run_scoped(tool, params["args"] || %{}, granted()) do
      {:forbidden, name} ->
        error =
          "#{name} is not in the connector allowlist (non-sensitive reads by default); " <>
            "the operator opts in with COSMO_CONNECTOR_ALLOW"

        conn |> put_status(403) |> json(%{ok: false, error: error})

      result ->
        respond(conn, result)
    end
  end

  defp granted do
    :cosmo_host
    |> Application.get_env(CosmoHost.ConnectorSurface, [])
    |> Keyword.get(:allow_tools, [])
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
      {walked, truncated_flag} = KeptTools.jsonable_with_flag(envelope)

      # Render the walked value only when its xml twin survived
      # the shared-budget walk intact (== the proven original):
      # a sliced xml ("...", no </event>) is not renderable.
      # Genuine near-budget envelopes (F-33) whose xml was sliced
      # fall back to a small note envelope instead of shipping
      # the malformed twin. A non-envelope {:ok, value} still
      # fails envelope_shaped?/1 and 500s — never unshaped.
      cond do
        envelope_shaped?(envelope) and walked_envelope?(walked) and
            walked["xml"] == envelope["xml"] ->
          # Stamp before rendering (F-8): a truncated walk must
          # re-render xml from the stamped payload so both twins
          # represent the same value.
          case render_stamped(walked, truncated_flag) do
            nil ->
              conn
              |> put_status(422)
              |> json(%{
                "tool" => walked["tool"],
                ok: false,
                error: "tool output exceeded the response size budget and was truncated"
              })

            stamped ->
              json(conn, stamped)
          end

        envelope_shaped?(envelope) ->
          # Never discard the result for a generic note (F-11):
          # re-render xml from the walked payload; if even that
          # cannot render, refuse explicitly at 422 (ok=false).
          # Stamp first (F-8) so xml carries truncated too.
          case render_stamped(walked, true) do
            nil ->
              conn
              |> put_status(422)
              |> json(%{
                "tool" => walked["tool"],
                ok: false,
                error: "tool output exceeded the response size budget and was truncated"
              })

            refreshed ->
              json(conn, refreshed)
          end

        true ->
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

  # A plain-binary refusal (unknown/archived/shadow tool).
  defp respond(conn, {:error, reason}) do
    conn |> put_status(422) |> json(%{ok: false, error: SafeText.reason(reason)})
  end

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

  # Re-render the xml twin from the walked (sliced) payload so
  # the client keeps the walked result, never a malformed <event>
  # and never a generic note replacing real data (F-11).
  defp refreshed_envelope(%{"tool" => tool} = walked) when is_binary(tool) do
    case CosmoHost.Dispatch.xml_tool_envelope(tool, Map.delete(walked, "xml")) do
      {:ok, xml} -> Map.put(walked, "xml", xml)
      _other -> nil
    end
  end

  defp refreshed_envelope(_other), do: nil

  # Stamp truncated into result BEFORE rendering xml (F-8), so
  # JSON and XML twins represent the same value.
  defp render_stamped(walked, true), do: walked |> stamp_truncated(true) |> refreshed_envelope()
  defp render_stamped(walked, _flag), do: walked

  # Truncation flag is the return value of the walk that produced
  # `walked` (F-10), passed by the caller — no process dict.
  defp stamp_truncated(%{"result" => result} = walked, true) when is_map(result) do
    Map.put(walked, "result", Map.put(result, "truncated", true))
  end

  defp stamp_truncated(walked, _flag), do: walked

  defp unexpected_shape(conn, other) do
    Logger.warning(
      "connector: unexpected KeptTools result shape: #{SafeText.bounded_inspect(other)}"
    )

    conn |> put_status(500) |> json(%{ok: false, error: "tool error: unexpected result shape"})
  end
end
