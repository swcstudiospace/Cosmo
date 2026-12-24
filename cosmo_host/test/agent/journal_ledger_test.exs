defmodule CosmoHost.Agent.Journal.LedgerTest do
  @moduledoc "The ledger journal reads past one result page without losing rows."
  use ExUnit.Case, async: false

  alias CosmoHost.Agent.Journal
  alias CosmoHost.Continuum.Ledger

  @moduletag :tmp_dir
  @page 10_000

  defmodule Databend do
    @behaviour Plug

    @impl true
    def init(page), do: page

    @impl true
    def call(conn, page) do
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      sql = Jason.decode!(body)["sql"]

      seqs =
        cond do
          sql =~ "receipt_id > ''" -> 1..page
          sql =~ "receipt_id > 'rcpt-agent-agt-a-#{pad(page)}'" -> [page + 1]
        end

      rows = Enum.map(seqs, &row/1)

      conn
      |> Plug.Conn.put_resp_content_type("application/json")
      |> Plug.Conn.send_resp(200, Jason.encode!(%{"state" => "Succeeded", "data" => rows}))
    end

    defp row(seq) do
      detail = Jason.encode!(%{"seq" => seq, "kind" => "note"})
      id = "rcpt-agent-agt-a-" <> pad(seq)
      [id, "ts", "agent/agt-a", "omega-host", "agent.journal", "OK", detail]
    end

    defp pad(seq), do: String.pad_leading(Integer.to_string(seq), 10, "0")
  end

  setup %{tmp_dir: tmp} do
    server =
      start_supervised!(
        {Bandit, plug: {Databend, @page}, port: 0, ip: :loopback, startup_log: false}
      )

    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
    password = Path.join(tmp, "password")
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

  test "load returns every record across pages, in order" do
    assert {:ok, records} = Journal.Ledger.load("agt-a")
    assert length(records) == @page + 1
    assert Enum.map(records, & &1["seq"]) == Enum.to_list(1..(@page + 1))
  end
end
