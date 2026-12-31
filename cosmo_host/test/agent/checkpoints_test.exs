defmodule CosmoHost.Agent.CheckpointsTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent.Checkpoints
  alias CosmoHost.Agent.Journal

  setup do
    previous = Application.fetch_env(:cosmo_host, :agent_journal)
    Application.put_env(:cosmo_host, :agent_journal, Journal.Memory)

    on_exit(fn ->
      case previous do
        {:ok, old} -> Application.put_env(:cosmo_host, :agent_journal, old)
        :error -> Application.delete_env(:cosmo_host, :agent_journal)
      end
    end)

    session = "agt-check-#{System.unique_integer([:positive])}"
    say(session, "input", "first question")
    say(session, "assistant", "first answer")
    %{session: session}
  end

  test "checkpoint, advance, undo: state returns to the mark and the undo is recorded",
       %{session: session} do
    assert {:ok, "chk-before-second"} = Checkpoints.create(session, "before second")
    say(session, "input", "second question")
    say(session, "assistant", "second answer")

    assert {:ok, at_mark} = Checkpoints.state_at(session, "chk-before-second")
    assert Enum.map(at_mark, & &1["text"]) == ["first question", "first answer"]

    assert {:ok, restored} = Checkpoints.undo(session, "chk-before-second")
    assert restored == at_mark

    assert {:ok, records} = Journal.Memory.load(session)
    # History was appended to, never rewritten: all four entries remain,
    # and the undo is itself a record in the journal.
    assert Enum.filter(records, &(&1["kind"] in Checkpoints.history_kinds())) |> length() == 4
    assert [undo] = Enum.filter(records, &(&1["kind"] == "checkpoint_undo"))
    assert undo["checkpoint_id"] == "chk-before-second"
    assert undo["restores_seq"] == 2

    effective_texts =
      records
      |> Checkpoints.effective()
      |> Enum.filter(&(&1["kind"] in Checkpoints.history_kinds()))
      |> Enum.map(& &1["text"])

    assert effective_texts == ["first question", "first answer"]
  end

  test "re-taking a named checkpoint under the same id moves the mark", %{session: session} do
    assert {:ok, "chk-spot"} = Checkpoints.create(session, "spot")
    say(session, "input", "later")
    assert {:ok, "chk-spot"} = Checkpoints.create(session, "spot")

    assert {:ok, [checkpoint]} = Checkpoints.list(session)
    # Two transcript entries, the first checkpoint mark, then one more entry.
    assert checkpoint["mark_seq"] == 4
    assert {:error, :not_found} = Checkpoints.undo(session, "chk-missing")
  end

  test "pruning retires unnamed candidates and keeps named checkpoints", %{session: session} do
    for _ <- 1..5, do: Checkpoints.create(session)
    assert {:ok, _named} = Checkpoints.create(session, "keep me")

    assert {:ok, pruned} = Checkpoints.prune(session, 2)
    assert length(pruned) == 3

    assert {:ok, live} = Checkpoints.list(session)
    assert length(live) == 3
    assert Enum.any?(live, &(&1["id"] == "chk-keep-me"))

    # The marks are still in the journal; the pruning is a record too.
    assert {:ok, records} = Journal.Memory.load(session)
    assert Enum.count(records, &(&1["kind"] == "checkpoint")) == 6
    assert [%{"ids" => ^pruned}] = Enum.filter(records, &(&1["kind"] == "checkpoint_pruned"))
    assert {:ok, []} = Checkpoints.prune(session, 2)
  end

  # Appends at the journal's next seq, as a session process would: checkpoint
  # and undo records occupy seqs of their own.
  defp say(session, kind, text) do
    {:ok, records} = Journal.Memory.load(session)
    seq = Enum.reduce(records, 0, &max(&1["seq"] || 0, &2)) + 1

    :ok =
      Journal.Memory.append(session, [
        %{"seq" => seq, "kind" => kind, "text" => text, "turn" => 1, "at" => "t#{seq}"}
      ])
  end
end
