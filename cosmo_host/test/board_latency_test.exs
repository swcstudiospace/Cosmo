defmodule Mix.Tasks.Board.LatencyTest do
  # The canonical side and the in-memory store are process-global.
  use ExUnit.Case, async: false

  alias CosmoHost.Board
  alias CosmoHost.Board.Ledger

  setup do
    previous = Application.fetch_env(:cosmo_host, Board)
    Application.put_env(:cosmo_host, Board, canonical: :host)
    Ledger.reset_memory()

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:cosmo_host, Board, value)
        :error -> Application.delete_env(:cosmo_host, Board)
      end
    end)
  end

  test "refuses to write synthetic ids while the host is canonical" do
    assert_raise Mix.Error, ~r/canonical/, fn -> Mix.Tasks.Board.Latency.run(["1"]) end
    assert {:ok, 0} = Ledger.max_id(:entries)
  end
end
