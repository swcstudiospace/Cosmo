defmodule CosmoHost.Agent.Tools.Memory do
  @moduledoc """
  The tools that keep what was learnt: `memory` (the bounded notes of
  `CosmoHost.Agent.Memory`) and `lesson_mint` (a Learnt Lesson in the
  learning continuum, through its own gates). Both outlive the session, so
  each call waits for the operator's approval, and child sessions are not
  given them (`CosmoHost.Agent.Tools.Delegate`).
  """

  alias CosmoHost.Agent.MemoryProvider
  alias CosmoHost.Learning

  @spec tools() :: [CosmoHost.Agent.Tools.tool()]
  def tools do
    [
      tool(
        "memory",
        "Keep a short durable fact. store \"user\" (about the operator, 1375 chars) or " <>
          "\"memory\" (about the environment, 2200 chars). action add needs content; " <>
          "replace needs old_text (a unique substring of one entry) and content; " <>
          "remove needs old_text.",
        ["action", "store"],
        %{
          "action" => %{"type" => "string", "enum" => ["add", "replace", "remove"]},
          "store" => %{"type" => "string", "enum" => ["user", "memory"]},
          "content" => %{"type" => "string"},
          "old_text" => %{"type" => "string"}
        },
        &memory/2
      ),
      tool(
        "lesson_mint",
        "Record a reusable lesson. trigger, action and outcome are factual clauses of " <>
          "at least 24 characters: when it applies, the rule, and why. slug is lowercase " <>
          "with hyphens. task_classes: code-change, research, review, ops, forge, recall, " <>
          "trading-read, other.",
        ["slug", "trigger", "action", "outcome"],
        %{
          "slug" => %{"type" => "string"},
          "trigger" => %{"type" => "string"},
          "action" => %{"type" => "string"},
          "outcome" => %{"type" => "string"},
          "task_classes" => %{"type" => "array", "items" => %{"type" => "string"}},
          "capability_tags" => %{"type" => "array", "items" => %{"type" => "string"}}
        },
        &lesson_mint/2
      )
    ]
  end

  defp tool(name, description, required, properties, run) do
    %{
      name: name,
      class: "write",
      decision: "ask",
      interruptible: false,
      ends_turn: false,
      required: required,
      description: description,
      schema: %{"type" => "object", "properties" => properties, "required" => required},
      timeout_ms: 30_000,
      run: run
    }
  end

  defp memory(%{"action" => "add", "store" => store, "content" => content}, context),
    do: saved(MemoryProvider.add(store, content, source(context)))

  defp memory(
         %{"action" => "replace", "store" => store, "old_text" => old, "content" => content},
         context
       ),
       do: saved(MemoryProvider.replace(store, old, content, source(context)))

  defp memory(%{"action" => "remove", "store" => store, "old_text" => old}, _context),
    do: saved(MemoryProvider.remove(store, old))

  defp memory(_args, _context),
    do: {:error, "need action add (content), replace (old_text, content) or remove (old_text)"}

  defp source(%{kind: kind, session_id: id}), do: "#{kind} session #{id}"
  defp source(_context), do: "unknown"

  defp saved({:ok, usage}), do: {:ok, "saved; " <> usage}
  defp saved({:error, _} = error), do: error

  defp lesson_mint(args, _context) do
    fields = Enum.map(["slug", "trigger", "action", "outcome"], &args[&1])
    tags = args["capability_tags"] || []
    classes = args["task_classes"] || if(tags == [], do: ["other"], else: [])

    cond do
      not Enum.all?(fields, &is_binary/1) ->
        {:error, "slug, trigger, action and outcome must be text"}

      not (is_list(tags) and Enum.all?(tags, &is_binary/1)) ->
        {:error, "capability_tags must be text"}

      not (is_list(classes) and Enum.all?(classes, &is_binary/1)) ->
        {:error, "task_classes must be text"}

      why = MemoryProvider.refusal(Enum.join(fields ++ List.wrap(tags), "\n")) ->
        {:error, why}

      true ->
        [slug, trigger, action, outcome] = fields

        %{
          "slug" => "lesson:" <> String.replace_prefix(slug, "lesson:", ""),
          "trigger_kind" => "manual",
          "body" => %{"trigger" => trigger, "action" => action, "outcome" => outcome},
          "task_classes" => classes,
          "capability_tags" => tags
        }
        |> Learning.mint_lesson()
        |> minted()
    end
  end

  defp minted({:ok, lesson}), do: {:ok, "minted #{lesson["slug"]} (#{lesson["lesson_id"]})"}
  defp minted({:error, reason}), do: {:error, "not minted: " <> inspect(reason, limit: 20)}
end
