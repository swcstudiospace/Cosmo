defmodule CosmoHostWeb.HealthController do
  use CosmoHostWeb, :controller

  @doc "Liveness/readiness of the host itself — no model, no plane, just the BEAM."
  def index(conn, _params) do
    json(conn, %{
      status: "ok",
      app: "cosmo_host",
      version: "0.1.0",
      node: Node.self() |> Atom.to_string(),
      native: native_status(),
      time: DateTime.utc_now() |> DateTime.to_iso8601()
    })
  end

  defp native_status do
    if is_binary(CosmoHost.Native.kernel_version()), do: "loaded", else: "error"
  rescue
    _ -> "not_loaded"
  end
end
