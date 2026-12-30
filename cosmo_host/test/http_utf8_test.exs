defmodule CosmoHost.HttpUtf8Test do
  @moduledoc "The HTTP clients read response bodies as bytes, so non-ASCII text survives."
  use ExUnit.Case, async: false

  alias CosmoHost.Connections
  alias CosmoHost.Connections.Substrate
  alias CosmoHost.Continuum.Ledger
  alias CosmoHost.SessionProvider

  @moduletag :tmp_dir
  @text "→ — é 中"

  defmodule Stub do
    @behaviour Plug

    @impl true
    def init(text), do: text

    @impl true
    def call(%{request_path: "/v1/query"} = conn, text),
      do: reply(conn, %{"state" => "Succeeded", "data" => [[text]]})

    def call(%{request_path: "/dispatch/d1"} = conn, text), do: reply(conn, %{"reply" => text})

    def call(%{request_path: "/mcp"} = conn, text) do
      planning = Jason.encode!(%{"state" => text, "code" => "ok", "checkouts" => []})
      content = [%{"type" => "text", "text" => planning}]
      reply(conn, %{"jsonrpc" => "2.0", "id" => 1, "result" => %{"content" => content}})
    end

    defp reply(conn, body) do
      conn
      |> Plug.Conn.put_resp_content_type("application/json")
      |> Plug.Conn.send_resp(200, Jason.encode!(body))
    end
  end

  setup %{tmp_dir: tmp} do
    server =
      start_supervised!({Bandit, plug: {Stub, @text}, port: 0, ip: :loopback, startup_log: false})

    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
    url = "http://127.0.0.1:#{port}"
    secret = Path.join(tmp, "secret")
    File.write!(secret, "not-a-real-secret\n")
    File.chmod!(secret, 0o600)

    for {key, value} <- [
          {Ledger, [enabled: true, url: url, password_path: secret]},
          {Connections, [substrate_url: url <> "/mcp"]}
        ] do
      previous = Application.fetch_env(:cosmo_host, key)
      Application.put_env(:cosmo_host, key, value)

      on_exit(fn ->
        case previous do
          {:ok, old} -> Application.put_env(:cosmo_host, key, old)
          :error -> Application.delete_env(:cosmo_host, key)
        end
      end)
    end

    for {name, value} <- [{"OMEGA_BRIDGE_URL", url}, {"OMEGA_BRIDGE_TOKEN_PATH", secret}] do
      previous = System.get_env(name)
      System.put_env(name, value)

      on_exit(fn ->
        if previous, do: System.put_env(name, previous), else: System.delete_env(name)
      end)
    end

    :ok
  end

  test "ledger rows keep non-ASCII text" do
    assert {:ok, [[@text]]} = Ledger.query("SELECT 1")
  end

  test "bridge replies keep non-ASCII text" do
    assert {:ok, %{"reply" => @text}} = SessionProvider.fetch("d1")
  end

  test "Substrate planning text keeps non-ASCII text" do
    assert {:ok, %{"state" => @text}} = Substrate.read()
  end
end
