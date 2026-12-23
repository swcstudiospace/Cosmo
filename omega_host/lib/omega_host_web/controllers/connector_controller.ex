defmodule OmegaHostWeb.ConnectorController do
  @moduledoc """
  The connector surface of the host (repoint serving leg): exactly the
  kept-tool surface of `OmegaHost.KeptTools`, exposed for the
  `custom.omega-prime` connector's staged helper behind
  `OmegaHostWeb.Plugs.ConnectorAuth`. Nothing beyond the kept surface
  is reachable here — an archived tool name is refused by KeptTools
  itself, and the refusal is the answer (the rewrite archived those
  tools deliberately; they do not come back by being asked for).
  """

  use OmegaHostWeb, :controller

  alias OmegaHost.KeptTools

  def tools(conn, _params) do
    json(conn, %{"surface" => "omega-host-connector/1.0.0", "tools" => KeptTools.tools()})
  end

  def run_tool(conn, %{"tool" => tool} = params) do
    respond(
      conn,
      KeptTools.run(tool, params["args"] || %{}, authenticated_caller: conn.assigns[:connector_principal])
    )
  end

  # Result presentation mirrors HarnessController: harness results are
  # {:ok, map} | {:error, reason}; JSON gets them faithfully.
  defp respond(conn, {:ok, value}) do
    json(conn, %{ok: true, result: present(value)})
  end

  defp respond(conn, {:error, reason}) do
    conn |> put_status(422) |> json(%{ok: false, error: present(reason)})
  end

  defp present(value) when is_map(value) do
    Map.new(value, fn {k, v} -> {to_string(k), present(v)} end)
  end

  defp present(value) when is_list(value), do: Enum.map(value, &present/1)
  defp present(value) when is_tuple(value), do: value |> Tuple.to_list() |> present()

  defp present(value) when is_atom(value) and not is_nil(value) and not is_boolean(value),
    do: Atom.to_string(value)

  defp present(value), do: value
end
