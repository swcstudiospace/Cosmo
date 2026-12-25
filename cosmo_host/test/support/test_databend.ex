defmodule CosmoHost.TestDatabend do
  @moduledoc """
  A stand-in for Databend's HTTP query API: enables the continuum ledger
  against it for one test (which must not be async) and restores the
  configuration afterwards.

  `handler` receives the SQL of a query, or `{:page, path}` for a result page,
  and returns the rows, `{:error, message}` or `{:response, body}`.
  """

  @behaviour Plug

  import ExUnit.Callbacks

  alias CosmoHost.Continuum.Ledger

  def start!(tmp_dir, handler) do
    server =
      start_supervised!(
        {Bandit, plug: {__MODULE__, handler}, port: 0, ip: :loopback, startup_log: false}
      )

    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
    password = Path.join(tmp_dir, "password")
    File.write!(password, "not-a-real-password\n")
    previous = Application.fetch_env(:cosmo_host, Ledger)

    Application.put_env(:cosmo_host, Ledger,
      enabled: true,
      url: "http://127.0.0.1:#{port}",
      password_path: password
    )

    on_exit(fn ->
      case previous do
        {:ok, old} -> Application.put_env(:cosmo_host, Ledger, old)
        :error -> Application.delete_env(:cosmo_host, Ledger)
      end
    end)
  end

  @impl true
  def init(handler), do: handler

  @impl true
  def call(%{method: "GET"} = conn, handler),
    do: reply(conn, handler.({:page, conn.request_path}))

  def call(conn, handler) do
    {:ok, body, conn} = Plug.Conn.read_body(conn)
    reply(conn, handler.(Jason.decode!(body)["sql"]))
  end

  defp reply(conn, result) do
    body =
      case result do
        rows when is_list(rows) -> %{"state" => "Succeeded", "data" => rows}
        {:error, message} -> %{"state" => "Failed", "error" => %{"message" => message}}
        {:response, body} -> body
      end

    conn
    |> Plug.Conn.put_resp_content_type("application/json")
    |> Plug.Conn.send_resp(200, Jason.encode!(body))
  end
end
