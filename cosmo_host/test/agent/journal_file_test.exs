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

  test "an append is synced to disk before it returns", %{id: id} do
    test = self()
    tracer = spawn(fn -> forward(test) end)
    session = :trace.session_create(:journal_append, tracer, [])
    on_exit(fn -> Process.exit(tracer, :kill) end)

    :trace.process(session, self(), true, [:call])
    :trace.function(session, {:file, :datasync, 1}, true, [])
    :ok = Journal.File.append(id, [entry(1)])
    :trace.session_destroy(session)

    assert_receive {:trace, ^test, :call, {:file, :datasync, [_fd]}}, 5_000
  end

  defp forward(test) do
    receive do: (message -> send(test, message))
    forward(test)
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
    # A later holder, of another boot, so dead by now.
    later = %{"os_pid" => "1", "started" => "0", "boot" => "other", "process" => "<0.1.0>"}
    File.write!(Path.join(Path.dirname(log), "lease.2"), Jason.encode!(later))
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

  # Flips a payload bit of the second of the written frames.
  defp damage_second(log) do
    <<size::32, _::binary>> = bytes = File.read!(log)
    at = 12 + size + 14
    <<head::binary-size(^at), byte, rest::binary>> = bytes
    damaged = head <> <<Bitwise.bxor(byte, 1)>> <> rest
    File.write!(log, damaged)
    damaged
  end

  test "repair keeps the valid prefix and preserves the original bytes", %{id: id, log: log} do
    start = %{"seq" => 2, "turn" => 1, "kind" => "turn_start"}
    :ok = Journal.File.append(id, [entry(1), start])
    written(id, [3, 4])
    damaged = damage_second(log)

    assert {:ok, %{"kept_entries" => 2, "restored" => 0, "backup" => backup}} =
             Journal.File.repair(id)

    assert File.read!(backup) == damaged
    assert {:ok, [_, _, cancel, gave_up]} = Journal.File.load(id)
    # The turn left open is cancelled and the session stays down.
    assert %{"seq" => 3, "kind" => "cancel", "turn" => 1} = cancel
    assert %{"seq" => 4, "kind" => "gave_up"} = gave_up
    assert :ok = Journal.File.append(id, [entry(5)])
  end

  test "repair of a healthy or torn-tail-only journal is refused unchanged", %{id: id, log: log} do
    written(id, [1, 2])
    healthy = File.read!(log)

    assert Journal.File.repair(id) == {:error, :not_corrupt}
    assert File.read!(log) == healthy

    File.write!(log, healthy <> <<0, 0, 0>>)
    assert Journal.File.repair(id) == {:error, :not_corrupt}
    assert File.read!(log) == healthy <> <<0, 0, 0>>
    assert Path.wildcard(log <> ".corrupt.*") == []
  end

  test "repair is refused under a writer, for no journal and when nothing would be left",
       %{id: id, log: log} do
    assert Journal.File.repair(id) == {:error, :not_found}

    written(id, [1, 2])
    bytes = File.read!(log)
    <<head::binary-size(14), byte, rest::binary>> = bytes
    damaged = head <> <<Bitwise.bxor(byte, 1)>> <> rest
    File.write!(log, damaged)
    assert Journal.File.repair(id) == {:error, :nothing_to_keep}
    assert File.read!(log) == damaged

    File.write!(log, bytes)
    :ok = Journal.File.hold(id)
    assert Journal.File.repair(id) == {:error, :locked}
    Journal.File.close(id)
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

  test "a frame still being written under a live lease is not damage", %{id: id, log: log} do
    :ok = Journal.File.append(id, [entry(1)])
    whole = File.read!(log)
    # The payload has arrived and its header has not.
    flight = whole <> <<0::96>> <> ~s([{"seq":2)
    File.write!(log, flight)

    assert seqs(id) == [1]
    assert {:ok, [_]} = Journal.File.search("n1", 10)
    second = Task.async(fn -> Journal.File.append(id, [entry(2)]) end)
    assert Task.await(second) == {:error, :locked}
    assert File.read!(log) == flight

    # With its writer gone, the same bytes are damage.
    Journal.File.close(id)
    assert_raise RuntimeError, ~r/is corrupt/, fn -> Journal.File.load(id) end
    assert File.read!(log) == flight
  end

  test "damage with frames behind it raises under a live lease too", %{id: id, log: log} do
    for seq <- 1..3, do: :ok = Journal.File.append(id, [entry(seq)])
    <<head::binary-size(14), byte, rest::binary>> = File.read!(log)
    File.write!(log, head <> <<Bitwise.bxor(byte, 1)>> <> rest)

    assert_raise RuntimeError, ~r/is corrupt at byte 0/, fn -> Journal.File.load(id) end
  end

  test "the offset of a bad payload is its own frame's", %{id: id, log: log} do
    # The first frame holds the bytes of the second one's payload.
    :ok = Journal.File.append(id, [entry(1, "nope")])
    Journal.File.close(id)
    first = File.stat!(log).size
    {:ok, header} = CosmoHost.Native.journal_header("nope")
    File.write!(log, [header, "nope"], [:append])

    assert_raise RuntimeError, ~r/is corrupt at byte #{first}$/, fn -> Journal.File.load(id) end
  end

  test "the kept torn tails do not grow without bound", %{id: id, log: log} do
    written(id, [1])
    cap = 32 * 1_048_576
    {:ok, fd} = :file.open(log <> ".torn", [:write, :raw])
    :ok = :file.pwrite(fd, cap - 1, "x")
    :ok = :file.close(fd)
    File.write!(log, "torn", [:append])

    written(id, [2])

    assert File.read!(log <> ".torn") == "torn"
    assert seqs(id) == [1, 2]
  end

  test "without the native library operations are errors, not crashes", %{id: id} do
    written(id, [1])
    Application.put_env(:cosmo_host, :agent_journal_native, CosmoHost.NoSuchNative)
    on_exit(fn -> Application.delete_env(:cosmo_host, :agent_journal_native) end)

    assert Journal.File.load(id) == {:error, :native_unavailable}
    assert Journal.File.search("n1", 10) == {:error, :native_unavailable}
    assert Journal.File.append(id, [entry(2)]) == {:error, :native_unavailable}
  end

  test "sessions are only the directories of this root", %{id: id, tmp_dir: tmp} do
    written(id, [1])
    outside = Path.join(tmp, ".outside")
    File.mkdir_p!(outside)
    File.write!(Path.join(outside, "journal.log"), "")
    File.ln_s!(outside, Path.join(tmp, "linked"))
    File.mkdir_p!(Path.join(tmp, "linked-log"))
    File.ln_s!(Path.join(outside, "journal.log"), Path.join([tmp, "linked-log", "journal.log"]))

    assert Journal.File.sessions() == {:ok, [id]}
  end

  test "a symlinked session directory or log is refused", %{id: id, log: log, tmp_dir: tmp} do
    written(id, [1])
    dir = Path.dirname(log)
    # No session name, so the search does not list it for itself.
    elsewhere = Path.join(tmp, ".elsewhere")
    bytes = File.read!(log)

    # The log, then the whole directory.
    for {link, target} <- [{log, Path.join(tmp, "moved.log")}, {dir, elsewhere}] do
      File.rename!(link, target)
      File.ln_s!(target, link)
      before = File.stat!(target).mode

      assert Journal.File.load(id) == {:error, :unsafe_path}
      assert Journal.File.append(id, [entry(2)]) == {:error, :unsafe_path}
      assert Journal.File.search("n1", 10) == {:ok, []}
      assert File.read!(log) == bytes
      assert File.stat!(target).mode == before

      File.rm!(link)
      File.rename!(target, link)
    end

    assert Journal.File.append(id, [entry(2)]) == :ok
  end

  test "a writer appends nothing behind entries that do not read", %{id: id, log: log} do
    written(id, [1])
    {:ok, header} = CosmoHost.Native.journal_header("[1]")
    File.write!(log, [header, "[1]"], [:append])
    bytes = File.read!(log)

    assert_raise RuntimeError, ~r/is corrupt at byte/, fn ->
      Journal.File.append(id, [entry(2)])
    end

    assert File.read!(log) == bytes
  end

  test "a lease that cannot be released is kept for another try", %{id: id, log: log} do
    :ok = Journal.File.append(id, [entry(1)])
    marker = Path.join(Path.dirname(log), "lease.1.released")
    File.ln_s!("/nonexistent/marker", marker)

    assert Journal.File.close(id) == {:error, :eexist}
    assert Journal.File.append(id, [entry(2)]) == :ok
    assert Journal.File.close(id) == {:error, :eexist}

    File.rm!(marker)
    assert Journal.File.close(id) == :ok

    second = Task.async(fn -> Journal.File.append(id, [entry(3)]) end)
    assert Task.await(second) == :ok
    assert seqs(id) == [1, 2, 3]
  end

  test "a whole frame that does not hold entries raises", %{id: id, log: log} do
    written(id, [1])
    whole = File.read!(log)

    for payload <- ["not json", "{}", "[1]", ~s([{"kind":"note"}]), ~s([{"seq":"2"}])] do
      {:ok, header} = CosmoHost.Native.journal_header(payload)
      File.write!(log, [whole, header, payload])

      assert_raise RuntimeError, ~r/is corrupt at byte/, fn -> Journal.File.load(id) end
      assert Journal.File.search("n1", 10) == {:ok, []}
    end
  end

  test "a flat journal keeps its branch default and supports windows and forks", %{id: id} do
    written(id, [1, 2, 3])

    assert {:ok, [%{"seq" => 2}, %{"seq" => 3}]} =
             Journal.File.load_window(id, tail: 2)

    assert {:ok, [%{"seq" => 2}]} =
             Journal.File.load_window(id, offset: 1, limit: 1)

    {:ok, records} = Journal.File.load(id)
    assert Journal.records_on(records, "main") == records

    assert {:ok, %{"branch" => "fork", "parent" => "main", "from_seq" => 3}} =
             Journal.create_branch(Journal.File, id, "fork")

    :ok =
      Journal.File.append(id, [Map.merge(entry(5), %{"branch" => "fork", "content" => "fork"})])

    assert {:ok, fork} = Journal.File.load_branch(id, "fork")
    assert Enum.map(fork, & &1["seq"]) == [1, 2, 3, 4, 5]
    assert %{"seq" => 5, "branch" => "fork"} = List.last(fork)

    main = Journal.File.load_branch(id, "main")
    assert {:ok, main} = main
    assert Enum.map(main, & &1["seq"]) == [1, 2, 3]
  end

  test "directories and files are private to their owner", %{id: id, log: log, tmp_dir: tmp} do
    File.chmod!(tmp, 0o775)
    written(id, [1])
    File.write!(log, "torn", [:append])
    written(id, [2])
    dir = Path.dirname(log)

    mode = &Bitwise.band(File.stat!(&1).mode, 0o777)
    assert mode.(tmp) == 0o700
    assert mode.(dir) == 0o700
    files = File.ls!(dir)
    assert "journal.log.torn" in files and "lease.1.released" in files

    for name <- files do
      assert {name, mode.(Path.join(dir, name))} == {name, 0o600}
    end
  end
end
