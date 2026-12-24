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
    case CosmoHost.Native.kernel_version() do
      version when is_binary(version) and version != "" -> "loaded"
      _other -> "error"
    end
  rescue
    _ -> "error"
  end
end
