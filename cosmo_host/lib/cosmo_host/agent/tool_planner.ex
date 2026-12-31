defmodule CosmoHost.Agent.ToolPlanner do
  @moduledoc """
  Pure planning for tool-call batches.

  `plan/2` splits a batch into ordered segments: consecutive parallel-safe
  readers share one `{:parallel, calls}` segment; every write, execute or
  external call, unknown tool or class, unparseable arguments, and
  interactive or approval-required call closes the current run and becomes a
  `{:sequential, [call]}` barrier. A parallel run of one call is demoted to a
  sequential segment. Call order is always preserved.

  Paths are extracted from arguments under common path keys (`path`, `paths`,
  `file`, `files`, `target`, `targets`, `cwd`, `dir`, `directory`), including
  lists and nested maps, expanded relative to the workspace and normalized
  lexically (`./`, `..`, trailing separators). Non-path arguments are left
  alone for digesting.

  The intent field (`i`, or `intent`) is optional string metadata. `intent/1`
  validates it, `strip_intent/1` removes it before a tool sees arguments, and
  `digest/2`, `digest/3` hash the tool name with staged canonical arguments to
  a 24-hex SHA-256 prefix used by the effect fence.
  """

  @type call :: map()
  @type context :: map() | keyword() | [map()]
  @type segment :: {:parallel, [call()]} | {:sequential, [call()]}

  @path_keys ~w(path paths file files target targets cwd dir directory)
  @intent_keys ~w(i intent)
  @intent_atoms [:i, :intent]
  @max_intent_bytes 500
  @interactive_names ["ask_operator"]

  @doc """
  Plan a batch into ordered segments. `context` may hold `:tools` (the tool
  list, a name-to-tool map, or a name-to-class map), `:workspace` (or `:cwd`),
  and `:interactive_tools` / `:interactive` for context-marked interactive
  calls.
  """
  @spec plan([call()], context()) :: [segment()]
  def plan(calls, context \\ %{}) when is_list(calls) do
    context = normalize_context(context)
    tools = context_tools(context)

    {segments, run} =
      Enum.reduce(calls, {[], []}, fn call, {segments, run} ->
        if parallel_safe?(call, tools, context) do
          {segments, run ++ [call]}
        else
          {flush_parallel(segments, run) ++ [{:sequential, [call]}], []}
        end
      end)

    flush_parallel(segments, run)
  end

  defp flush_parallel(segments, []), do: segments
  defp flush_parallel(segments, [call]), do: segments ++ [{:sequential, [call]}]
  defp flush_parallel(segments, calls), do: segments ++ [{:parallel, calls}]

  @doc "The largest accepted intent, in bytes."
  @spec max_intent_bytes() :: pos_integer()
  def max_intent_bytes, do: @max_intent_bytes

  @doc "Validate the optional intent field of `args`."
  @spec intent(term()) :: {:ok, String.t() | nil} | {:error, :not_string | :too_long}
  def intent(%{} = args) do
    value =
      Enum.find_value([{"i", :i}, {"intent", :intent}], fn {string_key, atom_key} ->
        cond do
          Map.has_key?(args, string_key) -> {:found, Map.get(args, string_key)}
          Map.has_key?(args, atom_key) -> {:found, Map.get(args, atom_key)}
          true -> nil
        end
      end)

    case value do
      {:found, value} -> validate_intent(value)
      nil -> {:ok, nil}
    end
  end

  def intent(_args), do: {:ok, nil}

  @doc "Remove the optional intent field (`i` or `intent`) from arguments."
  @spec strip_intent(term()) :: term()
  def strip_intent(%{} = args) do
    args =
      Enum.reduce(@intent_keys, args, fn key, acc -> Map.delete(acc, key) end)

    Enum.reduce(@intent_atoms, args, fn key, acc -> Map.delete(acc, key) end)
  end

  def strip_intent(args), do: args

  @doc """
  Validate and strip the intent field in one step: `{:ok, clean_args,
  intent_or_nil}` or `{:error, reason}` with `clean_args` unchanged (call
  `strip_intent/1` when handling an invalid intent).
  """
  @spec split_intent(term()) ::
          {:ok, term(), String.t() | nil} | {:error, :not_string | :too_long}
  def split_intent(%{} = args) do
    case intent(args) do
      {:ok, intent} -> {:ok, strip_intent(args), intent}
      {:error, reason} -> {:error, reason}
    end
  end

  def split_intent(args), do: {:ok, args, nil}

  defp validate_intent(nil), do: {:ok, nil}

  defp validate_intent(value) when is_binary(value) do
    cond do
      not String.valid?(value) ->
        {:error, :not_string}

      String.trim(value) == "" ->
        {:ok, nil}

      byte_size(String.trim(value)) > @max_intent_bytes ->
        {:error, :too_long}

      true ->
        {:ok, String.trim(value)}
    end
  end

  defp validate_intent(_value), do: {:error, :not_string}

  @doc """
  Canonicalize one path lexically: relative paths expand under `workspace`,
  `.` and `..` collapse, repeated and trailing separators normalize away.
  """
  @spec canonical_path(String.t() | term(), String.t() | map() | nil) :: String.t() | term()
  def canonical_path(path, workspace \\ "/")

  def canonical_path(path, workspace) when is_binary(path) do
    base = workspace_segments(workspace)

    segments =
      if String.starts_with?(path, "/") do
        []
      else
        base
      end

    (segments ++ String.split(path, "/", trim: false))
    |> normalize_segments()
    |> assemble_path()
  end

  def canonical_path(other, _workspace), do: other

  @doc "Sorted unique canonical paths found in `args`."
  @spec canonical_paths(term(), context()) :: [String.t()]
  def canonical_paths(args, context \\ %{})

  def canonical_paths(args, context) when is_map(args) do
    context = normalize_context(context)
    workspace = workspace(context)

    args
    |> collect_paths(workspace)
    |> Enum.map(&canonical_path(&1, workspace))
    |> Enum.uniq()
    |> Enum.sort()
  end

  def canonical_paths(_args, _context), do: []

  @doc "Alias for `canonical_paths/2`."
  @spec paths(term(), context()) :: [String.t()]
  def paths(args, context \\ %{}), do: canonical_paths(args, context)

  @doc """
  Return `args` with path-like values canonicalized relative to the context
  workspace. Other arguments keep their value; maps recursively preserve
  their shape.
  """
  @spec canonical_args(term(), context()) :: term()
  def canonical_args(args, context \\ %{})

  def canonical_args(args, context) when is_map(args) do
    context = normalize_context(context)
    workspace = workspace(context)

    Map.new(args, fn {key, value} ->
      {key, canonical_value(to_string(key), value, workspace)}
    end)
  end

  def canonical_args(args, _context), do: args

  @doc "Alias for `canonical_args/2`."
  @spec canonicalize(term(), context()) :: term()
  def canonicalize(args, context \\ %{}), do: canonical_args(args, context)

  @doc """
  The 24-hex effect-fence digest of a call: SHA-256 of tool name + NUL +
  canonical JSON of canonicalized arguments (intent stripped).
  """
  @spec digest(term(), term()) :: String.t()
  def digest(name, args) when is_binary(name), do: digest(name, args, %{})

  def digest({name, args}, context), do: digest(name, args, context)

  def digest(%{} = call, context) do
    if Map.has_key?(call, :name) or Map.has_key?(call, "name") do
      digest(call_field(call, :name) || "", call_field(call, :args), context)
    else
      digest("", call, context)
    end
  end

  def digest(other, context), do: digest("", other, context)

  @spec digest(String.t() | term(), term(), context()) :: String.t()
  def digest(name, args, context) do
    context = normalize_context(context)
    canonical = args |> strip_intent() |> canonical_args(context)
    material = IO.iodata_to_binary([to_string(name || ""), <<0>>, canonical_json(canonical)])

    :crypto.hash(:sha256, material)
    |> Base.encode16(case: :lower)
    |> binary_part(0, 24)
  end

  @doc "Alias for `digest/2` and `digest/3`, named for the effect fence."
  def fence_digest(call, context \\ %{}), do: digest(call, context)
  def fence_digest(name, args, context), do: digest(name, args, context)

  # ------------------------------------------------------------------
  # Context and tool lookup

  defp normalize_context(%{} = context), do: context
  defp normalize_context(workspace) when is_binary(workspace), do: %{workspace: workspace}

  defp normalize_context(context) when is_list(context) do
    cond do
      context == [] ->
        %{}

      Enum.all?(context, fn
        {key, _value} when is_atom(key) -> true
        _ -> false
      end) ->
        Map.new(context)

      true ->
        %{tools: context}
    end
  end

  defp normalize_context(_context), do: %{}

  defp context_tools(context) do
    cond do
      tools = Map.get(context, :tools) -> tools
      tools = Map.get(context, "tools") -> tools
      tools = Map.get(context, :classes) -> tools
      tools = Map.get(context, :tool_classes) -> tools
      true -> []
    end
  end

  defp find_tool(tools, name) when is_list(tools) do
    Enum.find(tools, fn tool -> is_map(tool) and tool_field(tool, :name) == name end) ||
      Enum.find(tools, fn tool ->
        is_map(tool) and name in aliases_of(tool)
      end)
  end

  defp find_tool(tools, name) when is_map(tools) do
    value =
      case Map.get(tools, name) do
        nil ->
          atom = existing_atom(name)
          if atom, do: Map.get(tools, atom), else: nil

        found ->
          found
      end

    wrap_tool(name, value)
  end

  defp find_tool(_tools, _name), do: nil

  defp wrap_tool(_name, %{} = tool), do: tool

  defp wrap_tool(name, class) when is_binary(class) or is_atom(class),
    do: %{name: name, class: class}

  defp wrap_tool(_name, _value), do: nil

  defp aliases_of(tool) do
    case tool_field(tool, :aliases) do
      list when is_list(list) -> Enum.filter(list, &is_binary/1)
      _other -> []
    end
  end

  defp existing_atom(name) when is_binary(name) do
    String.to_existing_atom(name)
  rescue
    ArgumentError -> nil
  end

  defp parallel_safe?(call, tools, context) do
    name = call_field(call, :name)
    args = call_field(call, :args)

    with true <- is_binary(name) and name != "" and is_map(args),
         %{} = tool <- tool_for(call, tools, name) do
      class = tool_class(tool)
      decision = tool_field(tool, :decision)

      interactive =
        tool_field(tool, :interactive) == true or
          tool_field(tool, :approval_required) == true or
          tool_field(tool, :ends_turn) == true or
          name in @interactive_names or
          interactive_name?(name, context)

      class == "read" and not interactive and decision not in ["ask", :ask]
    else
      _other -> false
    end
  end

  defp tool_for(call, tools, name) do
    case find_tool(tools, name) do
      nil ->
        class = call_field(call, :class)
        decision = call_field(call, :decision)

        if class != nil or decision != nil do
          %{
            name: name,
            class: class,
            decision: decision,
            interactive: call_field(call, :interactive),
            approval_required: call_field(call, :approval_required),
            ends_turn: call_field(call, :ends_turn)
          }
        end

      tool ->
        tool
    end
  end

  defp interactive_name?(name, context) do
    [Map.get(context, :interactive_tools), Map.get(context, :interactive)]
    |> Enum.any?(fn
      list when is_list(list) -> name in list
      map when is_map(map) -> Map.get(map, name) not in [nil, false]
      _other -> false
    end)
  end

  defp tool_class(tool) do
    case tool_field(tool, :class) do
      class when is_binary(class) -> class
      class when is_atom(class) and class != nil -> Atom.to_string(class)
      _other -> nil
    end
  end

  defp tool_field(tool, key) when is_map(tool), do: map_field(tool, key)
  defp tool_field(_tool, _key), do: nil

  defp call_field(call, key) when is_map(call), do: map_field(call, key)
  defp call_field(_call, _key), do: nil

  defp map_field(map, key) do
    case Map.fetch(map, key) do
      {:ok, value} ->
        value

      :error ->
        Map.get(map, Atom.to_string(key))
    end
  end

  # ------------------------------------------------------------------
  # Paths

  defp workspace(context) do
    case Map.get(context, :workspace) || Map.get(context, "workspace") ||
           Map.get(context, :cwd) || Map.get(context, "cwd") do
      path when is_binary(path) and path != "" -> path
      _other -> "/"
    end
  end

  defp workspace_segments(workspace) when is_binary(workspace) do
    workspace
    |> String.split("/", trim: false)
    |> normalize_segments()
  end

  defp workspace_segments(%{} = context) do
    context |> normalize_context() |> workspace() |> workspace_segments()
  end

  defp workspace_segments(_workspace), do: []

  defp normalize_segments(parts) do
    parts
    |> Enum.reduce([], fn
      "", acc -> acc
      ".", acc -> acc
      "..", [] -> []
      "..", [_ | rest] -> rest
      part, acc -> [part | acc]
    end)
    |> Enum.reverse()
  end

  defp assemble_path([]), do: "/"
  defp assemble_path(segments), do: "/" <> Enum.join(segments, "/")

  defp collect_paths(map, workspace) when is_map(map) do
    Enum.flat_map(map, fn {key, value} ->
      collect_entry(to_string(key), value, workspace)
    end)
  end

  defp collect_paths(list, workspace) when is_list(list) do
    Enum.flat_map(list, fn item -> collect_nested(item, workspace) end)
  end

  defp collect_paths(_other, _workspace), do: []

  defp collect_entry(key, value, workspace) do
    if key in @path_keys do
      path_values(key, value)
    else
      collect_nested(value, workspace)
    end
  end

  defp path_values(_key, value) when is_binary(value), do: [value]

  defp path_values(key, list) when is_list(list) do
    Enum.flat_map(list, fn
      item when is_binary(item) -> [item]
      item when is_map(item) -> path_values(key, item)
      _other -> []
    end)
  end

  defp path_values(key, map) when is_map(map) and key in ["files", "paths"] do
    map |> Map.keys() |> Enum.filter(&is_binary/1)
  end

  defp path_values(_key, _value), do: []

  defp collect_nested(value, workspace) when is_map(value), do: collect_paths(value, workspace)

  defp collect_nested(list, workspace) when is_list(list) do
    Enum.flat_map(list, fn
      item when is_map(item) -> collect_paths(item, workspace)
      item when is_list(item) -> collect_nested(item, workspace)
      _other -> []
    end)
  end

  defp collect_nested(_value, _workspace), do: []

  defp canonical_value(key, value, workspace) do
    if key in @path_keys do
      canonical_path_value(key, value, workspace)
    else
      canonical_nested(value, workspace)
    end
  end

  defp canonical_path_value(_key, value, workspace) when is_binary(value),
    do: canonical_path(value, workspace)

  defp canonical_path_value(_key, list, workspace) when is_list(list) do
    Enum.map(list, fn
      item when is_binary(item) -> canonical_path(item, workspace)
      item -> canonical_nested(item, workspace)
    end)
  end

  defp canonical_path_value(key, map, workspace) when is_map(map) and key in ["files", "paths"] do
    Map.new(map, fn {key, value} ->
      path_key = if is_binary(key), do: canonical_path(key, workspace), else: key
      {path_key, value}
    end)
  end

  defp canonical_path_value(_key, value, workspace), do: canonical_nested(value, workspace)

  defp canonical_nested(value, workspace) when is_map(value),
    do: canonical_args(value, %{workspace: workspace})

  defp canonical_nested(list, workspace) when is_list(list) do
    Enum.map(list, fn
      item when is_map(item) -> canonical_args(item, %{workspace: workspace})
      item when is_list(item) -> canonical_nested(item, workspace)
      item -> item
    end)
  end

  defp canonical_nested(other, _workspace), do: other

  # ------------------------------------------------------------------
  # Canonical JSON for digests

  defp canonical_json(value) when is_map(value) do
    entries =
      value
      |> Enum.map(fn {key, item} -> {to_string(key), item} end)
      |> Enum.sort_by(&elem(&1, 0))

    "{" <>
      Enum.map_join(entries, ",", fn {key, item} ->
        Jason.encode!(key) <> ":" <> canonical_json(item)
      end) <> "}"
  end

  defp canonical_json(list) when is_list(list),
    do: "[" <> Enum.map_join(list, ",", &canonical_json/1) <> "]"

  defp canonical_json(value) when is_binary(value), do: Jason.encode!(value)

  defp canonical_json(value) when is_atom(value) and value not in [nil, true, false],
    do: Jason.encode!(Atom.to_string(value))

  defp canonical_json(value) when is_number(value) or is_boolean(value) or is_nil(value),
    do: Jason.encode!(value)

  defp canonical_json(value), do: Jason.encode!(inspect(value))
end
