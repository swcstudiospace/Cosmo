defmodule CosmoHost.Agent.Tools.Bridge do
  @moduledoc """
  `tool_search`, `tool_describe` and `tool_call`: the served kept tools the
  agent does not hold by default, found and run on demand (after Hermes's
  deferred tools). `CosmoHost.ToolCatalogue` describes them.

  Every `tool_call` asks the operator, and runs only for the operator's
  primary session. Only catalogued argument names reach the tool; an
  approval-required tool gets `"approved" => true` here, after the answer.
  Tools that record a person's approval or confirmation are not callable,
  and no argument naming who acted is accepted.
  """

  alias CosmoHost.{KeptTools, ToolCatalogue}
  alias CosmoHost.Agent.Tools
  alias CosmoHost.Agent.Tools.Builtin

  @max_queries 7
  @max_names 10
  @max_hits 8

  # Fixed-data tools, and those whose record says a person approved or confirmed.
  @excluded ~w(omega_capacity cron_jobs_list qua_receipt_approve qua_contract_ack
               store_tags_set)

  # Arguments that say who acted. A model does not choose that.
  @identity ~w(actor approver checker verified_by)

  @spec tools() :: [Tools.tool()]
  def tools do
    [
      tool(
        "tool_search",
        "read",
        "allow",
        "Find tools that are not in your list. Give what you want to do, in words.",
        %{"queries" => strings(@max_queries)},
        "queries",
        &search/2
      ),
      tool(
        "tool_describe",
        "read",
        "allow",
        "The arguments of tools found by tool_search.",
        %{"names" => strings(@max_names)},
        "names",
        &describe/2
      ),
      tool(
        "tool_call",
        "external",
        "ask",
        "Run a tool found by tool_search, with the arguments tool_describe lists.",
        %{"name" => %{"type" => "string"}, "arguments" => %{"type" => "object"}},
        "name",
        &call/2
      )
    ]
  end

  @doc "The names `tool_call` can run."
  @spec callable() :: [String.t()]
  def callable do
    served = MapSet.new(KeptTools.tools())
    Enum.filter(ToolCatalogue.names(), &(MapSet.member?(served, &1) and &1 not in @excluded))
  end

  @doc "Served tools left out of `tool_call` on purpose."
  @spec excluded() :: [String.t()]
  def excluded, do: @excluded

  defp tool(name, class, decision, description, properties, required, run) do
    %{
      name: name,
      class: class,
      decision: decision,
      interruptible: class == "read",
      ends_turn: false,
      required: [required],
      description: description,
      schema: %{"type" => "object", "properties" => properties, "required" => [required]},
      timeout_ms: 180_000,
      run: run
    }
  end

  defp strings(max),
    do: %{"type" => "array", "items" => %{"type" => "string"}, "maxItems" => max}

  # ------------------------------------------------------------------

  defp search(%{"queries" => [_ | _] = queries}, _context)
       when length(queries) <= @max_queries do
    if Enum.all?(queries, &is_binary/1),
      do: {:ok, Jason.encode!(Enum.map(queries, &%{"query" => &1, "tools" => hits(&1)}))},
      else: {:error, "queries must be strings"}
  end

  defp search(_args, _context), do: {:error, "queries must be 1 to #{@max_queries} strings"}

  # A word in the name counts for more than one in the description.
  defp hits(query) do
    words = words(query)

    callable()
    |> Enum.map(&{score(&1, words), &1})
    |> Enum.filter(fn {score, _name} -> score > 0 end)
    |> Enum.sort_by(fn {score, name} -> {-score, name} end)
    |> Enum.take(@max_hits)
    |> Enum.map(fn {_score, name} ->
      %{"name" => name, "description" => ToolCatalogue.entry(name).description}
    end)
  end

  defp score(name, words) do
    named = words(name)
    described = words(ToolCatalogue.entry(name).description)

    Enum.sum_by(words, fn word ->
      cond do
        word in named -> 3
        word in described -> 1
        true -> 0
      end
    end)
  end

  defp words(text) do
    text |> String.downcase() |> String.split(~r/[^a-z0-9]+/, trim: true) |> Enum.uniq()
  end

  # The catalogue's entry as the bridge offers it.
  defp entry(name) do
    entry = ToolCatalogue.entry(name)
    %{entry | properties: Map.drop(entry.properties, @identity)}
  end

  defp describe(%{"names" => [_ | _] = names}, _context) when length(names) <= @max_names do
    described =
      Map.new(names, fn name ->
        if is_binary(name) and name in callable(),
          do: {name, entry(name)},
          else: {inspect(name), "not a tool tool_call can run"}
      end)

    {:ok, Jason.encode!(described)}
  end

  defp describe(_args, _context), do: {:error, "names must be 1 to #{@max_names} strings"}

  defp call(%{"name" => name} = args, context) do
    arguments = args["arguments"] || %{}

    cond do
      Map.get(context, :principal) != "operator" ->
        {:error, "tool_call: operator_only"}

      Map.get(context, :kind) not in [nil, "primary"] ->
        {:error, "tool_call: primary_only"}

      name not in callable() ->
        {:error, "tool_call: no such tool; use tool_search to find one"}

      not is_map(arguments) ->
        {:error, "tool_call: arguments must be an object"}

      true ->
        run_checked(name, entry(name), arguments, context)
    end
  end

  defp call(_args, _context), do: {:error, "tool_call: name is required"}

  defp run_checked(name, entry, arguments, context) do
    arguments = Map.reject(arguments, fn {_key, value} -> is_nil(value) end)
    unknown = Map.keys(arguments) -- Map.keys(entry.properties)
    missing = Enum.find(entry.required, &(Map.get(arguments, &1) in [nil, ""]))

    cond do
      unknown != [] ->
        accepted = entry.properties |> Map.keys() |> Enum.sort() |> Enum.join(", ")
        {:error, "#{name}: unknown arguments; it takes: #{accepted}"}

      missing ->
        {:error, "#{name}: #{missing} is required"}

      true ->
        dispatch(name, arguments, context)
    end
  end

  defp dispatch(name, arguments, context) do
    arguments = Map.put(arguments, "correlation", "agent:#{context[:session_id]}")

    arguments =
      if name in KeptTools.approval_required_tools(),
        do: Map.put(arguments, "approved", true),
        else: arguments

    name |> KeptTools.run(arguments) |> Builtin.answer()
  end
end
