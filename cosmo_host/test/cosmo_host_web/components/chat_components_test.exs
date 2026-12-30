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
        snippet: nil,
        project: nil,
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

  defp frag(html), do: LazyHTML.from_fragment(html)

  defp text(html, selector), do: html |> LazyHTML.query(selector) |> LazyHTML.text()

  defp commas(number) do
    number
    |> Integer.to_string()
    |> String.reverse()
    |> String.graphemes()
    |> Enum.chunk_every(3)
    |> Enum.map_join(",", &Enum.join/1)
    |> String.reverse()
  end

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

    test "shows the query and leaves filtering to the server" do
      rows = [row("1", "today", 0), row("2", "month", 8)]
      html = sidebar(rows, query: " MONTH ")

      input = LazyHTML.query(html, "#cc-search input[name=q]")
      assert LazyHTML.attribute(input, "value") == [" MONTH "]
      assert count(html, "li.cc-chat") == 2
    end

    test "renames only the chosen row in place" do
      rows = [row("1", "first", 0), row("2", "second", 0)]
      html = sidebar(rows, renaming: hd(rows).id)

      assert count(html, "form.cc-rename") == 1
      assert count(html, "a.cc-chat-link") == 1
    end

    test "renders the navigation, including automations" do
      html = sidebar([row("1", "a", 0)])
      links = LazyHTML.query(html, "a.cc-nav-item")
      hrefs = LazyHTML.attribute(links, "href")

      assert "/console/chat" in hrefs
      assert "/console/chat/automations" in hrefs
      assert "/console/chat/plugins" in hrefs
      assert "/console" in hrefs
      assert count(html, "a.cc-nav-item[data-cc-new-chat]") == 1
      assert count(html, "a.cc-nav-item.cc-nav-active") == 1
    end

    test "groups project chats separately and shows the snippet" do
      project = row("10", "project chat", 0, project: "cosmo", snippet: "project snippet")
      plain = row("11", "plain chat", 0, snippet: "plain snippet")
      html = sidebar([project, plain])

      assert groups(html) == [{"Projects", ["project chat"]}, {"Today", ["plain chat"]}]

      assert text(html, "#chat-#{project.id} .cc-chat-sub") == "cosmo"
      assert text(html, "#chat-#{project.id} .cc-chat-snippet") == "project snippet"
      assert text(html, "#chat-#{plain.id} .cc-chat-sub") == "muse"
      assert text(html, "#chat-#{plain.id} .cc-chat-snippet") == "plain snippet"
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

    defp item(item, assigns \\ []) do
      render_component(&ChatComponents.item/1, [item: item, id: "item-1"] ++ assigns)
    end

    test "escapes hostile text in every kind" do
      items = [
        %{kind: :user, text: @hostile, input_id: "i", command: nil, attachments: []},
        %{
          kind: :user,
          text: "",
          input_id: "i",
          command: %{token: @hostile, plugin: "p", instructions: @hostile, args: @hostile},
          attachments: []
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
        assert count(frag(html), "#item-1") == 1
      end
    end

    test "renders user attachments as chips" do
      html =
        item(%{
          kind: :user,
          text: "look here",
          input_id: "i",
          command: nil,
          attachments: [%{path: "lib/a.ex"}, %{path: "README.md"}]
        })

      frag = frag(html)
      assert count(frag, ".cc-bubble .cc-msg-atts .cc-att-chip") == 2
      assert text(frag, ".cc-msg-atts") =~ "lib/a.ex"
      assert text(frag, ".cc-msg-atts") =~ "README.md"
      assert text(frag, ".cc-bubble") =~ "look here"
      assert count(frag, ".cc-bubble-text") == 1
      assert count(frag, ".cc-bubble-long") == 0
    end

    test "collapses a long user message into a closed details preview" do
      long_text =
        "Imported Claude Code conversation opening line\n" <>
          String.duplicate("a line of the old conversation\n", 15) <>
          "<script>alert(1)</script>"

      html =
        item(%{
          kind: :user,
          text: long_text,
          input_id: "i",
          command: nil,
          attachments: [%{path: "lib/a.ex"}]
        })

      frag = frag(html)
      assert count(frag, ".cc-bubble-long") == 1
      assert count(frag, ".cc-bubble-text") == 0
      assert count(frag, ".cc-bubble-full") == 1

      details = LazyHTML.query(frag, ".cc-bubble-long")
      assert LazyHTML.attribute(details, "open") == []

      assert text(frag, ".cc-bubble-preview") =~ "Imported Claude Code conversation opening line"

      note = text(frag, ".cc-bubble-note")
      line_count = length(String.split(long_text, "\n"))
      assert note =~ "#{line_count} lines"
      assert note =~ commas(String.length(long_text)) <> " chars"

      assert text(frag, ".cc-bubble-full") =~ long_text
      refute html =~ "<script>"
      assert html =~ "&lt;script&gt;alert(1)&lt;/script&gt;"
      assert count(frag, ".cc-bubble .cc-msg-atts .cc-att-chip") == 1
    end

    test "treats a message over 1,200 bytes as long even within 12 lines" do
      long_text = "Start " <> String.duplicate("x", 1_300)

      frag =
        %{
          kind: :user,
          text: long_text,
          input_id: "i",
          command: nil,
          attachments: []
        }
        |> item()
        |> frag()

      assert count(frag, ".cc-bubble-long") == 1
      assert text(frag, ".cc-bubble-full") =~ long_text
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

    test "renders a shell tool card with live ANSI output and a cursor" do
      item = %{
        kind: :tool,
        call_id: "c",
        name: "shell",
        args: %{"command" => "echo hello"},
        status: "running",
        output: nil
      }

      live = %{stdout: "\e[32mhello\e[0m\n", stderr: "warning", truncated: false}
      html = item(item, live: live)
      frag = frag(html)

      assert count(frag, "details#item-1.cc-tool.cc-tool-running") == 1
      assert count(frag, ".cc-tool-badge") == 1
      assert text(frag, ".cc-tool-args") =~ "$ echo hello"
      assert count(frag, ".cc-term-cmd code.hl") == 1
      assert text(frag, ".cc-term-cmd") =~ "echo hello"
      assert count(frag, ".cc-term-out .ansi-fg-2") == 1
      assert text(frag, ".cc-term-out") =~ "hello"
      assert count(frag, ".cc-term-stderr") == 1
      assert text(frag, ".cc-term-stderr") =~ "warning"
      assert count(frag, ".cc-term-cursor") == 1
      assert text(frag, ".cc-tool-status") =~ "…"
      assert count(frag, ".cc-tool-status .cc-tool-spinner") == 1
    end

    test "renders final shell output through ANSI once the call is done" do
      item = %{
        kind: :tool,
        call_id: "c",
        name: "shell",
        args: %{"command" => "ls"},
        status: "ok",
        output: "\e[31mred\e[0m"
      }

      html = item(item)
      frag = frag(html)

      assert count(frag, ".cc-term-out .ansi-fg-1") == 1
      assert count(frag, ".cc-term-cursor") == 0
    end

    test "renders badges and summaries for imported Muse tool names" do
      bash =
        item(%{
          kind: :tool,
          call_id: "c",
          name: "Bash",
          args: %{"command" => "ls -la"},
          status: "ok",
          output: nil
        })
        |> frag()

      assert text(bash, ".cc-tool-badge") == "$"
      assert text(bash, ".cc-tool-args") =~ "$ ls -la"

      read_file =
        item(%{
          kind: :tool,
          call_id: "c",
          name: "ReadFile",
          args: %{"path" => "lib/a.ex"},
          status: "ok",
          output: nil
        })
        |> frag()

      assert text(read_file, ".cc-tool-badge") == "▤"

      read_lower =
        item(%{
          kind: :tool,
          call_id: "c",
          name: "read_file",
          args: %{"file_path" => "lib/a.ex"},
          status: "ok",
          output: nil
        })
        |> frag()

      assert text(read_lower, ".cc-tool-badge") == "▤"
    end

    test "renders a workspace_read card with a path button and highlighted output" do
      html =
        item(%{
          kind: :tool,
          call_id: "c",
          name: "workspace_read",
          args: %{"path" => "lib/a.ex"},
          status: "ok",
          output: "1  defmodule A do\n2  end"
        })

      frag = frag(html)
      button = LazyHTML.query(frag, "button.cc-path")

      assert LazyHTML.attribute(button, "phx-click") == ["open_file"]
      assert LazyHTML.attribute(button, "phx-value-path") == ["lib/a.ex"]
      assert LazyHTML.attribute(button, "data-path") == ["lib/a.ex"]
      assert count(frag, ".cc-file-out") == 1
      assert count(frag, ".cc-file-out code.hl") == 1
      assert text(frag, ".cc-file-out") =~ "defmodule"
    end

    test "renders a workspace_edit card with a diff" do
      edits = [[1, 1, "def b do"]]

      html =
        item(%{
          kind: :tool,
          call_id: "c",
          name: "workspace_edit",
          args: %{"path" => "lib/a.ex", "edits" => edits},
          status: "ok",
          output: "edited"
        })

      frag = frag(html)

      assert count(frag, ".cc-diff") == 1
      assert text(frag, ".cc-diff-path") == "lib/a.ex"
      assert count(frag, ".cc-diff-body") == 1
      assert count(frag, ".diff-add") >= 1
      assert count(frag, ".diff-hunk") >= 1
      assert text(frag, ".cc-tool-output") =~ "edited"
    end

    test "renders a workspace_write card with a diff" do
      html =
        item(%{
          kind: :tool,
          call_id: "c",
          name: "workspace_write",
          args: %{"path" => "new.txt", "content" => "hello"},
          status: "ok",
          output: nil
        })

      frag = frag(html)
      assert count(frag, ".cc-diff") == 1
      assert text(frag, ".cc-diff-path") == "new.txt"
      assert count(frag, ".diff-add") >= 1
    end

    test "falls back to pretty JSON for invalid edit arguments" do
      html =
        item(%{
          kind: :tool,
          call_id: "c",
          name: "workspace_edit",
          args: %{"path" => "lib/a.ex", "edits" => "nope"},
          status: "ok",
          output: nil
        })

      assert html =~ "cc-tool-input"
      refute html =~ "cc-diff"
    end
  end

  test "pending/1 renders queued messages with a withdraw button" do
    html =
      render_component(&ChatComponents.pending/1,
        pending: [%{input_id: "input-1", text: "queued text"}]
      )

    frag = frag(html)
    assert count(frag, ".cc-msg.cc-msg-user.cc-msg-pending") == 1
    assert text(frag, ".cc-msg-pending .cc-bubble") =~ "queued text"
    assert text(frag, ".cc-msg-pending") =~ "queued"

    button = LazyHTML.query(frag, "button.cc-withdraw")
    assert LazyHTML.attribute(button, "phx-click") == ["withdraw"]
    assert LazyHTML.attribute(button, "phx-value-input_id") == ["input-1"]
    assert LazyHTML.attribute(button, "aria-label") == ["Remove queued message"]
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

  test "approvals/1 renders tailored previews for shell, edit, write, read and search" do
    shell = %{
      "id" => "c-shell",
      "name" => "shell",
      "args" => %{"command" => "ls -la"},
      "reason" => nil
    }

    shell_frag = frag(render_component(&ChatComponents.approvals/1, approvals: [shell]))
    assert count(shell_frag, ".cc-terminal .cc-term-cmd") == 1
    assert text(shell_frag, ".cc-term-cmd") =~ "$"
    assert text(shell_frag, ".cc-term-cmd") =~ "ls -la"

    edits = [[1, 1, "new"]]

    edit = %{
      "id" => "c-edit",
      "name" => "workspace_edit",
      "args" => %{"path" => "lib/a.ex", "edits" => edits},
      "reason" => "writes a file"
    }

    edit_frag = frag(render_component(&ChatComponents.approvals/1, approvals: [edit]))
    assert count(edit_frag, ".cc-diff") == 1
    assert text(edit_frag, ".cc-diff-path") == "lib/a.ex"
    assert count(edit_frag, ".diff-add") >= 1

    write = %{
      "id" => "c-write",
      "name" => "workspace_write",
      "args" => %{"path" => "new.txt", "content" => "hello"},
      "reason" => nil
    }

    write_frag = frag(render_component(&ChatComponents.approvals/1, approvals: [write]))
    assert count(write_frag, ".cc-diff") == 1
    assert text(write_frag, ".cc-diff-path") == "new.txt"

    read = %{
      "id" => "c-read",
      "name" => "workspace_read",
      "args" => %{"path" => "lib/a.ex", "offset" => 10, "limit" => 20},
      "reason" => nil
    }

    read_frag = frag(render_component(&ChatComponents.approvals/1, approvals: [read]))
    assert text(read_frag, ".cc-preview-line code.cc-path") == "lib/a.ex"
    assert text(read_frag, ".cc-preview-line") =~ "offset 10"
    assert text(read_frag, ".cc-preview-line") =~ "limit 20"

    search = %{
      "id" => "c-search",
      "name" => "workspace_search",
      "args" => %{"pattern" => "needle", "path" => "lib", "glob" => "*.ex"},
      "reason" => nil
    }

    search_frag = frag(render_component(&ChatComponents.approvals/1, approvals: [search]))
    assert text(search_frag, ".cc-preview-line") =~ "needle"
    assert text(search_frag, ".cc-preview-line") =~ "lib"
    assert text(search_frag, ".cc-preview-line") =~ "*.ex"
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

  test "topbar/1 renders safe links, usage and effort chips" do
    links = [
      %{
        "system" => "github",
        "key" => "k",
        "repo" => "acme/app",
        "branch" => "main",
        "issue" => 12,
        "pr" => 7,
        "url" => "https://example.com/run/1"
      },
      %{"system" => "local", "key" => "k2", "url" => "javascript:alert(1)"}
    ]

    usage = %{
      "turn" => %{"input" => 1_200, "output" => 340},
      "session" => %{"input" => 9_999, "output" => 1}
    }

    html =
      render_component(&ChatComponents.topbar/1,
        title: "Fancy",
        activity: :running,
        links: links,
        usage: usage,
        effort: "high"
      )

    frag = frag(html)

    assert count(frag, ".cc-links a.cc-link") == 1
    assert count(frag, ".cc-links span.cc-link") == 1
    anchors = LazyHTML.query(frag, ".cc-links a.cc-link")
    assert LazyHTML.attribute(anchors, "target") == ["_blank"]
    assert LazyHTML.attribute(anchors, "rel") == ["noopener noreferrer"]
    assert LazyHTML.attribute(anchors, "href") == ["https://example.com/run/1"]
    assert text(frag, ".cc-links a.cc-link") =~ "acme/app"
    assert text(frag, ".cc-links a.cc-link") =~ "main"
    assert text(frag, ".cc-links a.cc-link") =~ "#12"
    assert text(frag, ".cc-links a.cc-link") =~ "!7"
    assert count(frag, ".cc-usage") == 1
    assert text(frag, ".cc-usage") == "1.2k↑ 340↓ tokens"
    assert text(frag, ".cc-effort") == "effort: high"
    assert count(frag, "button[data-cc-theme]") == 1

    session_only =
      render_component(&ChatComponents.topbar/1,
        title: "Fancy",
        activity: :idle,
        usage: %{
          "turn" => %{"input" => 0, "output" => 0},
          "session" => %{"input" => 2_000, "output" => 5}
        }
      )
      |> frag()

    assert text(session_only, ".cc-usage") == "2k↑ 5↓ tokens"

    zero_usage =
      render_component(&ChatComponents.topbar/1,
        title: "Empty",
        activity: :idle,
        usage: %{
          "turn" => %{"input" => 0, "output" => 0},
          "session" => %{"input" => 0, "output" => 0}
        }
      )
      |> frag()

    assert count(zero_usage, ".cc-usage") == 0
  end

  describe "composer/1" do
    test "carries the lane, send and stop controls" do
      idle =
        render_component(&ChatComponents.composer/1,
          draft: "hello",
          plugins_path: "/console/chat/plugins"
        )
        |> frag()

      lane = LazyHTML.query(idle, "form#cc-composer input[name=lane]")
      assert LazyHTML.attribute(lane, "type") == ["hidden"]
      assert LazyHTML.attribute(lane, "value") == ["follow_up"]
      assert count(idle, "button.cc-send[type=submit][data-cc-send]") == 1

      assert LazyHTML.attribute(LazyHTML.query(idle, "button.cc-send[type=submit]"), "aria-label") ==
               ["Send"]

      assert count(idle, "button.cc-send.cc-stop") == 0
      assert count(idle, "button.cc-icon-btn.cc-attach[phx-click=attach_toggle]") == 1
      assert count(idle, "a.cc-icon-btn[aria-label=Plugins]") == 1
      assert count(idle, "button[data-cc-mode-toggle][phx-click=toggle_mode]") == 1
      assert text(idle, "button[data-cc-mode-toggle]") |> String.trim() == "Execute"

      running =
        render_component(&ChatComponents.composer/1,
          draft: "hello",
          plugins_path: "/console/chat/plugins",
          running: true
        )
        |> frag()

      lane = LazyHTML.query(running, "form#cc-composer input[name=lane]")
      assert LazyHTML.attribute(lane, "value") == ["steering"]
      assert count(running, "button.cc-send.cc-stop[phx-click=stop]") == 1

      assert LazyHTML.attribute(
               LazyHTML.query(running, "button.cc-send[type=submit]"),
               "aria-label"
             ) == ["Steer"]
    end

    test "renders effort and new-chat workspace selects" do
      workspaces = [
        %{label: "Cosmo", path: "/src/cosmo", branch: "main"},
        %{label: "Other", path: "/src/other", branch: nil}
      ]

      html =
        render_component(&ChatComponents.composer/1,
          draft: "",
          plugins_path: "/console/chat/plugins",
          new_chat: true,
          effort: "high",
          workspaces: workspaces,
          workspace: "/src/cosmo"
        )
        |> frag()

      assert count(html, "select[name=effort] option") == 4

      assert Enum.map(
               LazyHTML.query(html, "select[name=effort] option"),
               &LazyHTML.attribute(&1, "value")
             ) ==
               [["auto"], ["low"], ["medium"], ["high"]]

      assert LazyHTML.attribute(
               LazyHTML.query(html, "select[name=effort] option[selected]"),
               "value"
             ) ==
               ["high"]

      options = LazyHTML.query(html, "select[name=workspace] option")

      assert Enum.map(options, &LazyHTML.attribute(&1, "value")) == [
               ["/src/cosmo"],
               ["/src/other"]
             ]

      assert LazyHTML.text(Enum.at(options, 0)) |> String.trim() == "Cosmo · main"
      assert LazyHTML.text(Enum.at(options, 1)) |> String.trim() == "Other"

      assert LazyHTML.attribute(
               LazyHTML.query(html, "select[name=workspace] option[selected]"),
               "value"
             ) ==
               ["/src/cosmo"]

      assert count(html, ".cc-chip.cc-workspace") == 0
    end

    test "shows the open chat workspace chip with its branch" do
      workspaces = [%{label: "Cosmo", path: "/src/cosmo", branch: "main"}]

      html =
        render_component(&ChatComponents.composer/1,
          draft: "",
          plugins_path: "/console/chat/plugins",
          workspace: "/src/cosmo",
          branch: "feature/x",
          workspaces: workspaces
        )
        |> frag()

      assert count(html, ".cc-chip.cc-workspace") == 1
      assert text(html, ".cc-chip.cc-workspace") |> String.trim() == "Cosmo · feature/x"
    end

    test "renders the attach picker and attachment chips" do
      html =
        render_component(&ChatComponents.composer/1,
          draft: "",
          plugins_path: "/console/chat/plugins",
          attachments: [%{path: "lib/a.ex"}],
          attach_picker: [%{path: "lib/a.ex"}, %{path: "lib/b.ex"}]
        )
        |> frag()

      assert count(html, ".cc-attach-picker") == 1
      assert text(html, ".cc-attach-picker-title") == "Attach workspace files"

      options = LazyHTML.query(html, ".cc-attach-picker button[phx-click=attach_add]")

      assert Enum.map(options, &LazyHTML.attribute(&1, "phx-value-path")) == [
               ["lib/a.ex"],
               ["lib/b.ex"]
             ]

      assert count(html, ".cc-attach-chips .cc-attach-chip") == 1
      assert text(html, ".cc-attach-chips .cc-attach-chip") =~ "lib/a.ex"

      remove = LazyHTML.query(html, ".cc-attach-chip button[phx-click=attach_remove]")
      assert LazyHTML.attribute(remove, "phx-value-path") == ["lib/a.ex"]

      empty =
        render_component(&ChatComponents.composer/1,
          draft: "",
          plugins_path: "/console/chat/plugins",
          attach_picker: []
        )
        |> frag()

      assert count(empty, ".cc-attach-picker") == 1
      assert text(empty, ".cc-attach-picker .cc-muted") =~ "no files"
    end

    test "renders the mention menu container and slash suggestions" do
      suggestion = %{token: "help", hint: nil, description: "Show help", plugin: nil}

      html =
        render_component(&ChatComponents.composer/1,
          draft: "/",
          plugins_path: "/console/chat/plugins",
          suggestions: [suggestion]
        )
        |> frag()

      assert count(html, "form#cc-composer #cc-slash") == 1

      assert count(
               html,
               "form#cc-composer #cc-mention.cc-slash.cc-mention[role=listbox][aria-label=Files][hidden]"
             ) == 1

      assert count(html, "#cc-slash + #cc-mention") == 1
      slash_items = LazyHTML.query(html, "#cc-slash .cc-slash-item")
      assert LazyHTML.attribute(slash_items, "data-cc-command") == ["/help "]
    end

    test "shows plan mode state on the mode toggle" do
      html =
        render_component(&ChatComponents.composer/1,
          draft: "",
          plugins_path: "/console/chat/plugins",
          mode: "plan"
        )
        |> frag()

      assert text(html, "button[data-cc-mode-toggle]") |> String.trim() == "Plan mode"

      assert LazyHTML.attribute(
               LazyHTML.query(html, "button[data-cc-mode-toggle]"),
               "aria-pressed"
             ) == ["true"]
    end

    test "shows the disabled reason" do
      html =
        render_component(&ChatComponents.composer/1,
          draft: "",
          plugins_path: "/console/chat/plugins",
          disabled_reason: "No model configured"
        )
        |> frag()

      assert text(html, "#cc-disabled") =~ "No model configured"
      assert count(html, "button.cc-send[type=submit][disabled]") == 1
    end
  end

  test "empty_pills/1 offers plan, command and plugin actions" do
    html =
      (&ChatComponents.empty_pills/1)
      |> render_component(plugins_path: "/console/chat/plugins")
      |> LazyHTML.from_fragment()

    plan =
      LazyHTML.query(
        html,
        "button[phx-click=set_mode][phx-value-mode=plan][data-cc-focus-composer]"
      )

    assert Enum.count(plan) == 1
    assert LazyHTML.text(plan) =~ "Plan new idea"
    assert LazyHTML.text(plan) =~ "⇧Tab"

    commands =
      Enum.map(
        LazyHTML.query(html, "[data-cc-command]"),
        &LazyHTML.attribute(&1, "data-cc-command")
      )

    assert ["Explain how this repository is laid out"] in commands
    assert ["/help "] in commands

    imports = LazyHTML.query(html, "button.cc-pill-import[phx-click=import_claude]")
    assert Enum.count(imports) == 1
    assert LazyHTML.text(imports) =~ "Import Claude Code chats"

    muse_imports = LazyHTML.query(html, "button.cc-pill-import[phx-click=import_muse]")
    assert Enum.count(muse_imports) == 1
    assert LazyHTML.text(muse_imports) =~ "Import Muse chats"
  end

  test "thinking/1 shows the spinner and effort badge only while active" do
    html =
      render_component(&ChatComponents.thinking/1,
        activity: :running,
        reason: nil,
        effort: "high"
      )
      |> frag()

    assert count(html, ".cc-thinking .cc-spinner") == 1
    assert text(html, ".cc-thinking") =~ "Thinking"
    assert text(html, ".cc-thinking-effort") == "effort: high"

    idle =
      render_component(&ChatComponents.thinking/1, activity: :idle, reason: nil, effort: "high")
      |> frag()

    assert count(idle, ".cc-thinking") == 0
  end

  test "file_panel/1 renders the open file and nothing for nil" do
    empty = render_component(&ChatComponents.file_panel/1, panel: nil)
    assert count(frag(empty), "#cc-file-panel") == 0

    panel = %{path: "lib/a.ex", content: "defmodule A do\nend", language: "elixir"}

    html = render_component(&ChatComponents.file_panel/1, panel: panel)
    html_frag = frag(html)

    panel_node = LazyHTML.query(html_frag, "aside#cc-file-panel.cc-file-panel")
    assert LazyHTML.attribute(panel_node, "aria-label") == ["File viewer"]
    assert text(html_frag, ".cc-file-head .cc-file-path") == "lib/a.ex"
    assert count(html_frag, ".cc-file-head button.cc-file-close[phx-click=close_file]") == 1
    assert count(html_frag, "pre.cc-file-code code.hl") == 1
    assert text(html_frag, "pre.cc-file-code") =~ "defmodule"
  end
end
