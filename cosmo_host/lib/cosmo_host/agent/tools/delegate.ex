defmodule CosmoHost.Agent.Tools.Delegate do
  @moduledoc """
  The `delegate` tool: one task run by a child session, whose final reply is the
  result. A child gets no tool its parent does not hold and none that writes
  persistent memory, children go two deep, and a parent has at most four
  running. `superpose` runs its children through `with_slot/3` and `run_child/3`,
  under the same limits.

  Each child carries a delegation receipt in the parent's journal
  (`CosmoHost.Agent.DelegationReceipts`): opened with its work order, settled
  with its outcome. A child that never settles — its waiter died, it timed
  out, it failed — leaves a resumable receipt, and `continue_child/3` takes
  the work up again in a successor child from that receipt.

  Options for structured coordination (Phase 7):

    * `result` is an optional JSON schema (object schema). When given, the
      child is also given a terminal `yield` tool whose schema matches and
      whose `ends_turn` is true; the child's arguments are validated before the
      tool succeeds (invalid attempts are tool errors the child can retry) and
      again before the delegation settles. The parent receives the validated
      result as a JSON string, keeping the string reply contract.
    * `role` names the child's role for the keep-alive pool key and the durable
      child registry.
    * With `:keep_alive_children` (delegate/session option or context, default
      off), a child that completes normally returns to `ChildPool` idle and the
      next matching delegation reuses the same session id and process.
      `:child_pool_size` and `:child_pool_ttl_ms` configure the pool.
    * Every child is recorded in `CosmoHost.Agent.ChildRegistry`.
  """

  alias CosmoHost.Agent

  alias CosmoHost.Agent.{
    Board,
    ChildPool,
    ChildRegistry,
    DelegationReceipts,
    Family,
    Tools
  }

  require Logger

  @name "delegate"
  @max_depth 2
  @max_children 4
  @max_model_calls 8
  @max_role 100
  @default_pool_size 2
  @default_pool_ttl_ms 60_000
  # Persistent notes and lessons reach later sessions: never a child's to write.
  # A child's question to the operator would outlive the turn its parent awaits.
  @parent_only ["memory", "lesson_mint", "ask_operator"]
  # The tools that open child sessions: withheld from the deepest children.
  @spawning [@name, "superpose"]
  @slot_poll_ms 50
  @result_types ["object", "array", "string", "number", "integer", "boolean", "null"]

  @spec tools() :: [Tools.tool()]
  def tools do
    [
      %{
        name: @name,
        class: "execute",
        # A child can never do more than its parent may.
        decision: "allow",
        interruptible: true,
        ends_turn: false,
        required: ["task"],
        description:
          "Hand a self-contained task to a child agent session and get its final reply. " <>
            "The child sees only the task and the context given here. Pass result as an " <>
            "object JSON schema to require a validated structured return through a yield tool; " <>
            "pass role (and keep_alive) to group reusable children.",
        schema: %{
          "type" => "object",
          "properties" => %{
            "task" => %{"type" => "string"},
            "context" => %{"type" => "string"},
            "result" => %{
              "type" => "object",
              "description" => "JSON schema for the child's structured result (object schema)."
            },
            "role" => %{"type" => "string"},
            "keep_alive" => %{"type" => "boolean"}
          },
          "required" => ["task"]
        },
        timeout_ms: 30 * 60_000,
        run: &run/2
      }
    ]
  end

  defp run(_args, %{depth: depth}) when depth >= @max_depth,
    do: {:error, "delegation refused: a session at depth #{depth} cannot delegate"}

  defp run(%{"task" => task} = args, context) when is_binary(task) and task != "" do
    content = content(task, args["context"])

    with {:ok, result_schema} <- result_schema(args["result"]) do
      opts = [
        title: "delegated: " <> one_line(content),
        result: result_schema,
        role: role(args["role"]),
        keep_alive: keep_alive_arg(args["keep_alive"]),
        family_tools: family_tools?([], context)
      ]

      case with_slot(context.session_id, :refuse, fn -> run_child(content, context, opts) end) do
        :full -> {:error, "delegation refused: #{@max_children} children are already running"}
        result -> result
      end
    else
      {:error, reason} -> {:error, reason}
    end
  end

  defp run(_args, _context), do: {:error, "task must be a non-empty string"}

  @doc "The depth at which a session may no longer open children."
  @spec max_depth() :: pos_integer()
  def max_depth, do: @max_depth

  @doc "How many children one parent may have running."
  @spec max_children() :: pos_integer()
  def max_children, do: @max_children

  @doc """
  Run `fun` while holding one of the parent's child slots. When all are taken,
  `:refuse` returns `:full` and `:wait` waits for one to be freed.
  """
  @spec with_slot(String.t(), :refuse | :wait, (-> result)) :: result | :full when result: var
  def with_slot(parent, on_full, fun) do
    case claim(parent) do
      {:ok, slot} ->
        try do
          fun.()
        after
          :global.unregister_name(slot)
        end

      :full when on_full == :wait ->
        Process.sleep(@slot_poll_ms)
        with_slot(parent, on_full, fun)

      :full ->
        :full
    end
  end

  # Each running child holds one of the parent's numbered names. Registration is
  # atomic, and the name is freed if this process is killed.
  defp claim(parent) do
    Enum.find_value(1..@max_children, :full, fn n ->
      slot = {__MODULE__, parent, n}
      if :global.register_name(slot, self()) == :yes, do: {:ok, slot}
    end)
  end

  defp content(task, context) when is_binary(context) and context != "",
    do: task <> "\n\nContext:\n" <> context

  defp content(task, _context), do: task

  @doc """
  Run `content` in a child of the session in `context` and return its final
  reply. Options: `:title`; `:tools`, the parent's tools the child may be given
  (all of them by default); `:result`, an optional JSON schema for a terminal
  `yield` structured return; `:role`; `:keep_alive`; `:family_tools`; and
  `:timeout`, after which the child is cancelled.
  The child is also cancelled when the calling process dies.
  """
  @spec run_child(String.t(), Tools.context(), keyword()) ::
          {:ok, String.t()} | {:error, String.t()}
  def run_child(content, context, opts) do
    case run_child_tracked(content, context, opts) do
      {result, _child_id} -> result
    end
  end

  @doc """
  Continue an interrupted child from its receipt in the parent's journal:
  the receipt's work order is run again in a successor child, the
  continuation is recorded under the receipt's deterministic continuation
  id, and the successor carries its own receipt naming the child it
  continues. A receipt that is missing, completed or already continued
  answers with that error and opens nothing.
  """
  @spec continue_child(String.t(), Tools.context(), keyword()) ::
          {:ok, String.t()} | {:error, String.t()}
  def continue_child(child_id, context, opts \\ []) do
    journal = CosmoHost.Agent.Journal.default()
    parent = context.session_id

    with {:ok, records} <- journal.load(parent),
         {:ok, receipt} <- DelegationReceipts.take_up(records, child_id) do
      work_order = receipt["work_order"]

      run_opts =
        [title: "continued: " <> one_line(work_order), continues: child_id] ++
          Keyword.take(opts, [:timeout, :result, :role, :keep_alive, :family_tools])

      case with_slot(parent, :refuse, fn ->
             # The continuation is claimed in the journal before the successor
             # runs, so a second continuation of the same child is refused
             # from the record, not from timing.
             _ = DelegationReceipts.record_continuation(parent, child_id, nil)
             {result, successor_id} = run_child_tracked(work_order, context, run_opts)

             if is_binary(successor_id),
               do: DelegationReceipts.record_continuation(parent, child_id, successor_id)

             result
           end) do
        :full ->
          {:error, "delegation refused: #{@max_children} children are already running"}

        result ->
          result
      end
    else
      {:error, :not_found} -> {:error, "no delegation receipt for child #{child_id}"}
      {:error, :already_continued} -> {:error, "child #{child_id} was already continued"}
      {:error, :not_resumable} -> {:error, "child #{child_id} completed; nothing to continue"}
      {:error, reason} -> {:error, "could not read the parent journal: #{inspect(reason)}"}
    end
  end

  # `run_child/3` with the child's id alongside its result, so receipts and
  # continuations can name the child they belong to.
  defp run_child_tracked(content, context, opts) do
    depth = context.depth + 1
    parent = context.session_id
    result_schema = Keyword.get(opts, :result)
    role = Keyword.get(opts, :role)
    pool_cfg = pool_config(context, opts)
    inherited = Map.merge(Map.get(context, :budgets, %{}), Map.take(context, [:hooks, :provider]))
    tools = child_tools(Keyword.get(opts, :tools, context.tools), depth, opts, context)

    key =
      if pool_cfg.enabled do
        pool_key(parent, role, depth, tools, context, result_schema)
      end

    case open_or_acquire(key, pool_cfg, context, opts, depth, parent, tools, inherited) do
      {:ok, child, prior_turn, reused?} ->
        execute_child(
          child,
          prior_turn,
          reused?,
          content,
          opts,
          depth,
          parent,
          role,
          result_schema,
          pool_cfg,
          key
        )

      {:error, reason} ->
        {{:error, "could not open a child session: #{inspect(reason, limit: 20)}"}, nil}
    end
  end

  defp open_or_acquire(key, pool_cfg, context, opts, depth, parent, tools, inherited) do
    if pool_cfg.enabled do
      case ChildPool.acquire(key) do
        {:ok, entry} ->
          {:ok, entry.child_id, entry.turn || 0, true}

        :miss ->
          open_child(context, opts, depth, parent, tools, inherited, pool_cfg)
          |> fresh()
      end
    else
      open_child(context, opts, depth, parent, tools, inherited, pool_cfg) |> fresh()
    end
  end

  defp fresh({:ok, child}), do: {:ok, child, 0, false}
  defp fresh({:error, reason}), do: {:error, reason}

  defp open_child(context, opts, depth, parent, tools, inherited, pool_cfg) do
    session =
      [
        kind: "child",
        depth: depth,
        parent: parent,
        owner: context.principal,
        title: Keyword.fetch!(opts, :title),
        tools: tools,
        max_model_calls: @max_model_calls,
        keep_alive_children: pool_cfg.enabled,
        child_pool_size: pool_cfg.size,
        child_pool_ttl_ms: pool_cfg.ttl_ms,
        family_tools: family_tools?(opts, context)
      ] ++ Map.to_list(inherited)

    Agent.open_session(session)
  end

  defp execute_child(
         child,
         prior_turn,
         reused?,
         content,
         opts,
         depth,
         parent,
         role,
         result_schema,
         pool_cfg,
         key
       ) do
    :ok = Agent.subscribe_turns()
    watcher = watch(child)

    _ =
      ChildRegistry.record(parent, child, %{
        "role" => role,
        "depth" => depth,
        "status" => "running",
        "pooled" => false,
        "title" => Keyword.get(opts, :title)
      })

    # The receipt is written before the work is submitted: a waiter killed
    # mid-work leaves a started, resumable receipt, not nothing.
    receipt(
      DelegationReceipts.record_started(parent, child, content,
        title: Keyword.get(opts, :title),
        continues: Keyword.get(opts, :continues)
      )
    )

    {result, status, turn} =
      try do
        with {:ok, _input} <-
               Agent.submit(child, content, lane: "follow_up", source: "runtime") do
          case await(child, Keyword.get(opts, :timeout, :infinity), prior_turn, result_schema) do
            {:ok, value, turn} -> {{:ok, value}, "completed", turn}
            {:error, error_status, message, turn} -> {{:error, message}, error_status, turn}
          end
        else
          {:error, reason} ->
            {{:error, "the child did not accept the task: #{inspect(reason)}"}, "interrupted",
             nil}
        end
      after
        send(watcher, :done)
      end

    outcome =
      case result do
        {:ok, text} -> text
        {:error, message} -> message
      end

    receipt(DelegationReceipts.record_settled(parent, child, status, outcome))

    {pooled, registry_status} =
      settle_pool(result, status, turn, child, parent, role, depth, pool_cfg, key, reused?)

    maybe_terminate_reused(reused?, status, child)

    _ =
      ChildRegistry.record(parent, child, %{
        "role" => role,
        "depth" => depth,
        "status" => registry_status,
        "pooled" => pooled,
        "outcome" => outcome
      })

    {result, child}
  end

  defp settle_pool(
         {:ok, _value},
         "completed",
         turn,
         child,
         parent,
         role,
         depth,
         %{enabled: true} = pool_cfg,
         key,
         _reused?
       )
       when is_integer(turn) do
    entry = %{
      child_id: child,
      parent_id: parent,
      role: role,
      depth: depth,
      turn: turn,
      size: pool_cfg.size,
      ttl_ms: pool_cfg.ttl_ms
    }

    case ChildPool.release(key, entry) do
      :ok -> {true, "pooled"}
      {:error, _reason} -> {false, "completed"}
    end
  end

  defp settle_pool(
         _result,
         status,
         _turn,
         _child,
         _parent,
         _role,
         _depth,
         _pool_cfg,
         _key,
         _reused?
       ),
       do: {false, status}

  defp maybe_terminate_reused(true, status, child) when status != "completed",
    do: ChildPool.terminate_child(child)

  defp maybe_terminate_reused(_reused, _status, _child), do: :ok

  # A receipt that cannot be written (a live parent holding its file lease)
  # is reported, never allowed to fail the delegation it describes.
  defp receipt(:ok), do: :ok

  defp receipt({:error, reason}) do
    Logger.warning("delegation receipt not recorded: #{inspect(reason)}")
    :ok
  end

  # The parent's own definitions, so a child never gets a looser one.
  defp child_tools(granted, depth, opts, context) do
    tool = %{name: "yield"}

    withheld =
      if depth >= @max_depth,
        do: @parent_only ++ @spawning,
        else: @parent_only

    tools = Enum.reject(granted, &(&1.name in withheld))

    tools =
      if opts[:result] do
        Enum.reject(tools, &(&1.name == tool.name)) ++ [yield_tool(opts[:result])]
      else
        tools
      end

    if family_tools?(opts, context) do
      extra = Family.tools() ++ Board.tools()
      names = MapSet.new(tools, & &1.name)
      tools ++ Enum.reject(extra, &MapSet.member?(names, &1.name))
    else
      tools
    end
  end

  defp family_tools?(opts, context) do
    Keyword.get(opts, :family_tools) == true or Map.get(context, :family_tools) == true
  end

  # ------------------------------------------------------------------
  # Structured results

  @doc """
  The terminal `yield` tool for `schema`: its arguments are the structured
  result, validated before success, and a successful call ends the turn.
  """
  @spec yield_tool(map()) :: Tools.tool()
  def yield_tool(schema) do
    schema = ensure_object(normalize_schema(schema))
    required = Map.get(schema, "required", [])

    %{
      name: "yield",
      class: "read",
      decision: "allow",
      interruptible: false,
      ends_turn: true,
      required: required,
      description:
        "Return the final structured result and end the turn. Pass one object matching " <>
          "the required result schema; an invalid result is refused so you can correct it.",
      schema: schema,
      timeout_ms: 60_000,
      run: fn args, _context -> validate_yield(args, schema) end
    }
  end

  @doc false
  @spec validate_yield(map(), map()) :: {:ok, String.t()} | {:error, String.t()}
  def validate_yield(args, schema) do
    case validate_value(args, schema, "") do
      {:ok, value} -> {:ok, Jason.encode!(value)}
      {:error, reason} -> {:error, "invalid structured result: " <> reason}
    end
  end

  # An optional JSON schema on the delegate call.
  defp result_schema(nil), do: {:ok, nil}

  defp result_schema(schema) when is_binary(schema) do
    case Jason.decode(schema) do
      {:ok, decoded} -> result_schema(decoded)
      {:error, _error} -> {:error, "result must be a JSON schema object"}
    end
  end

  defp result_schema(%{} = schema) do
    schema = normalize_schema(schema)

    case validate_schema_definition(schema, true) do
      :ok -> {:ok, ensure_object(schema)}
      {:error, reason} -> {:error, "result schema is invalid: " <> reason}
    end
  end

  defp result_schema(_schema), do: {:error, "result must be a JSON schema object"}

  defp ensure_object(%{"type" => nil} = schema), do: Map.put(schema, "type", "object")

  defp ensure_object(%{} = schema) when not is_map_key(schema, "type"),
    do: Map.put(schema, "type", "object")

  defp ensure_object(schema), do: schema

  defp normalize_schema(%{} = schema) do
    schema = Map.new(schema, fn {key, value} -> {to_string(key), value} end)

    schema =
      case schema["properties"] do
        properties when is_map(properties) ->
          Map.put(
            schema,
            "properties",
            Map.new(properties, fn {key, value} -> {to_string(key), normalize_schema(value)} end)
          )

        _other ->
          schema
      end

    schema =
      case schema["items"] do
        %{} = items -> Map.put(schema, "items", normalize_schema(items))
        _other -> schema
      end

    case schema["required"] do
      list when is_list(list) -> Map.put(schema, "required", Enum.map(list, &to_string/1))
      _other -> schema
    end
  end

  defp normalize_schema(other), do: other

  defp validate_schema_definition(schema, root?) do
    with :ok <- validate_schema_type(schema, root?),
         :ok <- validate_schema_properties(schema),
         :ok <- validate_schema_required(schema),
         :ok <- validate_schema_items(schema),
         :ok <- validate_schema_enum(schema) do
      :ok
    end
  end

  defp validate_schema_type(schema, root?) do
    type = schema["type"]

    cond do
      type == nil and root? ->
        :ok

      type == nil ->
        :ok

      is_binary(type) and type in @result_types ->
        if root? and type != "object",
          do: {:error, "the result schema must describe an object"},
          else: :ok

      true ->
        {:error, "unknown schema type #{inspect(type)}"}
    end
  end

  defp validate_schema_properties(%{"properties" => properties}) when is_map(properties) do
    Enum.reduce_while(properties, :ok, fn {key, schema}, :ok ->
      if is_map(schema) do
        case validate_schema_definition(normalize_schema(schema), false) do
          :ok -> {:cont, :ok}
          {:error, reason} -> {:halt, {:error, "property #{key}: #{reason}"}}
        end
      else
        {:halt, {:error, "property #{key} must be a schema object"}}
      end
    end)
  end

  defp validate_schema_properties(%{"properties" => _other}),
    do: {:error, "properties must be an object"}

  defp validate_schema_properties(_schema), do: :ok

  defp validate_schema_required(%{"required" => required}) when is_list(required) do
    if Enum.all?(required, &is_binary/1),
      do: :ok,
      else: {:error, "required must be a list of property names"}
  end

  defp validate_schema_required(%{"required" => _other}),
    do: {:error, "required must be a list of property names"}

  defp validate_schema_required(_schema), do: :ok

  defp validate_schema_items(%{"items" => %{} = items}) do
    case validate_schema_definition(normalize_schema(items), false) do
      :ok -> :ok
      {:error, reason} -> {:error, "items: #{reason}"}
    end
  end

  defp validate_schema_items(%{"items" => _other}), do: {:error, "items must be a schema object"}
  defp validate_schema_items(_schema), do: :ok

  defp validate_schema_enum(%{"enum" => enum}) when is_list(enum), do: :ok
  defp validate_schema_enum(%{"enum" => _other}), do: {:error, "enum must be a list"}
  defp validate_schema_enum(_schema), do: :ok

  defp validate_value(value, schema, path) when is_map(schema) do
    schema = normalize_schema(schema)

    with :ok <- validate_type(value, schema, path),
         :ok <- validate_enum(value, schema, path),
         :ok <- validate_object_children(value, schema, path),
         :ok <- validate_array_children(value, schema, path) do
      {:ok, value}
    end
  end

  defp validate_value(value, _schema, _path), do: {:ok, value}

  defp validate_type(value, schema, path) do
    case schema["type"] do
      nil ->
        :ok

      "object" ->
        if is_map(value) and not is_struct(value),
          do: :ok,
          else: {:error, at(path, "expected an object")}

      "array" ->
        if is_list(value), do: :ok, else: {:error, at(path, "expected an array")}

      "string" ->
        if is_binary(value), do: :ok, else: {:error, at(path, "expected a string")}

      "integer" ->
        if is_integer(value), do: :ok, else: {:error, at(path, "expected an integer")}

      "number" ->
        if is_integer(value) or is_float(value),
          do: :ok,
          else: {:error, at(path, "expected a number")}

      "boolean" ->
        if is_boolean(value), do: :ok, else: {:error, at(path, "expected a boolean")}

      "null" ->
        if is_nil(value), do: :ok, else: {:error, at(path, "expected null")}

      _other ->
        {:error, at(path, "has an unknown schema type")}
    end
  end

  defp validate_enum(value, %{"enum" => enum}, path) when is_list(enum) do
    if value in enum,
      do: :ok,
      else: {:error, at(path, "must be one of #{inspect(enum)}")}
  end

  defp validate_enum(_value, _schema, _path), do: :ok

  defp validate_object_children(value, schema, path) when is_map(value) do
    required = Map.get(schema, "required", [])
    properties = Map.get(schema, "properties", %{})

    case Enum.find(required, &(not Map.has_key?(value, &1))) do
      nil ->
        Enum.reduce_while(properties, :ok, fn {key, property_schema}, :ok ->
          if Map.has_key?(value, key) do
            child_path = if path == "", do: key, else: path <> "." <> key

            case validate_value(value[key], property_schema, child_path) do
              {:ok, _validated} -> {:cont, :ok}
              {:error, reason} -> {:halt, {:error, reason}}
            end
          else
            {:cont, :ok}
          end
        end)

      missing ->
        {:error, at(path, "missing required property #{missing}")}
    end
  end

  defp validate_object_children(_value, _schema, _path), do: :ok

  defp validate_array_children(value, %{"items" => items}, path)
       when is_list(value) and is_map(items) do
    Enum.reduce_while(Enum.with_index(value), :ok, fn {item, index}, :ok ->
      child_path = "#{path}[#{index}]"

      case validate_value(item, items, child_path) do
        {:ok, _validated} -> {:cont, :ok}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp validate_array_children(_value, _schema, _path), do: :ok

  defp at("", message), do: message
  defp at(path, message), do: "#{path}: #{message}"

  defp extract_structured(child, turn, schema) do
    case Agent.transcript(child) do
      {:ok, entries} ->
        entries =
          entries
          |> Enum.filter(&(&1["turn"] == turn))
          |> Enum.reverse()

        result =
          Enum.find_value(entries, fn
            %{"kind" => "tool_result", "name" => "yield", "status" => "ok", "content" => content}
            when is_binary(content) ->
              {:tool, content}

            _entry ->
              nil
          end)

        call_args =
          Enum.find_value(entries, fn
            %{"kind" => "assistant", "calls" => calls} when is_list(calls) ->
              Enum.find_value(calls, fn
                %{"name" => "yield", "args" => args} when is_map(args) -> args
                _call -> nil
              end)

            _entry ->
              nil
          end)

        result =
          case result do
            {:tool, content} ->
              case decode_and_validate(content, schema) do
                {:ok, value} -> {:ok, value}
                {:error, _reason} when call_args != nil -> validate_value(call_args, schema, "")
                {:error, reason} -> {:error, reason}
              end

            nil ->
              if call_args != nil,
                do: validate_value(call_args, schema, ""),
                else: {:error, "the child finished without a structured yield result"}
          end

        case result do
          {:ok, value} ->
            {:ok, value}

          {:error, reason} ->
            {:error, "the child did not return a valid structured result: #{reason}"}
        end

      {:error, reason} ->
        {:error, "could not read the child transcript: #{inspect(reason)}"}
    end
  end

  defp decode_and_validate(content, schema) do
    case Jason.decode(content) do
      {:ok, decoded} -> validate_value(decoded, schema, "")
      {:error, _error} -> {:error, "the yield result was not valid JSON"}
    end
  end

  # ------------------------------------------------------------------
  # Keep-alive pool

  defp pool_config(context, opts) do
    keep_alive =
      case Keyword.get(opts, :keep_alive) do
        bool when is_boolean(bool) ->
          bool

        _other ->
          value =
            case Map.get(context, :keep_alive_children) do
              nil -> Application.get_env(:cosmo_host, :agent_keep_alive_children, false)
              configured -> configured
            end

          truthy(value)
      end

    size =
      Keyword.get(opts, :child_pool_size) ||
        Map.get(context, :child_pool_size) ||
        Application.get_env(:cosmo_host, :agent_child_pool_size, @default_pool_size)

    ttl =
      Keyword.get(opts, :child_pool_ttl_ms) ||
        Map.get(context, :child_pool_ttl_ms) ||
        Application.get_env(:cosmo_host, :agent_child_pool_ttl_ms, @default_pool_ttl_ms)

    %{
      enabled: keep_alive,
      size: positive_int(size, @default_pool_size),
      ttl_ms: positive_int(ttl, @default_pool_ttl_ms)
    }
  end

  defp pool_key(parent, role, depth, tools, context, result_schema) do
    tool_sig =
      Enum.map(tools, fn tool ->
        {
          tool.name,
          tool.class,
          tool.decision,
          tool.ends_turn,
          tool.required,
          tool.schema
        }
      end)

    hooks = Map.get(context, :hooks)
    budgets = Map.get(context, :budgets, %{})
    provider = Map.get(context, :provider) || Application.get_env(:cosmo_host, :agent_provider)
    workspace = Map.get(context, :workspace)

    {parent, role, depth, tool_sig, hooks, budgets, provider, workspace, result_schema}
  end

  defp keep_alive_arg(value) when is_boolean(value), do: value
  defp keep_alive_arg(_value), do: nil

  defp role(value) when is_binary(value) do
    value = String.trim(value)

    if value != "" and String.valid?(value) and byte_size(value) <= @max_role and
         not String.match?(value, ~r/[\x00-\x1F\x7F]/),
       do: value,
       else: nil
  end

  defp role(_value), do: nil

  defp truthy(true), do: true
  defp truthy(1), do: true

  defp truthy(value) when is_integer(value) and value > 1, do: true
  defp truthy(_value), do: false

  defp positive_int(value, _default) when is_integer(value) and value > 0, do: value
  defp positive_int(_value, default), do: default

  # This process is killed on timeout and cancellation, so another one has to
  # cancel the child.
  defp watch(child) do
    waiter = self()

    {:ok, watcher} =
      Task.Supervisor.start_child(CosmoHost.Agent.TaskSupervisor, fn ->
        monitor = Process.monitor(waiter)

        receive do
          :done -> :ok
          {:DOWN, ^monitor, :process, _pid, _reason} -> Agent.cancel(child)
        end
      end)

    watcher
  end

  defp await(child, timeout, after_turn, result_schema) do
    receive do
      {:agent_turn, ^child, %{"completed" => true, "turn" => turn}} when turn > after_turn ->
        if result_schema do
          case extract_structured(child, turn, result_schema) do
            {:ok, value} -> {:ok, Jason.encode!(value), turn}
            {:error, message} -> {:error, "failed", message, turn}
          end
        else
          {:ok, final_text(child, turn) || "(the child returned no text)", turn}
        end

      {:agent_turn, ^child, %{"reason" => reason, "turn" => turn}} when turn > after_turn ->
        {:error, "failed", "the child session #{child} failed: #{reason}", turn}
    after
      timeout ->
        _ = Agent.cancel(child)
        {:error, "timed_out", "the child session #{child} did not finish in time", nil}
    end
  end

  defp final_text(child, turn) do
    with {:ok, entries} <- Agent.transcript(child) do
      entries
      |> Enum.reverse()
      |> Enum.find_value(fn
        %{
          "kind" => "assistant",
          "turn" => ^turn,
          "text" => text
        }
        when is_binary(text) and text != "" ->
          text

        _entry ->
          nil
      end)
    else
      {:error, _} -> nil
    end
  end

  # The child's title is the start of its task, on one line.
  defp one_line(content),
    do: content |> String.replace(~r/[\x00-\x20\x7F]+/, " ") |> String.slice(0, 60)
end
