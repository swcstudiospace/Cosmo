defmodule CosmoHostWeb.ChatComponentsTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest, only: [render_component: 2]

  alias CosmoHostWeb.ChatComponents

  # Noon, so that whole-day offsets never cross a date boundary.
  @now ~U[2026-06-15 12:00:00Z]

  defp row(id, title, days_ago, attrs \\ []) do
    Map.merge(
      %{
        id: "agt-" <> String.pad_leading(id, 16, "0"),
        title: title,
        sub: "muse",
        activity: :idle,
        at: DateTime.add(@now, -days_ago, :day),
        pinned: false,
        archived: false
      },
      Map.new(attrs)
    )
  end

  defp sidebar(rows, assigns \\ []) do
    (&ChatComponents.sidebar/1)
    |> render_component([rows: rows, now: @now] ++ assigns)
    |> LazyHTML.from_fragment()
  end

  defp groups(html) do
    for section <- LazyHTML.query(html, "section.cc-group") do
      title = section |> LazyHTML.query(".cc-group-title") |> LazyHTML.text() |> String.trim()

      rows =
        for span <- LazyHTML.query(section, ".cc-chat-title"),
            do: LazyHTML.text(span)

      {title, rows}
    end
  end

  defp count(html, selector), do: html |> LazyHTML.query(selector) |> Enum.count()

  describe "sidebar/1" do
    setup do
      %{
        rows: [
          row("1", "today", 0),
          row("2", "yesterday", 1),
          row("3", "week", 7),
          row("4", "month", 8),
          row("5", "month end", 30),
          row("6", "old", 31),
          row("7", "kept", 40, pinned: true),
          row("8", "gone", 0, archived: true, pinned: true)
        ]
      }
    end

    test "groups by pin and age and hides archived chats", %{rows: rows} do
      html = sidebar(rows)

      assert groups(html) == [
               {"Pinned", ["kept"]},
               {"Today", ["today"]},
               {"Yesterday", ["yesterday"]},
               {"Previous 7 days", ["week"]},
               {"Previous 30 days", ["month", "month end"]},
               {"Older", ["old"]}
             ]

      assert LazyHTML.text(LazyHTML.query(html, "[phx-click=toggle_archived]")) =~
               "Show archived"
    end

    test "lists archived chats on request", %{rows: rows} do
      html = sidebar(rows, show_archived: true)

      assert List.last(groups(html)) == {"Archived", ["gone"]}
      assert count(html, "[phx-click=unarchive]") == 1
    end

    test "offers no archive toggle without archived chats" do
      assert count(sidebar([row("1", "a", 0)]), "[phx-click=toggle_archived]") == 0
    end

    test "filters titles by the query, ignoring case", %{rows: rows} do
      assert groups(sidebar(rows, query: " MONTH ")) == [
               {"Previous 30 days", ["month", "month end"]}
             ]
    end

    test "renames only the chosen row in place" do
      rows = [row("1", "first", 0), row("2", "second", 0)]
      html = sidebar(rows, renaming: hd(rows).id)

      assert count(html, "form.cc-rename") == 1
      assert count(html, "a.cc-chat-link") == 1
    end
  end

  test "relative_time/2 boundaries" do
    ago = fn seconds -> ChatComponents.relative_time(DateTime.add(@now, -seconds), @now) end
    day = 86_400

    assert ChatComponents.relative_time(nil, @now) == ""
    assert ago.(-5) == "now"
    assert ago.(59) == "now"
    assert ago.(60) == "1m"
    assert ago.(3_599) == "59m"
    assert ago.(3_600) == "1h"
    assert ago.(day - 1) == "23h"
    assert ago.(day) == "1d"
    assert ago.(30 * day - 1) == "29d"
    assert ago.(30 * day) == "1mo"
    assert ago.(365 * day - 1) == "12mo"
    assert ago.(365 * day) == "1y"
  end

  describe "item/1" do
    @hostile ~s|<img src=x onerror="alert(1)">|

    defp item(item) do
      render_component(&ChatComponents.item/1, item: item, id: "item-1")
    end

    test "escapes hostile text in every kind" do
      items = [
        %{kind: :user, text: @hostile, input_id: "i", command: nil},
        %{
          kind: :user,
          text: "",
          input_id: "i",
          command: %{token: @hostile, plugin: "p", instructions: @hostile, args: @hostile}
        },
        %{kind: :system, text: @hostile},
        %{kind: :assistant, text: @hostile},
        %{
          kind: :tool,
          call_id: "c",
          name: @hostile,
          args: %{"path" => @hostile},
          status: "ok",
          output: @hostile
        },
        %{kind: :note, text: @hostile},
        %{kind: :error, reason: @hostile, detail: @hostile}
      ]

      for item <- items do
        html = item(item)

        refute html =~ "<img", "unescaped #{item.kind}"
        assert html =~ "&lt;img"
        assert count(LazyHTML.from_fragment(html), "#item-1") == 1
      end
    end

    test "truncates long tool output and says so" do
      output = String.duplicate("a", 20_000) <> "TAIL"

      html =
        item(%{
          kind: :tool,
          call_id: "c",
          name: "read",
          args: %{},
          status: "ok",
          output: output
        })

      refute html =~ "TAIL"
      assert html =~ "Output truncated"
    end

    test "truncates by bytes, even inside one huge grapheme" do
      huge = "a" <> String.duplicate("\u0301", 100_000)

      html =
        item(%{
          kind: :tool,
          call_id: "c",
          name: "read",
          args: %{"path" => huge},
          status: "ok",
          output: huge
        })

      assert String.valid?(html)
      assert byte_size(html) < 45_000
      assert html =~ "Input truncated"
      assert html =~ "Output truncated"

      summary =
        html |> LazyHTML.from_fragment() |> LazyHTML.query(".cc-tool-args") |> LazyHTML.text()

      assert byte_size(summary) <= 120
      assert String.ends_with?(summary, "…")
    end

    test "spells out invisible characters in tool name, summary and input" do
      html =
        item(%{
          kind: :tool,
          call_id: "c",
          name: "re\u200Bad",
          args: %{"path" => "a\u202Eb\u009Bc"},
          status: "ok",
          output: nil
        })

      refute html =~ ~r/[\x{200B}\x{202E}\x{9B}]/u
      assert html =~ "re\\u{200B}ad"
      assert length(String.split(html, "a\\u{202E}b\\u{009B}c")) == 3
    end
  end

  test "approvals/1 and questions/1 spell out invisible characters, keeping the answer exact" do
    approval = %{
      "id" => "call-1",
      "name" => "sh\u200B",
      "args" => %{"command" => "rm \u2066x"},
      "reason" => "safe\u202E"
    }

    html = render_component(&ChatComponents.approvals/1, approvals: [approval])

    refute html =~ ~r/[\x{200B}\x{2066}\x{202E}]/u
    assert html =~ "sh\\u{200B}"
    assert html =~ "rm \\u{2066}x"
    assert html =~ "safe\\u{202E}"

    question = %{"id" => "q", "question" => "Which\u202E?", "choices" => ["ye\u200Bs"]}

    button =
      (&ChatComponents.questions/1)
      |> render_component(questions: [question])
      |> LazyHTML.from_fragment()

    assert button |> LazyHTML.query("p") |> LazyHTML.text() == "Which\\u{202E}?"

    choice = LazyHTML.query(button, "button.cc-pill")
    assert choice |> LazyHTML.text() |> String.trim() == "ye\\u{200B}s"
    assert LazyHTML.attribute(choice, "phx-value-answer") == ["ye\u200Bs"]
  end

  test "topbar/1 shows the state badge only once there is a state" do
    badge = fn activity ->
      (&ChatComponents.topbar/1)
      |> render_component(title: "New chat", activity: activity)
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("span.cc-state")
    end

    assert Enum.empty?(badge.(:new))
    assert badge.(:idle) |> LazyHTML.text() |> String.trim() == "Ready"
  end

  test "approvals/1 makes only the first approval actionable" do
    approvals =
      for id <- ["call-1", "call-2"],
          do: %{"id" => id, "name" => "ask", "args" => %{}, "reason" => nil}

    html =
      (&ChatComponents.approvals/1)
      |> render_component(approvals: approvals)
      |> LazyHTML.from_fragment()

    assert count(html, "section.cc-approval") == 2

    buttons = LazyHTML.query(html, "button[phx-click=approval]")
    assert LazyHTML.attribute(buttons, "phx-value-call_id") == ["call-1", "call-1"]
    assert LazyHTML.attribute(buttons, "phx-value-decision") == ["approve", "deny"]
  end
end
