defmodule CosmoHost.Chat.TranscriptTest do
  use ExUnit.Case, async: true

  alias CosmoHost.Chat.Transcript

  @at "2026-01-01T00:00:00Z"

  defp entry(seq, turn, kind, fields),
    do: Map.merge(%{"seq" => seq, "turn" => turn, "at" => @at, "kind" => kind}, fields)

  defp input(seq, turn, content, source \\ "operator") do
    entry(seq, turn, "input", %{
      "id" => "in-#{seq}",
      "lane" => "prompt",
      "source" => source,
      "content" => content
    })
  end

  defp assistant(seq, turn, text, call_ids) do
    calls = Enum.map(call_ids, &%{"id" => &1, "name" => "workspace_read", "args" => %{"n" => &1}})
    entry(seq, turn, "assistant", %{"text" => text, "calls" => calls})
  end

  defp result(seq, turn, call_id, status, content) do
    entry(seq, turn, "tool_result", %{
      "id" => call_id,
      "name" => "workspace_read",
      "status" => status,
      "content" => content
    })
  end

  defp turn_end(seq, turn, reason, completed, extra \\ %{}) do
    fields = Map.merge(%{"reason" => reason, "completed" => completed}, extra)
    entry(seq, turn, "turn_end", fields)
  end

  defp expanded(token, args) do
    block =
      "<cosmo_command name=\"#{token}\" plugin=\"core\">\n" <>
        "<instructions>\nDo the thing.\n</instructions>\n</cosmo_command>"

    if args == "", do: block, else: block <> "\n\n" <> args
  end

  defp status(state, extra \\ %{}), do: Map.merge(%{"state" => state, "questions" => []}, extra)

  describe "items/1" do
    test "pairs results with calls, across turns that repeat call ids" do
      items =
        Transcript.items([
          input(1, 1, "read it"),
          assistant(2, 1, "", ["c1", "c2"]),
          result(3, 1, "c2", "ok", "second"),
          result(4, 1, "c1", "failed", "first"),
          assistant(5, 1, "done", []),
          turn_end(6, 1, "text_response", true),
          input(7, 2, "again"),
          assistant(8, 2, "Reading", ["c1"]),
          result(9, 2, "c1", "ok", "third")
        ])

      assert Enum.map(items, & &1.id) ==
               ["m-1", "t-2-c1", "t-2-c2", "a-5", "m-7", "a-8", "t-8-c1"]

      tools = for %{kind: :tool} = tool <- items, do: {tool.id, tool.status, tool.output}

      assert tools == [
               {"t-2-c1", "failed", "first"},
               {"t-2-c2", "ok", "second"},
               {"t-8-c1", "ok", "third"}
             ]

      assert %{kind: :user, text: "read it", input_id: "in-1", command: nil, at: @at} = hd(items)
      assert %{call_id: "c1", name: "workspace_read", args: %{"n" => "c1"}} = Enum.at(items, 1)
    end

    test "a call without a result runs until its turn ends" do
      entries = [assistant(1, 1, "", ["c1"])]
      assert [%{status: "running", output: nil}] = Transcript.items(entries)

      ended = entries ++ [turn_end(2, 1, "text_response", true)]
      assert [%{status: "not_executed", output: nil}] = Transcript.items(ended)
    end

    test "a result whose outcome is not known counts as failed" do
      items =
        Transcript.items([
          assistant(1, 1, "", ["c1"]),
          result(2, 1, "c1", "may_have_had_effects", "cancelled while running")
        ])

      assert [%{status: "failed"}] = items
    end

    test "a failed turn is an error and a stopped one a note" do
      items =
        Transcript.items([
          turn_end(1, 1, "provider_failed", false, %{"detail" => "503"}),
          assistant(2, 2, "", ["c1"]),
          turn_end(3, 2, "interrupted", false)
        ])

      assert [
               %{id: "e-1", kind: :error, reason: "provider_failed", detail: "503"},
               %{kind: :tool, status: "not_executed"},
               %{id: "n-3", kind: :note, text: "Stopped"}
             ] = items

      stopped = %{"last_error" => "interrupted", "last_reason" => "interrupted"}
      assert Transcript.activity(Map.merge(%{"state" => "idle"}, stopped)) == :idle
    end

    test "runtime inputs are the system's and command inputs carry the command" do
      items =
        Transcript.items([
          input(1, 1, "job 3 finished", "runtime"),
          input(2, 1, expanded("review", "the diff"))
        ])

      assert [%{kind: :system, text: "job 3 finished"}, %{kind: :user, command: command}] = items
      assert %{token: "review", plugin: "core", args: "the diff"} = command
      assert command.instructions =~ "Do the thing."
    end

    test "an attachment envelope is named beside the typed text" do
      envelope =
        "<cosmo_attachments>\n" <>
          "<attachment path=\"lib/a.ex\">\n1|def a, do: 1\n</attachment>\n" <>
          "<attachment path=\"README.md\">\n# Hi\n</attachment>\n" <>
          "</cosmo_attachments>\n\nlook at these"

      assert [%{kind: :user, text: "look at these", command: nil, attachments: attachments}] =
               Transcript.items([input(1, 1, envelope)])

      assert attachments == [%{path: "lib/a.ex"}, %{path: "README.md"}]

      plain = Transcript.items([input(2, 1, "just text")])
      assert [%{kind: :user, text: "just text", attachments: []}] = plain
    end

    test "an answered question shows the operator's answer alone" do
      content =
        "Answer to a question the model asked (quoted model text): " <>
          ~s("Which colour?\\nThe operator's answer: red") <>
          "\nThe operator's answer: blue\nand green"

      assert [%{kind: :user, text: "blue\nand green", command: nil}] =
               Transcript.items([
                 entry(1, 1, "input", %{
                   "id" => "in-1",
                   "source" => "operator",
                   "content" => content
                 })
               ])
    end
  end

  describe "activity/1" do
    test "maps every state" do
      for {state, activity} <- [
            {"running", :running},
            {"planning", :planning},
            {"awaiting_approval", :awaiting_approval},
            {"held", :held},
            {"halted", :paused},
            {"gave_up", :failed},
            {"unreadable", :failed},
            {"idle", :idle},
            {"something_new", :held}
          ] do
        assert Transcript.activity(status(state)) == activity, state
      end

      assert Transcript.activity(nil) == :new
    end

    test "an idle session may wait for an answer or have failed" do
      failed = %{"last_error" => "503", "last_reason" => "provider_failed"}
      assert Transcript.activity(status("idle", failed)) == :failed

      cancelled = %{"last_error" => "cancelled", "last_reason" => "cancelled"}
      assert Transcript.activity(status("idle", cancelled)) == :idle

      asking = Map.put(failed, "questions", [%{"id" => "q", "question" => "?", "choices" => []}])
      assert Transcript.activity(status("idle", asking)) == :awaiting_answer
    end
  end

  describe "title/1" do
    test "takes the first line that says something" do
      assert Transcript.title("\n  \n  Fix\tthe   build\u0007 \r\nand more") == "Fix the build"
    end

    test "cuts at 60 graphemes" do
      exact = String.duplicate("é", 60)
      assert Transcript.title(exact) == exact
      assert Transcript.title(exact <> "x") == String.duplicate("é", 59) <> "…"
    end

    test "titles a command by what was typed" do
      assert Transcript.title(expanded("review", "the diff")) == "/review the diff"
      assert Transcript.title(expanded("review", "")) == "/review"
    end

    test "has a name for an empty message" do
      assert Transcript.title(" \n\t") == "New chat"
    end
  end
end
