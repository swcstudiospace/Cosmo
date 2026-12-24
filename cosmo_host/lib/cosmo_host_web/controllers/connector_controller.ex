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

  alias CosmoHost.KeptTools

  def tools(conn, _params) do
    json(conn, %{"surface" => "omega-host-connector/1.0.0", "tools" => KeptTools.tools()})
  end

  def run_tool(conn, %{"tool" => tool} = params) do
    respond(conn, KeptTools.run(tool, params["args"] || %{}))
  end

  # Tool results arrive already enveloped by the structured-output
  # hook in KeptTools.run/2 (W4): the envelope — %{"tool", "ok",
  # "result"/"error", "xml"} — is the response body, presented
  # faithfully. A plain-binary error is a refusal of a name outside
  # the served surface and keeps the refusal shape.
  defp respond(conn, {:ok, envelope}) when is_map(envelope) do
    json(conn, present(envelope))
  end

  defp respond(conn, {:error, envelope}) when is_map(envelope) do
    conn |> put_status(422) |> json(present(envelope))
  end

  defp respond(conn, {:ok, value}) do
    json(conn, %{ok: true, result: present(value)})
  end

  defp respond(conn, {:error, reason}) do
    conn |> put_status(422) |> json(%{ok: false, error: safe_error(reason)})
  end

  defp respond(conn, other) do
    Logger.warning("connector: unexpected KeptTools result shape: #{inspect(other)}")
    conn |> put_status(500) |> json(%{ok: false, error: "tool error: unexpected result shape"})
  end

  defp safe_error(reason) when is_binary(reason),
    do: reason |> sanitize_binary() |> String.slice(0, 500)

  defp sanitize_binary(value) when is_binary(value) do
    if String.valid?(value), do: value, else: String.replace_invalid(value, "?")
  end
  defp safe_error(reason) when is_atom(reason), do: Atom.to_string(reason)

  defp safe_error(reason) when is_tuple(reason) or is_list(reason) do
    if safe_reason_parts?(reason), do: inspect(reason) |> String.slice(0, 500), else: "tool error"
  end

  defp safe_error(_reason), do: "tool error"

  defp safe_reason_parts?(value) when is_binary(value) or is_atom(value) or is_integer(value), do: true
  defp safe_reason_parts?(value) when is_tuple(value), do: safe_reason_parts?(Tuple.to_list(value))
  defp safe_reason_parts?(value) when is_list(value), do: Enum.all?(value, &safe_reason_parts?/1)
  defp safe_reason_parts?(_value), do: false

  defp present(%DateTime{} = value), do: DateTime.to_iso8601(value)
  defp present(%NaiveDateTime{} = value), do: NaiveDateTime.to_iso8601(value)
  defp present(%Date{} = value), do: Date.to_iso8601(value)
  defp present(%Time{} = value), do: Time.to_iso8601(value)
  defp present(%_{} = value), do: value |> Map.from_struct() |> present()

  defp present(value) when is_map(value) do
    Map.new(value, fn {k, v} -> {present_key(k), present(v)} end)
  end

  defp present(value) when is_list(value), do: Enum.map(value, &present/1)
  defp present(value) when is_tuple(value), do: value |> Tuple.to_list() |> present()

  defp present(value) when is_atom(value) and not is_nil(value) and not is_boolean(value),
    do: Atom.to_string(value)

  defp present(value) when is_float(value) do
    <<_sign::1, exp::11, _frac::52>> = <<value::float>>
    if exp == 2047, do: inspect(value), else: value
  end

  defp present(value)
       when is_pid(value) or is_port(value) or is_reference(value) or is_function(value),
       do: inspect(value)

  defp present(value) when is_binary(value), do: sanitize_binary(value)

  defp present(value) when is_integer(value) or is_boolean(value) or is_nil(value),
    do: value

  defp present(value), do: inspect(value)

  defp present_key(key) when is_binary(key), do: sanitize_binary(key)
  defp present_key(key) when is_atom(key), do: to_string(key)

  defp present_key(key) do
    to_string(key)
  rescue
    Protocol.UndefinedError -> inspect(key)
  end
end
