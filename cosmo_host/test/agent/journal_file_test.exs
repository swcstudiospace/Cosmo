# Origin: wanda
defmodule CosmoHost.Agent.Journal.FileTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent.Journal

  @moduletag :tmp_dir
  @moduletag :capture_log

  setup %{tmp_dir: tmp} do
    before = Application.fetch_env(:cosmo_host, :agent_journal_dir)
    Application.put_env(:cosmo_host, :agent_journal_dir, tmp)
    id = "agt-file-#{System.unique_integer([:positive])}"

    on_exit(fn ->
      case before do
        {:ok, dir} -> Application.put_env(:cosmo_host, :agent_journal_dir, dir)
        :error -> Application.delete_env(:cosmo_host, :agent_journal_dir)
      end

      Elixir.Agent.update(Journal.Memory, &Map.delete(&1, id))
    end)

    %{id: id, log: Path.join([tmp, id, "journal.log"])}
  end

  defp entry(seq, text \\ nil),
    do: %{
      "seq" => seq,
      "at" => seq,
      "turn" => 1,
      "kind" => "input",
      "content" => text || "n#{seq}"
    }

  defp seqs(id) do
    {:ok, entries} = Journal.File.load(id)
    Enum.map(entries, & &1["seq"])
  end

  # A journal of one frame per seq, whose writer has closed it.
  defp written(id, numbers) do
    for seq <- numbers, do: :ok = Journal.File.append(id, [entry(seq)])
    Journal.File.close(id)
  end

  test "replay equals the memory backend for the same entries", %{id: id} do
    batches = [
      [entry(1, "Héllo \u0000 needle"), entry(2)],
      [%{"seq" => 4, "kind" => "note", "data" => %{"list" => [1, 1.5, nil, true]}}],
      [entry(3)],
      # A retried append, and one that replaces what its seq held.
      [entry(3)],
      [entry(2, "replaced Needle")],
      []
    ]

    for journal <- [Journal.File, Journal.Memory], batch <- batches do
      assert journal.append(id, batch) == :ok
    end

    assert Journal.File.load(id) == Journal.Memory.load(id)
    assert Journal.File.search("needle", 10) == Journal.Memory.search("needle", 10)
    assert Journal.File.sessions() == {:ok, [id]}
  end

  test "a session that has no journal is empty", %{id: id} do
    assert Journal.File.load(id) == {:ok, []}
    assert Journal.File.sessions() == {:ok, []}
  end

  test "what cannot be written is refused and leaves nothing", %{id: id, log: log} do
    assert Journal.File.append("../out", [entry(1)]) == {:error, :invalid_session}
    assert Journal.File.append(id, [%{"kind" => "note"}]) == {:error, :invalid_entry}
    assert Journal.File.append(id, [entry(1, <<255>>)]) == {:error, :invalid_entry}
    refute File.exists?(log)

    :ok = Journal.File.append(id, [entry(1)])
    large = String.duplicate("a", 16 * 1_048_576)
    assert Journal.File.append(id, [entry(2, large)]) == {:error, :entry_too_large}
    assert Journal.File.append(id, [entry(3)]) == :ok
    assert seqs(id) == [1, 3]
  end

  test "a second writer is refused", %{id: id, log: log} do
    :ok = Journal.File.append(id, [entry(1)])
    before = File.read!(log)

    second = Task.async(fn -> Journal.File.append(id, [entry(2)]) end)

    assert Task.await(second) == {:error, :locked}
    assert File.read!(log) == before
    assert Journal.File.append(id, [entry(2)]) == :ok
  end

  test "a dead holder's lease is taken over", %{id: id} do
    test = self()

    {holder, monitor} =
      spawn_monitor(fn ->
        send(test, {:appended, Journal.File.append(id, [entry(1)])})
        Process.sleep(:infinity)
      end)

    assert_receive {:appended, :ok}, 5_000
    assert Journal.File.append(id, [entry(2)]) == {:error, :locked}

    Process.exit(holder, :kill)
    assert_receive {:DOWN, ^monitor, :process, ^holder, :killed}, 5_000

    assert Journal.File.append(id, [entry(2)]) == :ok
    assert seqs(id) == [1, 2]
  end

  test "a writer that was superseded, or finds bytes it did not write, stops", %{id: id, log: log} do
    :ok = Journal.File.append(id, [entry(1)])
    File.write!(Path.join(Path.dirname(log), "lease.2"), "{}")
    assert Journal.File.append(id, [entry(2)]) == {:error, :superseded}

    :ok = Journal.File.append(id, [entry(2)])
    File.write!(log, "stray", [:append])
    assert Journal.File.append(id, [entry(3)]) == {:error, :conflict}
    assert Journal.File.append(id, [entry(3)]) == :ok
    assert seqs(id) == [1, 2, 3]
  end

  test "a torn tail is truncated by the next writer", %{id: id, log: log} do
    written(id, [1, 2])
    whole = File.read!(log)

    for cut <- [1, 5, 9, 12, 20] do
      torn = binary_part(whole, 0, cut)
      File.rm_rf!(log <> ".torn")
      File.write!(log, whole <> torn)

      # Reading leaves it alone.
      assert seqs(id) == [1, 2]
      assert File.read!(log) == whole <> torn

      # Appending nothing does not open the journal.
      assert Journal.File.append(id, []) == :ok
      written(id, [2])
      assert binary_part(File.read!(log), 0, byte_size(whole)) == whole
      assert File.read!(log <> ".torn") == torn
      assert seqs(id) == [1, 2]
      File.write!(log, whole)
    end
  end

  test "zeros after the last frame are a torn tail", %{id: id, log: log} do
    written(id, [1, 2])
    whole = File.read!(log)

    for count <- [1, 5, 11, 4096] do
      File.rm_rf!(log <> ".torn")
      File.write!(log, whole <> :binary.copy(<<0>>, count))

      written(id, [2])
      assert File.read!(log <> ".torn") == :binary.copy(<<0>>, count)
      assert seqs(id) == [1, 2]
      File.write!(log, whole)
    end
  end

  test "damage in the middle raises and changes nothing", %{id: id, log: log} do
    written(id, [1, 2, 3])
    <<size::32, _::binary>> = bytes = File.read!(log)

    # A payload byte of the first frame, and a length of the second that now
    # points past the end of the file.
    for {at, bit} <- [{14, 1}, {12 + size + 1, 0x80}] do
      <<head::binary-size(^at), byte, rest::binary>> = bytes
      damaged = head <> <<Bitwise.bxor(byte, bit)>> <> rest
      File.write!(log, damaged)

      assert_raise RuntimeError, ~r/is corrupt at byte/, fn -> Journal.File.load(id) end

      assert_raise RuntimeError, ~r/is corrupt at byte/, fn ->
        Journal.File.append(id, [entry(4)])
      end

      assert File.read!(log) == damaged
      refute File.exists?(log <> ".torn")
      assert Journal.File.search("n1", 10) == {:ok, []}
    end
  end

  test "a whole frame that does not hold entries raises", %{id: id, log: log} do
    written(id, [1])
    {:ok, header} = CosmoHost.Native.journal_header("not json")
    File.write!(log, [header, "not json"], [:append])

    assert_raise RuntimeError, ~r/is corrupt at byte/, fn -> Journal.File.load(id) end
  end
end
